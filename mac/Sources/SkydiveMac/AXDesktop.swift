// macOS desktop driver: Accessibility (AX) tree for observation, AXPress / CGEvent for actions.
// Compiles to an empty module on other platforms.
#if os(macOS)
import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import SkydiveKit
#if canImport(ScreenCaptureKit)
import ScreenCaptureKit
#endif

public final class AXDesktop: Desktop, @unchecked Sendable {
    /// Max elements reported per observation.
    public var maxElements: Int
    /// Max tree depth walked below the focused window.
    public var maxDepth: Int
    /// Attach images: with a running `watcher`, JPEG crops of the largest changed regions;
    /// otherwise a full-screen PNG (macOS 14+). Both need Screen Recording permission.
    public var screenshots: Bool
    /// How clicks and scrolls reach apps (see `PointerMode`). Default: the agent's own pointer.
    public let pointerMode: PointerMode
    /// Attach an image of the target window when its UI tree is too sparse to act on
    /// (`WindowView`), so the model can point into it. Needs Screen Recording (macOS 14+).
    public var vision: Bool {
        get { lock.withLock { _vision } }
        set { lock.withLock { _vision = newValue } }
    }
    private var _vision = false
    /// The screen frame (global points, top-left origin) the latest observation's window image
    /// shows; nil when it attached none. `click_at`, `move_to` and `drag` map into it.
    private var viewFrame: CGRect?

    /// Called (on the acting thread) where each click or scroll lands, before it is sent, so the
    /// app can draw the agent's cursor there.
    public var onPointer: (@Sendable (PointerEvent) -> Void)? {
        get { lock.withLock { _onPointer } }
        set { lock.withLock { _onPointer = newValue } }
    }
    private var _onPointer: (@Sendable (PointerEvent) -> Void)?

    /// Tag on every CGEvent this desktop posts (`eventSourceUserData`), so `InputMonitor` can tell
    /// the executor's input from the user's.
    public static let syntheticEventTag: Int64 = 0x5D1E

    /// Whether an event was posted by this desktop (its `eventSourceUserData` is
    /// `syntheticEventTag`). Events with no CGEvent behind them are the user's or AppKit's.
    public static func isSynthetic(_ event: NSEvent) -> Bool {
        isSynthetic(sourceUserData: event.cgEvent?.getIntegerValueField(.eventSourceUserData))
    }

    /// `isSynthetic(_:)` on the raw field value; nil (no CGEvent) is never synthetic.
    public static func isSynthetic(sourceUserData: Int64?) -> Bool {
        sourceUserData == syntheticEventTag
    }

    private let lock = NSLock()
    private var elementMap: [String: AXUIElement] = [:]
    /// Labels of the latest observation's elements, by id (only non-empty ones), as observation
    /// derived them. Lets `label(forId:)` answer without an AX call.
    private var labelMap: [String: String] = [:]
    private var frameMap: [String: CGRect] = [:]
    /// Ids of elements inside web content (below an AXWebArea) in the last observation.
    private var webIds: Set<String> = []
    private var _watcher: ScreenWatcher?

    // Stable ids (LIVE.md §2.4): an element keeps its id for as long as the app keeps the
    // AXUIElement (CF equality), so the core can diff observations by id. Ids are never reused
    // within one app; everything is dropped when the observed app changes.
    private var idPid: pid_t?
    private var idByElement: [AXUIElement: String] = [:]
    private var elementById: [String: AXUIElement] = [:]
    private var nextId = 1
    /// Above this many remembered elements, those not in the current observation are forgotten
    /// (long sessions in one browser tab would otherwise grow without bound).
    static let maxRememberedIds = 5000

    public init(maxElements: Int = 200, maxDepth: Int = 25, screenshots: Bool = false, pointerMode: PointerMode = .virtual) {
        self.maxElements = maxElements
        self.maxDepth = maxDepth
        self.screenshots = screenshots
        self.pointerMode = pointerMode
    }

    /// Screen watcher for changed regions, crops and settle detection. Optional: without one
    /// (no Screen Recording permission) observations carry no regions and settling falls back
    /// to polling the AX tree.
    public var watcher: ScreenWatcher? {
        get { lock.withLock { _watcher } }
        set { lock.withLock { _watcher = newValue } }
    }

    // MARK: Permissions

    /// `AXIsProcessTrusted`, optionally showing the system prompt.
    public static func isTrusted(prompt: Bool = false) -> Bool {
        let options = ["AXTrustedCheckOptionPrompt": prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    public static let permissionHelp = """
    skydive needs Accessibility permission to read and control other apps.
      System Settings > Privacy & Security > Accessibility: enable the app that runs skydive
      (Terminal / iTerm / Xcode, or SkydiveApp), then restart it.
      Optional for --screenshot: Privacy & Security > Screen Recording.
    """

    // MARK: Observe

    /// The app actions go to: the frontmost app with a normal window, never this process (the
    /// HUD). Remembered so that clicking the HUD (e.g. Stop) does not make it the target.
    private var targetPid: pid_t?

    /// Front-most regular app by on-screen window order (layer 0), skipping this process.
    /// Window order is read fresh from the window server, unlike
    /// `NSWorkspace.frontmostApplication`, which lags behind activations made from a background
    /// thread. Needs no Screen Recording permission (only owner pid and layer are read).
    static func frontmostAppPid() -> pid_t? {
        let me = ProcessInfo.processInfo.processIdentifier
        let opts: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        if let list = CGWindowListCopyWindowInfo(opts, kCGNullWindowID) as? [[String: Any]] {
            for w in list {
                guard (w[kCGWindowLayer as String] as? Int) == 0,
                      Self.isDocumentSized(w[kCGWindowBounds as String] as? NSDictionary),
                      let pid = (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                      pid != me,
                      let app = NSRunningApplication(processIdentifier: pid),
                      app.activationPolicy == .regular else { continue }
                return pid
            }
        }
        if let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != me {
            return app.processIdentifier
        }
        return nil
    }

    /// Whether a window is big enough to be what the user works in. Apps keep small floating
    /// windows at the normal layer (Claude's 42×42 launcher button): one of those on top must not
    /// make its app the target instead of the window the user is looking at.
    static func isDocumentSized(_ bounds: NSDictionary?) -> Bool {
        guard let bounds, let r = CGRect(dictionaryRepresentation: bounds) else { return false }
        return r.width >= 120 && r.height >= 90
    }

    private func currentTarget() -> NSRunningApplication? {
        if let pid = Self.frontmostAppPid(), let app = NSRunningApplication(processIdentifier: pid) {
            lock.withLock { targetPid = pid }
            return app
        }
        let remembered = lock.withLock { targetPid }
        return remembered.flatMap { NSRunningApplication(processIdentifier: $0) }.flatMap { $0.isTerminated ? nil : $0 }
    }

    static let debugWalk = ProcessInfo.processInfo.environment["SKYDIVE_AX_DEBUG"] != nil

    /// Pids whose web content we already asked to expose.
    private var webExposed: Set<pid_t> = []

    /// Chromium (Chrome, Edge, Arc, Electron apps) builds the accessibility tree of web pages
    /// only when an assistive technology asks: without this a page is just the browser chrome,
    /// so "click 뉴스" had nothing to click. `AXManualAccessibility` is Chromium's switch for it;
    /// Chrome answers "attribute unsupported" yet turns the tree on, so the result is ignored
    /// (other apps really ignore it). The tree is built asynchronously: the first time for an
    /// app, poll until its window has more than a handful of elements (at most ~1.5 s).
    private func exposeWebContent(_ axApp: AXUIElement, pid: pid_t) async {
        let err = AXUIElementSetAttributeValue(axApp, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        let first = lock.withLock { webExposed.insert(pid).inserted }
        if Self.debugWalk { FileHandle.standardError.write(Data("manual a11y set: \(err.rawValue) first=\(first) chromium=\(NSRunningApplication(processIdentifier: pid).map(Self.isChromium) ?? false)\n".utf8)) }
        guard first, let app = NSRunningApplication(processIdentifier: pid), Self.isChromium(app) else { return }
        for _ in 0..<15 {
            try? await Task.sleep(nanoseconds: 100_000_000)
            let has = Self.hasWebArea(axApp)
            if Self.debugWalk { FileHandle.standardError.write(Data("web area: \(has)\n".utf8)) }
            if has { return }
        }
    }

    /// Chromium-based apps ship the Chromium framework (Electron, Chrome, Edge, Brave, Arc...).
    static func isChromium(_ app: NSRunningApplication) -> Bool {
        if let id = app.bundleIdentifier,
           ["com.google.Chrome", "com.microsoft.edgemac", "com.brave.Browser", "company.thebrowser.Browser",
            "com.vivaldi.Vivaldi", "com.operasoftware.Opera"].contains(where: { id.hasPrefix($0) }) { return true }
        guard let url = app.bundleURL?.appendingPathComponent("Contents/Frameworks") else { return false }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
        return names.contains { $0.contains("Electron Framework") || $0.contains("Chromium") || $0.contains("Framework.framework") && $0.contains("Chrome") }
    }

    /// True once the focused window has an AXWebArea within a few levels (bounded walk).
    static func hasWebArea(_ axApp: AXUIElement) -> Bool {
        guard let win = elementAttr(axApp, "AXFocusedWindow") ?? elementAttr(axApp, "AXMainWindow") else { return false }
        var queue: [(AXUIElement, Int)] = [(win, 0)]
        var seen = 0
        while !queue.isEmpty, seen < 400 {
            let (el, d) = queue.removeFirst()
            seen += 1
            if stringAttr(el, "AXRole") == "AXWebArea" { return true }
            if d < 12 { queue.append(contentsOf: (children(el) ?? []).map { ($0, d + 1) }) }
        }
        return false
    }

    /// Apps the agent never reads or acts in: terminals and script runners (typed text runs
    /// code), password stores and Keychain (secrets would go to the LLM), and System Settings.
    /// Matched by bundle id prefix. The core also asks before `open_app` of such an app.
    public static let blockedBundleIds = [
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.", "net.kovidgoyal.kitty",
        "org.alacritty", "io.alacritty", "com.github.wez.wezterm", "com.mitchellh.ghostty",
        "co.zeit.hyper", "com.apple.ScriptEditor", "com.apple.Automator", "com.apple.shortcuts",
        "com.apple.keychainaccess", "com.apple.Passwords", "com.1password.", "com.agilebits.",
        "com.bitwarden.", "com.lastpass.", "com.dashlane.", "com.apple.systempreferences",
        "com.apple.SystemPreferences", "com.apple.Settings", "com.apple.ActivityMonitor",
        "com.apple.SecurityAgent", "com.apple.loginwindow", "com.apple.Console",
        // Editors and IDEs run code and open terminals.
        "com.apple.dt.Xcode", "com.microsoft.VSCode", "com.vscodium", "com.todesktop.230313mzl4w4u92",
        "dev.zed.Zed", "com.jetbrains.", "com.google.android.studio", "com.sublimetext.",
        "com.panic.Nova",
    ]

    public static func isBlocked(_ app: NSRunningApplication?) -> Bool {
        isBlocked(bundleId: app?.bundleIdentifier)
    }

    public static func isBlocked(bundleId: String?) -> Bool {
        guard let id = bundleId else { return false }
        return blockedBundleIds.contains { id.hasPrefix($0) }
    }

    /// Open Skydive's own bundle id. `open_app` never opens or activates the app itself.
    public static let ownBundleId = "dev.falconeyes.openskydive"

    /// Whether an app is Open Skydive itself: its bundle id, or this process (an unbundled
    /// `swift run` build has no bundle id).
    public static func isOwnApp(bundleId: String?, pid: pid_t?, ownPid: pid_t = getpid()) -> Bool {
        bundleId == ownBundleId || pid == ownPid
    }

    public func observe() async -> Observation {
        guard let app = currentTarget() else {
            return Observation(app: "", ui: [], note: "no frontmost application")
        }
        let appName = app.localizedName ?? app.bundleIdentifier ?? "pid \(app.processIdentifier)"
        if Self.isBlocked(app) {
            lock.withLock { elementMap = [:]; labelMap = [:]; frameMap = [:]; webIds = [] }
            return Observation(app: appName, ui: [],
                               note: "\(appName) is blocked for the agent (it can run commands or holds secrets); ask the user to do this step")
        }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        _ = AXUIElementSetMessagingTimeout(axApp, 1.0) // Chromium builds a page's tree lazily: first queries can be slow
        await exposeWebContent(axApp, pid: app.processIdentifier)

        var root = axApp
        var windowFrame: CGRect?
        if let win = Self.elementAttr(axApp, "AXFocusedWindow") ?? Self.elementAttr(axApp, "AXMainWindow") {
            root = win
            windowFrame = Self.frame(of: win)
        }
        let visible = Self.frame(of: root).map(Self.rounded)

        struct Found { var element: Element; var ax: AXUIElement; var frame: CGRect? }
        var found: [Found] = []
        var candidates: [ElementBudget.Candidate] = []
        var visited = 0
        var skippedOffscreen = 0
        // Iterative DFS, preserving visual (child) order. `inWeb`: below an AXWebArea;
        // `labeledParent`: the label of the enclosing link/button, whose own text children
        // would only repeat it.
        var stack: [(el: AXUIElement, depth: Int, inWeb: Bool, labeledParent: String?)] = [(root, 0, false, nil)]
        while let item = stack.popLast(), found.count < maxElements * 3, visited < 4000 {
            visited += 1
            let el = item.el
            let rawRole = Self.stringAttr(el, "AXRole") ?? "AXUnknown"
            let role = Self.compactRole(rawRole)
            let frame = Self.frame(of: el)
            let rect = frame.map(Self.rounded)
            if Self.debugWalk { FileHandle.standardError.write(Data("\(String(repeating: " ", count: item.depth))\(rawRole) \(rect.map { "\($0)" } ?? "-") kids=\(Self.children(el)?.count ?? -1)\n".utf8)) }
            if item.depth > 0, !ElementBudget.isOnScreen(rect, visible: visible) {
                skippedOffscreen += 1
                continue // scrolled out of view: neither it nor its children are clickable now
            }
            var label = Self.label(of: el)
            let value = Self.valueString(el)
            if label.isEmpty, Self.textBearingRoles.contains(role) {
                label = ElementBudget.derivedLabel(fromTexts: Self.descendantTexts(el, depth: 3))
            }
            let repeatsParent = role == "statictext" && item.labeledParent.map { parent in
                let text = (value ?? label).trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty || parent.contains(text)
            } == true

            if !repeatsParent, Self.isInteresting(role: role, label: label, value: value) {
                var e = Element(id: "", role: role, label: label, value: value)
                e.frame = rect
                if let enabled = Self.boolAttr(el, "AXEnabled"), !enabled { e.enabled = false }
                found.append(Found(element: e, ax: el, frame: frame))
                candidates.append(.init(inWeb: item.inWeb))
            }
            if item.depth < maxDepth, let children = Self.children(el) {
                let inWeb = item.inWeb || role == "webarea"
                let labeledParent = Self.textBearingRoles.contains(role) && !label.isEmpty ? label : item.labeledParent
                for child in children.reversed() {
                    stack.append((child, item.depth + 1, inWeb, labeledParent))
                }
            }
        }

        let keep = ElementBudget.select(candidates, max: maxElements)
        // The window's roles decide whether it needs an image: the menu bar's titles are no
        // sign that the window itself is readable (Blender has a native menu bar).
        let windowRoles = keep.map { found[$0].element.role }
        // The menu bar (and an open menu) is outside the window and outside the budget: about a
        // dozen titles, and only the one menu that is open.
        var chosen: [(element: Element, ax: AXUIElement, frame: CGRect?, inWeb: Bool)] =
            keep.map { (found[$0].element, found[$0].ax, found[$0].frame, candidates[$0].inWeb) }
        chosen += Self.menuElements(axApp).map { ($0.element, $0.ax, $0.frame, false) }
        var elements: [Element] = []
        var map: [String: AXUIElement] = [:]
        var labels: [String: String] = [:]
        var frames: [String: CGRect] = [:]
        var web: Set<String> = []
        lock.withLock {
            if idPid != app.processIdentifier {
                idPid = app.processIdentifier
                idByElement = [:]
                elementById = [:]
                nextId = 1
            }
            for pick in chosen {
                let ax = pick.ax
                let id: String
                if let known = idByElement[ax] {
                    id = known
                } else {
                    id = "e\(nextId)"
                    nextId += 1
                    idByElement[ax] = id
                    elementById[id] = ax
                }
                guard map[id] == nil else { continue } // same element reached twice in the walk
                var e = pick.element
                e.id = id
                map[id] = ax
                if !e.label.isEmpty { labels[id] = e.label }
                if let f = pick.frame { frames[id] = f }
                if pick.inWeb { web.insert(id) }
                elements.append(e)
            }
            if idByElement.count > Self.maxRememberedIds {
                idByElement = idByElement.filter { map[$0.value] != nil }
                elementById = map
            }
            elementMap = map
            labelMap = labels
            frameMap = frames
            webIds = web
        }

        var obs = Observation(app: appName, ui: elements)
        var notes: [String] = []
        if found.count > keep.count {
            notes.append("showing \(keep.count) of \(found.count)+ elements (page content first)")
        }
        if skippedOffscreen > 0 { notes.append("elements scrolled out of view are hidden; scroll to reach them") }
        if !notes.isEmpty { obs.note = notes.joined(separator: "; ") }
        if let watcher, watcher.isRunning {
            let regions = watcher.takeDirty()
            obs.regions = regions
            if screenshots {
                // Only what changed, largest first: a 256×128 crop costs ~100 tokens against
                // ~1k for a full frame (LIVE.md §1).
                let largest = regions.sorted { $0[2] * $0[3] > $1[2] * $1[3] }.prefix(3)
                obs.crops = largest.compactMap { r in watcher.crop(r).map { Crop(rect: r, jpegB64: $0) } }
            }
        } else if screenshots {
            obs.screenshotPngB64 = await Self.screenshotPNGBase64()
        }
        if let windowFrame, let watcher { await watcher.follow(frame: windowFrame) }
        var view: CGRect?
        if vision, let windowFrame, WindowView.wantsImage(roles: windowRoles),
           let shot = await WindowView.capture(frame: windowFrame, pid: app.processIdentifier) {
            obs.window = Crop(rect: Self.rounded(shot.frame), jpegB64: shot.jpegB64)
            view = shot.frame
        }
        lock.withLock { viewFrame = view }
        return obs
    }

    // MARK: Settle

    /// Waits for the screen to stop changing, at most `maxMs`. Uses the screen watcher when it
    /// runs; otherwise reads a cheap signature of the target window's AX tree every 120 ms until
    /// two consecutive reads match (no Screen Recording permission needed).
    public func waitForSettle(maxMs: UInt64) async -> UInt64 {
        if let watcher, watcher.isRunning {
            // Watch the display the target window is on (several monitors): a stream of another
            // display would report "settled" while the target is still changing.
            if let pid = currentTarget()?.processIdentifier, let f = Self.focusedWindowFrame(pid: pid) {
                await watcher.follow(frame: f)
            }
            return await watcher.waitForSettle(maxMs: maxMs)
        }
        let start = FrameDiffer.monotonicMs()
        func elapsed() -> UInt64 { FrameDiffer.monotonicMs() - start }
        var last = treeSignature()
        while elapsed() < maxMs {
            let pause = min(120, maxMs - elapsed())
            try? await Task.sleep(nanoseconds: pause * 1_000_000)
            let sig = treeSignature()
            if sig == last { break }
            last = sig
        }
        return elapsed()
    }

    /// Hash of roles, labels and values over (a bounded part of) the target window's tree, plus
    /// the node count. Equal across two reads = nothing visible in the tree changed in between.
    private func treeSignature() -> Int {
        guard let app = currentTarget() else { return 0 }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        _ = AXUIElementSetMessagingTimeout(axApp, 0.25)
        let root = Self.elementAttr(axApp, "AXFocusedWindow") ?? Self.elementAttr(axApp, "AXMainWindow") ?? axApp
        var hasher = Hasher()
        var count = 0
        var stack: [(AXUIElement, Int)] = [(root, 0)]
        while let (el, depth) = stack.popLast(), count < 1500 {
            count += 1
            hasher.combine(Self.stringAttr(el, "AXRole"))
            hasher.combine(Self.stringAttr(el, "AXTitle"))
            hasher.combine(Self.valueString(el))
            if depth < maxDepth, let children = Self.children(el) {
                for c in children.reversed() { stack.append((c, depth + 1)) }
            }
        }
        hasher.combine(count)
        return hasher.finalize()
    }

    /// Roles whose name browsers expose as child static texts.
    static let textBearingRoles: Set<String> = ["link", "button", "menuitem", "tab", "cell", "radiobutton", "checkbox"]

    /// Static-text values below `el`, in order, at most `depth` levels down.
    static func descendantTexts(_ el: AXUIElement, depth: Int) -> [String] {
        guard depth > 0, let children = children(el) else { return [] }
        var out: [String] = []
        for c in children.prefix(8) {
            if stringAttr(c, "AXRole") == "AXStaticText" {
                if let v = stringAttr(c, "AXValue") ?? stringAttr(c, "AXTitle") { out.append(v) }
            } else {
                out += descendantTexts(c, depth: depth - 1)
            }
            if out.count >= 4 { break }
        }
        return out
    }

    static func rounded(_ f: CGRect) -> [Double] {
        [f.origin.x, f.origin.y, f.size.width, f.size.height].map { (Double($0) * 10).rounded() / 10 }
    }

    // MARK: Perform

    public func perform(_ action: Action) async -> ActionOutcome {
        switch action.kind {
        case .wait, .done, .ask, .openApp: break
        default:
            // Never type, press keys or click into a blocked app, whatever the model was told.
            if Self.isBlocked(currentTarget()) { return .failure("the frontmost app is blocked for the agent") }
        }
        switch action.kind {
        case .click(let target):
            guard let el = element(target) else { return .failure("unknown target \(target)") }
            if let f = Self.frame(of: el), f.width >= 1, f.height >= 1 { notifyPointer(.click(CGPoint(x: f.midX, y: f.midY))) }
            // Web content: a real click. AXPress is not a user gesture to the page, so a link that
            // opens a new tab (Naver's 뉴스) "succeeded" and did nothing. Only when a hit test at
            // the element's current center finds this very element (see verifiedClickPoint).
            let isWeb = lock.withLock { webIds.contains(target) }
            let webHit = isWeb ? Self.verifiedClickPoint(for: el) : nil
            if isWeb, webHit == nil, Self.barCover(at: Self.centerPoint(of: el)) {
                return .failure("\(target) \(AgentActivity.coveredByBarReason)")
            }
            if let hit = webHit {
                if pointerMode == .virtual {
                    // Chromium drops pid-targeted clicks: click for real, then give the cursor back.
                    guard !VirtualMouse.userButtonDown else { return .failure("the user is holding the mouse button; not clicking") }
                    VirtualMouse.clickRestoringCursor(at: hit.point)
                } else {
                    Self.click(at: hit.point)
                }
                return .success
            }
            if let role = Self.stringAttr(el, "AXRole"), role == "AXMenuBarItem" || role == "AXMenuItem" {
                // Opening a menu starts the app's menu tracking, and the press can stay unanswered
                // until the menu closes: a short timeout, and "cannot complete" means it opened.
                _ = AXUIElementSetMessagingTimeout(el, 0.5)
                let r = AXUIElementPerformAction(el, "AXPress" as CFString)
                return r == .success || r == .cannotComplete ? .success : .failure("\(target) could not be pressed")
            }
            if AXUIElementPerformAction(el, "AXPress" as CFString) == .success { return .success }
            // Text fields etc. often have no AXPress: focus + a click at the center.
            let focused = AXUIElementSetAttributeValue(el, "AXFocused" as CFString, kCFBooleanTrue) == .success
            // A coordinate click only where a hit test finds this element: an overlay or another
            // window must never receive it.
            if let hit = Self.verifiedClickPoint(for: el) {
                if pointerMode == .virtual, VirtualMouse.click(at: hit.point, in: hit.window) { return .success }
                Self.click(at: hit.point)
                return .success
            }
            if focused { return .success }
            if Self.barCover(at: Self.centerPoint(of: el)) { return .failure("\(target) \(AgentActivity.coveredByBarReason)") }
            return .failure("\(target) cannot be pressed and is covered or off-screen")

        case .typeText(let text):
            await focusTargetIfNeeded()
            // An app that draws its own UI (it needed a window image) may read only key codes
            // and drop Unicode-string events: Blender's number fields stayed empty.
            if lock.withLock({ viewFrame != nil }) {
                // Text Input Sources may only be read on the main thread (it traps elsewhere).
                let ascii = await MainActor.run { Self.inputSourceIsASCIICapable() }
                Self.typeKeystrokes(text, letters: ascii)
            } else {
                Self.typeText(text)
            }
            return .success

        case .key(let keys):
            guard let (code, flags) = Self.parseKeyCombo(keys) else { return .failure("cannot parse key combo \(keys)") }
            await focusTargetIfNeeded()
            Self.pressKey(code, flags: flags)
            return .success

        case .scroll(let target, let dy):
            var point: CGPoint?
            if let t = target {
                guard let f = frame(t) ?? element(t).flatMap(Self.frame(of:)) else { return .failure("unknown target \(t)") }
                point = CGPoint(x: f.midX, y: f.midY)
            } else if pointerMode == .virtual {
                // No target: the middle of the target app's focused window, not wherever the
                // user's cursor happens to be.
                point = currentTarget().flatMap { Self.focusedWindowFrame(pid: $0.processIdentifier) }.map { CGPoint(x: $0.midX, y: $0.midY) }
            }
            if let p = point, Self.barCover(at: p) { return .failure("scroll \(AgentActivity.coveredByBarReason)") }
            if pointerMode == .virtual, let p = point, let w = VirtualMouse.topWindow(at: p),
               w.pid != ProcessInfo.processInfo.processIdentifier {
                notifyPointer(.scroll(p))
                if VirtualMouse.scroll(dy: dy, at: p, in: w) { return .success }
            }
            if let p = point { Self.moveMouse(to: p) }
            // Protocol: positive dy scrolls content down (towards the end); CG wheel is the opposite.
            let src = CGEventSource(stateID: .hidSystemState)
            Self.post(CGEvent(scrollWheelEvent2Source: src, units: .line, wheelCount: 1,
                              wheel1: Int32(clamping: -dy), wheel2: 0, wheel3: 0))
            return .success

        case .clickAt(let x, let y, let button, let count):
            let t = viewTarget(x, y, refuseControls: true)
            if let error = t.error { return .failure(error) }
            guard !VirtualMouse.userButtonDown else { return .failure("the user is holding the mouse button; not clicking") }
            notifyPointer(.click(t.point))
            let right = button == "right"
            let n = min(max(count ?? 1, 1), 2)
            if pointerMode == .virtual {
                // The agent's own pointer only: the user's mouse is never borrowed for this.
                guard let w = t.window, VirtualMouse.click(at: t.point, in: w, button: right ? .right : .left, count: n)
                else { return .failure("the agent's pointer cannot click there") }
                return .success
            }
            Self.realClick(at: t.point, right: right, count: n, restoreCursor: false)
            return .success

        case .moveTo(let x, let y):
            let t = viewTarget(x, y, refuseControls: false)
            if let error = t.error { return .failure(error) }
            notifyPointer(.move(t.point))
            if pointerMode == .virtual, let w = t.window, VirtualMouse.move(to: t.point, in: w) { return .success }
            if pointerMode == .system { Self.moveMouse(to: t.point); return .success }
            return .failure("cannot move the agent's pointer there")

        case .drag(let x, let y, let x2, let y2):
            let a = viewTarget(x, y, refuseControls: true)
            if let error = a.error { return .failure(error) }
            let b = viewTarget(x2, y2, refuseControls: false)
            if let error = b.error { return .failure("drag end: \(error)") }
            guard !VirtualMouse.userButtonDown else { return .failure("the user is holding the mouse button; not dragging") }
            notifyPointer(.click(a.point))
            if pointerMode == .virtual {
                guard let w = a.window, VirtualMouse.drag(from: a.point, to: b.point, in: w)
                else { return .failure("the agent's pointer cannot drag there") }
                notifyPointer(.move(b.point))
                return .success
            }
            Self.realDrag(from: a.point, to: b.point, restoreCursor: false)
            notifyPointer(.move(b.point))
            return .success

        case .openApp(let name):
            let (outcome, pid) = await Self.openApp(named: name)
            if let pid { lock.withLock { targetPid = pid } }
            return outcome

        case .wait, .done, .ask:
            return .success

        case .unknown(let n):
            return .failure("unsupported action \(n)")
        }
    }

    private func notifyPointer(_ e: PointerEvent) {
        onPointer?(e)
    }

    /// The screen point for window-image coordinates and the target app's window under it, or
    /// why the agent may not point there: no current image, out of range, our own bar or another
    /// app's window on top, or (`refuseControls`) a control the model can click by id, which
    /// keeps every accessible button behind the label-based confirm gate.
    private func viewTarget(_ x: Double, _ y: Double, refuseControls: Bool) -> (point: CGPoint, window: WindowHit?, error: String?) {
        guard let frame = lock.withLock({ viewFrame }) else {
            return (.zero, nil, "there is no view of this window to point into: use element ids")
        }
        guard let p = WindowView.point(x: x, y: y, in: frame) else {
            return (.zero, nil, "x and y must be between 0 and 1000")
        }
        if Self.barCover(at: p) { return (p, nil, "that point is \(AgentActivity.coveredByBarReason)") }
        guard let hit = VirtualMouse.topWindow(at: p) else { return (p, nil, "there is no window at that point") }
        if let pid = lock.withLock({ targetPid }), hit.pid != pid {
            return (p, nil, "another app's window is on top at that point")
        }
        if refuseControls, let refusal = controlRefusal(at: p) { return (p, nil, refusal) }
        return (p, hit, nil)
    }

    /// If a control of the latest observation is at `p` (or is the parent of what is there), the
    /// reason to click it by id instead.
    private func controlRefusal(at p: CGPoint) -> String? {
        let system = AXUIElementCreateSystemWide()
        _ = AXUIElementSetMessagingTimeout(system, 0.5)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(p.x), Float(p.y), &hit) == .success, var el = hit else { return nil }
        for _ in 0..<3 {
            let role = Self.compactRole(Self.stringAttr(el, "AXRole") ?? "")
            if WindowView.isPointable(role: role) {
                let known: (String, String)? = lock.withLock {
                    guard let id = idByElement[el], elementMap[id] != nil else { return nil }
                    return (id, labelMap[id] ?? "")
                }
                if let (id, label) = known {
                    return "\(id) (\(role) \"\(Self.truncate(label, 40))\") is at that point: click it by id"
                }
                // A control the list left out (past the element budget, or it appeared since):
                // a coordinate click would skip the label check a click by id gets. Refuse too.
                let label = Self.label(of: el)
                return "a \(role)\(label.isEmpty ? "" : " \"\(Self.truncate(label, 40))\"") is at that point but has no id in this observation: scroll to it or look again, then click it by id"
            }
            guard let parent = Self.elementAttr(el, "AXParent") else { break }
            el = parent
        }
        return nil
    }

    /// The frame of `pid`'s focused (else main) window in global Quartz coordinates (top-left
    /// origin), or nil. A synchronous AX call into that app: keep it off the main thread if the app
    /// may hang.
    public static func focusedWindowFrame(pid: pid_t) -> CGRect? {
        let app = AXUIElementCreateApplication(pid)
        guard let w = elementAttr(app, "AXFocusedWindow") ?? elementAttr(app, "AXMainWindow") else { return nil }
        return frame(of: w)
    }

    /// Keystrokes go to whichever app is active. If that is this process (the user just clicked
    /// the HUD), hand focus back to the target app first.
    private func focusTargetIfNeeded() async {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier,
              let pid = lock.withLock({ targetPid }),
              let app = NSRunningApplication(processIdentifier: pid) else { return }
        await Self.activate(app)
    }

    /// Elements of the latest observation first; with stable ids, an element seen earlier that
    /// the app still has is valid too.
    private func element(_ id: String) -> AXUIElement? {
        lock.lock(); defer { lock.unlock() }
        // Only ids of the latest observation: an element seen on an earlier screen (scrolled away,
        // in a closed panel) must not be pressable by id. `elementById` only keeps ids stable.
        return elementMap[id]
    }

    /// The label the latest observation gave an element, or nil if it had none or no such element.
    /// A lookup under the lock: no AX call, so it's cheap on the agent's critical path.
    public func label(forId id: String) -> String? {
        lock.withLock { labelMap[id] }
    }

    /// The role of an element of the latest observation for the confirm prompt: its compact role
    /// ("button") if on `displayRoles`, else `AgentActivity.unknownRole`; nil if no such element.
    /// Never the raw AXRole, which an app can set to any text. An AX call into the target app:
    /// keep it off the main thread.
    public func role(forId id: String) -> String? {
        guard let el = element(id) else { return nil }
        return Self.displayRole(Self.stringAttr(el, "AXRole") ?? "")
    }

    /// Roles the confirm prompt may name: the ones observation acts on or labels, plus text and
    /// images.
    static let displayRoles: Set<String> = actionableRoles.union(textBearingRoles).union(["statictext", "image"])

    static func displayRole(_ raw: String) -> String {
        let role = compactRole(raw)
        return displayRoles.contains(role) ? role : AgentActivity.unknownRole
    }

    /// True when the topmost window at `p` is one of our own (the floating bar).
    static func barCover(at p: CGPoint) -> Bool {
        VirtualMouse.topWindow(at: p)?.pid == getpid()
    }

    /// Live center of `el`'s frame; a far off-screen point when it has none, so nothing can match.
    static func centerPoint(of el: AXUIElement) -> CGPoint {
        guard let f = frame(of: el) else { return CGPoint(x: -99999, y: -99999) }
        return CGPoint(x: f.midX, y: f.midY)
    }

    private func frame(_ id: String) -> CGRect? {
        lock.lock(); defer { lock.unlock() }
        return frameMap[id]
    }

    // MARK: AX helpers

    static func attr(_ el: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, name as CFString, &value) == .success else { return nil }
        return value
    }

    static func stringAttr(_ el: AXUIElement, _ name: String) -> String? {
        guard let s = attr(el, name) as? String, !s.isEmpty else { return nil }
        return s
    }

    static func boolAttr(_ el: AXUIElement, _ name: String) -> Bool? {
        (attr(el, name) as? NSNumber)?.boolValue
    }

    static func elementAttr(_ el: AXUIElement, _ name: String) -> AXUIElement? {
        guard let v = attr(el, name), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    static func children(_ el: AXUIElement) -> [AXUIElement]? {
        attr(el, "AXChildren") as? [AXUIElement]
    }

    static func frame(of el: AXUIElement) -> CGRect? {
        guard let p = attr(el, "AXPosition"), CFGetTypeID(p) == AXValueGetTypeID(),
              let s = attr(el, "AXSize"), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &point),
              AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: point, size: size)
    }

    static func label(of el: AXUIElement) -> String {
        let s = stringAttr(el, "AXTitle") ?? stringAttr(el, "AXDescription")
            ?? stringAttr(el, "AXPlaceholderValue") ?? stringAttr(el, "AXHelp") ?? ""
        return truncate(s, 80)
    }

    static func valueString(_ el: AXUIElement) -> String? {
        guard let v = attr(el, "AXValue") else { return nil }
        if let s = v as? String { return s.isEmpty ? nil : truncate(s, 200) }
        if let n = v as? NSNumber { return n.stringValue }
        return nil
    }

    /// "AXButton" -> "button", "AXTextField" -> "textfield".
    // MARK: Menu bar

    static let servicesTitles: Set<String> = ["Services", "서비스"]

    /// At most this many items of open menus are listed.
    static let maxMenuItems = 60

    /// The app's menu bar titles, and the items of the menu (and submenu) that is open. Native
    /// apps keep many commands only there; apps that draw their own UI (Blender) still have one.
    static func menuElements(_ axApp: AXUIElement) -> [(element: Element, ax: AXUIElement, frame: CGRect?)] {
        guard let bar = elementAttr(axApp, "AXMenuBar"), let items = children(bar) else { return [] }
        var out: [(element: Element, ax: AXUIElement, frame: CGRect?)] = []
        var listed = 0
        for (i, item) in items.enumerated() where i > 0 { // the first is the system's Apple menu
            _ = AXUIElementSetMessagingTimeout(item, 0.3)
            guard let title = stringAttr(item, "AXTitle"), !title.isEmpty else { continue }
            let f = frame(of: item)
            out.append((Element(id: "", role: "menubaritem", label: title, frame: f.map(rounded)), item, f))
            // The application menu (the app's own name) holds Quit, Hide, Log Out and Services:
            // its title is listed, its items never are.
            if i > 1, boolAttr(item, "AXSelected") == true, let menu = children(item)?.first {
                appendMenuItems(of: menu, depth: 0, listed: &listed, into: &out)
            }
        }
        return out
    }

    private static func appendMenuItems(of menu: AXUIElement, depth: Int, listed: inout Int,
                                        into out: inout [(element: Element, ax: AXUIElement, frame: CGRect?)]) {
        for item in children(menu) ?? [] {
            guard listed < maxMenuItems else { return }
            guard let title = stringAttr(item, "AXTitle"), !title.isEmpty else { continue } // separator
            // Services run other apps on the selection.
            guard !servicesTitles.contains(title) else { continue }
            let keys = shortcut(char: stringAttr(item, "AXMenuItemCmdChar"),
                                modifiers: numberAttr(item, "AXMenuItemCmdModifiers"))
            let f = frame(of: item)
            var e = Element(id: "", role: "menuitem", label: title, value: keys, frame: f.map(rounded))
            if boolAttr(item, "AXEnabled") == false { e.enabled = false }
            out.append((e, item, f))
            listed += 1
            if depth < 2, boolAttr(item, "AXSelected") == true, let sub = children(item)?.first {
                appendMenuItems(of: sub, depth: depth + 1, listed: &listed, into: &out)
            }
        }
    }

    /// A menu item's shortcut as a key action would write it ("cmd+shift+s"), from AX's command
    /// character and modifier mask (1 shift, 2 option, 4 control, 8 no command).
    static func shortcut(char: String?, modifiers: Int?) -> String? {
        guard let char, let key = char.lowercased().first, key.isASCII, !key.isWhitespace else { return nil }
        let m = modifiers ?? 0
        var parts: [String] = []
        if m & 8 == 0 { parts.append("cmd") }
        if m & 4 != 0 { parts.append("ctrl") }
        if m & 2 != 0 { parts.append("alt") }
        if m & 1 != 0 || (char.first?.isUppercase == true && char.first?.isLetter == true) { parts.append("shift") }
        parts.append(String(key))
        return parts.joined(separator: "+")
    }

    static func numberAttr(_ el: AXUIElement, _ name: String) -> Int? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success else { return nil }
        return (v as? NSNumber)?.intValue
    }

    static func compactRole(_ role: String) -> String {
        (role.hasPrefix("AX") ? String(role.dropFirst(2)) : role).lowercased()
    }

    static let actionableRoles: Set<String> = [
        "button", "textfield", "textarea", "checkbox", "radiobutton", "popupbutton", "menubutton",
        "combobox", "link", "menuitem", "slider", "tab", "searchfield", "incrementor", "disclosuretriangle",
        "window", "sheet", "dialog", "cell", "row",
    ]

    static func isInteresting(role: String, label: String, value: String?) -> Bool {
        actionableRoles.contains(role) || !label.isEmpty || (value != nil && role == "statictext")
    }

    static func truncate(_ s: String, _ n: Int) -> String {
        s.count <= n ? s : String(s.prefix(n)) + "…"
    }

    // MARK: CGEvent helpers

    /// Posts `ev` tagged as ours, so the input monitor does not mistake it for the user.
    static func post(_ ev: CGEvent?) {
        guard let ev else { return }
        ev.setIntegerValueField(.eventSourceUserData, value: syntheticEventTag)
        ev.post(tap: .cghidEventTap)
    }

    /// Where a real click on `el` would land on `el` itself, or nil (then AXPress is used).
    /// The frame is read live, not taken from the observation: the page may have scrolled or an
    /// overlay may have appeared since, and a coordinate click must never hit something the model
    /// did not choose. Checks that no other window is on top there, and that the accessibility
    /// hit test at that point returns `el` or one of its descendants.
    static func verifiedClickPoint(for el: AXUIElement) -> (point: CGPoint, window: WindowHit)? {
        guard let f = frame(of: el), f.width >= 1, f.height >= 1, let pid = pid(of: el) else { return nil }
        let p = centerPoint(of: el)
        guard let window = VirtualMouse.topWindow(at: p), window.pid == pid else { return nil }
        let app = AXUIElementCreateApplication(pid)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(p.x), Float(p.y), &hit) == .success,
              var node = hit else { return nil }
        for _ in 0..<12 {
            if CFEqual(node, el) { return (p, window) }
            guard let parent = elementAttr(node, "AXParent") else { return nil }
            node = parent
        }
        return nil
    }

    static func pid(of el: AXUIElement) -> pid_t? {
        var pid: pid_t = 0
        return AXUIElementGetPid(el, &pid) == .success ? pid : nil
    }

    static func moveMouse(to p: CGPoint) {
        let src = CGEventSource(stateID: .hidSystemState)
        post(CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left))
    }

    /// A real click (right button and double click too) at `p`; with `restoreCursor` the cursor
    /// goes back to where the user had it.
    static func realClick(at p: CGPoint, right: Bool, count: Int, restoreCursor: Bool) {
        let saved = restoreCursor ? VirtualMouse.cursorLocation : nil
        let src = CGEventSource(stateID: .hidSystemState)
        let button: CGMouseButton = right ? .right : .left
        let (down, up): (CGEventType, CGEventType) = right ? (.rightMouseDown, .rightMouseUp) : (.leftMouseDown, .leftMouseUp)
        moveMouse(to: p)
        for n in 1...max(1, count) {
            for type in [down, up] {
                let ev = CGEvent(mouseEventSource: src, mouseType: type, mouseCursorPosition: p, mouseButton: button)
                ev?.setIntegerValueField(.mouseEventClickState, value: Int64(n))
                post(ev)
                usleep(type == down ? 10_000 : 30_000)
            }
        }
        if let saved, hypot(saved.x - p.x, saved.y - p.y) > 0.5 { moveMouse(to: saved) }
    }

    /// A real left-button drag from `a` to `b` in small steps.
    static func realDrag(from a: CGPoint, to b: CGPoint, restoreCursor: Bool) {
        let saved = restoreCursor ? VirtualMouse.cursorLocation : nil
        let src = CGEventSource(stateID: .hidSystemState)
        moveMouse(to: a)
        post(CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: a, mouseButton: .left))
        for p in VirtualMouse.dragPath(from: a, to: b) {
            usleep(12_000)
            post(CGEvent(mouseEventSource: src, mouseType: .leftMouseDragged, mouseCursorPosition: p, mouseButton: .left))
        }
        post(CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: b, mouseButton: .left))
        if let saved { usleep(5_000); moveMouse(to: saved) }
    }

    static func click(at p: CGPoint) {
        let src = CGEventSource(stateID: .hidSystemState)
        moveMouse(to: p)
        post(CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: p, mouseButton: .left))
        usleep(10_000)
        post(CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: p, mouseButton: .left))
    }

    /// Types text; `\n` and `\t` become real Return / Tab key presses. Posted as a Unicode
    /// string they are just characters, so "url\n" filled the address bar without submitting it.
    static func typeText(_ text: String) {
        var run = ""
        for ch in text {
            switch ch {
            case "\n", "\r", "\r\n":
                if !run.isEmpty { typeUnicode(run); run = "" }
                usleep(20_000)
                pressKey(36, flags: []) // kVK_Return
            case "\t":
                if !run.isEmpty { typeUnicode(run); run = "" }
                pressKey(48, flags: []) // kVK_Tab
            default:
                run.append(ch)
            }
        }
        if !run.isEmpty { typeUnicode(run) }
    }

    /// Types `text` as real key presses (US key codes, shift where needed), for apps that ignore
    /// Unicode-string events. Letters go as key presses only with `letters` (an ASCII input
    /// source: with a Korean one they would come out as Hangul), else as Unicode; digits,
    /// punctuation and space sit on the same keys in both, so they always go as key presses.
    /// Characters with no US key (Hangul) are typed as Unicode.
    static func typeKeystrokes(_ text: String, letters: Bool) {
        for ch in text {
            switch ch {
            case "\n", "\r", "\r\n":
                usleep(20_000)
                pressKey(36, flags: [])
            case "\t":
                pressKey(48, flags: [])
            default:
                if let k = keystroke(for: ch), letters || !ch.isLetter {
                    pressKey(k.code, flags: k.shift ? .maskShift : [])
                    usleep(8_000)
                } else {
                    typeUnicode(String(ch))
                }
            }
        }
    }

    /// The US-layout key (and whether shift is held) that types `ch`, or nil.
    static func keystroke(for ch: Character) -> (code: CGKeyCode, shift: Bool)? {
        if ch == " " { return (49, false) }
        let s = String(ch)
        if let code = keyCodes[s], s.count == 1 { return (code, false) }
        if ch.isUppercase, ch.isASCII, let code = keyCodes[s.lowercased()] { return (code, true) }
        if let base = shiftedSymbols[ch], let code = keyCodes[String(base)] { return (code, true) }
        return nil
    }

    /// Shifted US symbols and the unshifted key they are on.
    static let shiftedSymbols: [Character: Character] = [
        "!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6", "&": "7", "*": "8", "(": "9", ")": "0",
        "_": "-", "+": "=", "{": "[", "}": "]", "|": "\\", ":": ";", "\"": "'", "<": ",", ">": ".", "?": "/", "~": "`",
    ]

    /// Whether the current keyboard input source types ASCII letters (U.S., ABC), not Hangul.
    /// Main thread only.
    @MainActor
    static func inputSourceIsASCIICapable() -> Bool {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyInputSourceIsASCIICapable) else { return false }
        return Unmanaged<CFBoolean>.fromOpaque(raw).takeUnretainedValue() == kCFBooleanTrue
    }

    /// Types arbitrary Unicode (incl. Hangul) independent of the keyboard layout.
    static func typeUnicode(_ text: String) {
        let src = CGEventSource(stateID: .hidSystemState)
        let units = Array(text.utf16)
        var i = 0
        while i < units.count {
            let chunk = Array(units[i..<min(i + 16, units.count)])
            for keyDown in [true, false] {
                guard let ev = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: keyDown) else { continue }
                ev.flags = []
                ev.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                post(ev)
            }
            usleep(3_000)
            i += 16
        }
    }

    static func pressKey(_ code: CGKeyCode, flags: CGEventFlags) {
        let src = CGEventSource(stateID: .hidSystemState)
        for keyDown in [true, false] {
            guard let ev = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: keyDown) else { continue }
            ev.flags = flags
            post(ev)
        }
    }

    /// "cmd+shift+s" -> (kVK_ANSI_S, [.maskCommand, .maskShift]).
    static func parseKeyCombo(_ combo: String) -> (CGKeyCode, CGEventFlags)? {
        let parts = combo.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let keyName = parts.last, !keyName.isEmpty else { return nil }
        var flags: CGEventFlags = []
        for m in parts.dropLast() {
            switch m {
            case "cmd", "command", "meta", "super": flags.insert(.maskCommand)
            case "shift": flags.insert(.maskShift)
            case "alt", "opt", "option": flags.insert(.maskAlternate)
            case "ctrl", "control": flags.insert(.maskControl)
            case "fn": flags.insert(.maskSecondaryFn)
            default: return nil
            }
        }
        guard let code = keyCodes[keyName] else { return nil }
        return (code, flags)
    }

    /// US-ANSI virtual key codes (Carbon kVK_*).
    static let keyCodes: [String: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
        "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
        "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26,
        "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35,
        "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45,
        "m": 46, ".": 47, "`": 50,
        "return": 36, "enter": 36, "tab": 48, "space": 49, "delete": 51, "backspace": 51,
        "escape": 53, "esc": 53, "forwarddelete": 117, "home": 115, "end": 119,
        "pageup": 116, "pagedown": 121, "left": 123, "right": 124, "down": 125, "up": 126,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97,
        "f7": 98, "f8": 100, "f9": 101, "f10": 109, "f11": 103, "f12": 111,
        // Keypad (Blender's views: numpad1 front, numpad3 side, numpad7 top, numpad5 ortho).
        "numpad0": 82, "numpad1": 83, "numpad2": 84, "numpad3": 85, "numpad4": 86, "numpad5": 87,
        "numpad6": 88, "numpad7": 89, "numpad8": 91, "numpad9": 92, "numpad.": 65, "numpad+": 69,
        "numpad-": 78, "numpad*": 67, "numpad/": 75, "numpadenter": 76,
    ]

    // MARK: Apps

    /// Brings `app` to the front. `activate(options:)` is only a request since macOS 14 and is
    /// ignored when this process is not active (it was: "open_app Chrome" left System Settings in
    /// front three times), so go through Launch Services like a Dock click, then wait until its
    /// window is actually front-most.
    static func activate(_ app: NSRunningApplication) async {
        if let url = app.bundleURL {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: config)
        } else {
            app.activate()
        }
        await waitUntilFront(app.processIdentifier)
    }

    static func waitUntilFront(_ pid: pid_t, timeout: TimeInterval = 2) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, frontmostAppPid() != pid {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    /// Opens or activates the app; returns its pid on success.
    static func openApp(named name: String) async -> (ActionOutcome, pid_t?) {
        // An app name, not a path: "../../Downloads/Evil" must not launch an arbitrary bundle.
        guard !name.isEmpty, name.count <= 100, !name.contains("/"), !name.contains(".."),
              !name.contains(":"), !name.hasPrefix("~") else {
            return (.failure("not an application name: \(name)"), nil)
        }
        let lower = name.lowercased()
        if let running = NSWorkspace.shared.runningApplications.first(where: {
            $0.localizedName?.lowercased() == lower && $0.activationPolicy == .regular
        }) {
            if isBlocked(running) || isOwnApp(bundleId: running.bundleIdentifier, pid: running.processIdentifier) {
                return (.failure("\(name) is blocked for the agent"), nil)
            }
            await activate(running)
            return (.success, running.processIdentifier)
        }
        let fm = FileManager.default
        let dirs = ["/Applications", "/System/Applications", "/System/Applications/Utilities",
                    NSHomeDirectory() + "/Applications"]
        guard let url = dirs.map({ URL(fileURLWithPath: $0).appendingPathComponent("\(name).app") })
            .first(where: { fm.fileExists(atPath: $0.path) }) else {
            return (.failure("application not found: \(name)"), nil)
        }
        if let id = Bundle(url: url)?.bundleIdentifier, isBlocked(bundleId: id) || isOwnApp(bundleId: id, pid: nil) {
            return (.failure("\(name) is blocked for the agent"), nil)
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        do {
            let app = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
            await waitUntilFront(app.processIdentifier, timeout: 5) // let the window appear
            return (.success, app.processIdentifier)
        } catch {
            return (.failure(error.localizedDescription), nil)
        }
    }

    // MARK: Screenshot

    static func screenshotPNGBase64() async -> String? {
        #if canImport(ScreenCaptureKit)
        if #available(macOS 14.0, *) {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard let display = content.displays.first else { return nil }
                let filter = SCContentFilter(display: display, excludingWindows: [])
                let cfg = SCStreamConfiguration()
                cfg.width = display.width
                cfg.height = display.height
                let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
                let rep = NSBitmapImageRep(cgImage: image)
                return rep.representation(using: .png, properties: [:])?.base64EncodedString()
            } catch {
                return nil
            }
        }
        #endif
        return nil
    }
}
#endif
