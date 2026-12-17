import Foundation

// Messages of the open-skydive bridge protocol (docs/PROTOCOL.md; v0.3 live mode: docs/LIVE.md).
// NDJSON over stdio; `type` selects the message, `action` selects the Action.

/// String-backed coding key so every message can be (de)coded through one flat container.
struct Key: CodingKey {
    var stringValue: String
    init(_ s: String) { stringValue = s }
    init?(stringValue: String) { self.stringValue = stringValue }
    var intValue: Int? { nil }
    init?(intValue: Int) { nil }
}

// MARK: - Element / Observation

/// Compact accessibility-tree node. `id` is only stable within one observation.
public struct Element: Codable, Equatable, Sendable {
    public var id: String
    public var role: String
    public var label: String
    public var value: String?
    /// `[x, y, w, h]` in global screen points (top-left origin).
    public var frame: [Double]?
    public var enabled: Bool?

    public init(id: String, role: String, label: String, value: String? = nil,
                frame: [Double]? = nil, enabled: Bool? = nil) {
        self.id = id; self.role = role; self.label = label
        self.value = value; self.frame = frame; self.enabled = enabled
    }
}

/// v0.3: a JPEG of one changed screen region, so a vision model can look at just what changed
/// instead of a full-screen image.
public struct Crop: Codable, Equatable, Sendable {
    /// `[x, y, w, h]` in global screen points (top-left origin).
    public var rect: [Double]
    public var jpegB64: String

    public init(rect: [Double], jpegB64: String) { self.rect = rect; self.jpegB64 = jpegB64 }

    enum CodingKeys: String, CodingKey {
        case rect
        case jpegB64 = "jpeg_b64"
    }
}

public struct Observation: Equatable, Sendable {
    public var seq: UInt64
    public var app: String
    public var ui: [Element]
    public var screenshotPngB64: String?
    public var note: String?
    /// v0.3: screen areas (`[x, y, w, h]`, points) that changed since the previous observation.
    /// Nil when the host cannot watch the screen; empty when it can and nothing changed.
    public var regions: [[Double]]?
    /// v0.3: crops of the largest changed regions (vision on and screen watching available).
    public var crops: [Crop]?
    /// v0.3: how long the host waited for the screen to settle (only for `settle: true` requests).
    public var settledMs: UInt64?
    /// An image of the whole target window (`rect` = its frame in points), attached when the UI
    /// tree is too sparse to act on. `click_at`, `move_to` and `drag` point into it.
    public var window: Crop?

    public init(seq: UInt64 = 0, app: String, ui: [Element],
                screenshotPngB64: String? = nil, note: String? = nil,
                regions: [[Double]]? = nil, crops: [Crop]? = nil, settledMs: UInt64? = nil,
                window: Crop? = nil) {
        self.seq = seq; self.app = app; self.ui = ui
        self.screenshotPngB64 = screenshotPngB64; self.note = note
        self.regions = regions; self.crops = crops; self.settledMs = settledMs
        self.window = window
    }
}

// MARK: - Action

public struct Action: Codable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case click(target: String)
        case typeText(text: String)
        case key(keys: String)
        case scroll(target: String?, dy: Int)
        case openApp(name: String)
        /// A point of the latest window image, `x`/`y` from 0 to 1000 across its width and height.
        /// `button` "left" (nil) or "right"; `count` 1 (nil) or 2.
        case clickAt(x: Double, y: Double, button: String?, count: Int?)
        /// Hover a point of the latest window image.
        case moveTo(x: Double, y: Double)
        /// Press at (`x`,`y`), move to (`x2`,`y2`), release; window-image coordinates.
        case drag(x: Double, y: Double, x2: Double, y2: Double)
        case wait(ms: Int)
        case done(summary: String)
        case ask(question: String)
        /// An action name this host does not know; executing it yields `ok=false`.
        case unknown(name: String)
    }

    public var kind: Kind
    public var irreversible: Bool?

    public init(_ kind: Kind, irreversible: Bool? = nil) {
        self.kind = kind; self.irreversible = irreversible
    }

    public static func click(_ target: String) -> Action { Action(.click(target: target)) }
    public static func typeText(_ text: String) -> Action { Action(.typeText(text: text)) }
    public static func key(_ keys: String) -> Action { Action(.key(keys: keys)) }
    public static func scroll(_ target: String?, dy: Int) -> Action { Action(.scroll(target: target, dy: dy)) }
    public static func openApp(_ name: String) -> Action { Action(.openApp(name: name)) }
    public static func wait(_ ms: Int) -> Action { Action(.wait(ms: ms)) }
    public static func done(_ summary: String) -> Action { Action(.done(summary: summary)) }
    public static func ask(_ question: String) -> Action { Action(.ask(question: question)) }

    /// Wire name (`"action"` field).
    public var name: String {
        switch kind {
        case .click: return "click"
        case .typeText: return "type"
        case .key: return "key"
        case .scroll: return "scroll"
        case .openApp: return "open_app"
        case .clickAt: return "click_at"
        case .moveTo: return "move_to"
        case .drag: return "drag"
        case .wait: return "wait"
        case .done: return "done"
        case .ask: return "ask"
        case .unknown(let n): return n
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        let name = try c.decode(String.self, forKey: Key("action"))
        func str(_ k: String) throws -> String { try c.decode(String.self, forKey: Key(k)) }
        // Numbers come from the model: a huge or non-finite one must fail to decode, never trap
        // in a later Int(...) conversion.
        func num(_ k: String) throws -> Double {
            let d = try c.decode(Double.self, forKey: Key(k))
            guard d.isFinite, abs(d) <= 1_000_000 else {
                throw DecodingError.dataCorruptedError(forKey: Key(k), in: c, debugDescription: "out of range")
            }
            return d
        }
        func int(_ k: String) throws -> Int {
            if let i = try? c.decode(Int.self, forKey: Key(k)) { return i }
            return Int(try num(k).rounded())
        }
        switch name {
        case "click": kind = .click(target: try str("target"))
        case "type": kind = .typeText(text: try str("text"))
        case "key": kind = .key(keys: try str("keys"))
        case "scroll":
            kind = .scroll(target: try c.decodeIfPresent(String.self, forKey: Key("target")),
                           dy: (try? int("dy")) ?? 0)
        case "open_app": kind = .openApp(name: try str("name"))
        case "click_at":
            kind = .clickAt(x: try num("x"), y: try num("y"),
                            button: try c.decodeIfPresent(String.self, forKey: Key("button")),
                            count: try? int("count"))
        case "move_to": kind = .moveTo(x: try num("x"), y: try num("y"))
        case "drag": kind = .drag(x: try num("x"), y: try num("y"), x2: try num("x2"), y2: try num("y2"))
        case "wait": kind = .wait(ms: (try? int("ms")) ?? 0)
        case "done": kind = .done(summary: (try? str("summary")) ?? "")
        case "ask": kind = .ask(question: (try? str("question")) ?? "")
        default: kind = .unknown(name: name)
        }
        irreversible = try c.decodeIfPresent(Bool.self, forKey: Key("irreversible"))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(name, forKey: Key("action"))
        switch kind {
        case .click(let t): try c.encode(t, forKey: Key("target"))
        case .typeText(let t): try c.encode(t, forKey: Key("text"))
        case .key(let k): try c.encode(k, forKey: Key("keys"))
        case .scroll(let t, let dy):
            try c.encodeIfPresent(t, forKey: Key("target"))
            try c.encode(dy, forKey: Key("dy"))
        case .openApp(let n): try c.encode(n, forKey: Key("name"))
        case .clickAt(let x, let y, let button, let count):
            try c.encode(x, forKey: Key("x")); try c.encode(y, forKey: Key("y"))
            try c.encodeIfPresent(button, forKey: Key("button")); try c.encodeIfPresent(count, forKey: Key("count"))
        case .moveTo(let x, let y):
            try c.encode(x, forKey: Key("x")); try c.encode(y, forKey: Key("y"))
        case .drag(let x, let y, let x2, let y2):
            try c.encode(x, forKey: Key("x")); try c.encode(y, forKey: Key("y"))
            try c.encode(x2, forKey: Key("x2")); try c.encode(y2, forKey: Key("y2"))
        case .wait(let ms): try c.encode(ms, forKey: Key("ms"))
        case .done(let s): try c.encode(s, forKey: Key("summary"))
        case .ask(let q): try c.encode(q, forKey: Key("question"))
        case .unknown: break
        }
        try c.encodeIfPresent(irreversible, forKey: Key("irreversible"))
    }

    /// Short human-readable rendering for logs.
    public var compactDescription: String {
        var s: String
        switch kind {
        case .click(let t): s = "click \(t)"
        case .typeText(let t): s = "type \"\(t)\""
        case .key(let k): s = "key \(k)"
        case .scroll(let t, let dy): s = "scroll \(t ?? "-") dy=\(dy)"
        case .openApp(let n): s = "open_app \(n)"
        case .clickAt(let x, let y, let b, let n):
            s = "click_at (\(Int(x)),\(Int(y)))" + (b.map { " \($0)" } ?? "") + ((n ?? 1) > 1 ? " ×\(n!)" : "")
        case .moveTo(let x, let y): s = "move_to (\(Int(x)),\(Int(y)))"
        case .drag(let x, let y, let x2, let y2): s = "drag (\(Int(x)),\(Int(y)))→(\(Int(x2)),\(Int(y2)))"
        case .wait(let ms): s = "wait \(ms)ms"
        case .done(let sm): s = "done: \(sm)"
        case .ask(let q): s = "ask: \(q)"
        case .unknown(let n): s = "unknown(\(n))"
        }
        if irreversible == true { s += " [irreversible]" }
        return s
    }
}

// MARK: - Host -> Core

public struct ActionResult: Equatable, Sendable {
    public var id: String
    public var ok: Bool
    public var error: String?
    public init(id: String, ok: Bool, error: String? = nil) { self.id = id; self.ok = ok; self.error = error }
}

public enum HostMessage: Codable, Equatable, Sendable {
    case start(task: String)
    case observation(Observation)
    case actionResult(ActionResult)
    case confirm(id: String, approved: Bool)
    case interrupt(text: String)
    /// v0.2: forget the core's conversation memory; the next `start` begins fresh.
    case reset
    case shutdown
    /// v0.3 (live mode): user speech or a typed command. `final: false` only says that speech
    /// started (the text may be partial); the core uses it to warm its cache, never as a goal.
    case utterance(text: String, final: Bool)
    /// v0.3 (live mode): real user input (`"mouse"` / `"keyboard"`) or the Stop button
    /// (`"stop"`); the core pauses and dispatches nothing until the next utterance.
    case userActivity(kind: String)

    public var type: String {
        switch self {
        case .start: return "start"
        case .observation: return "observation"
        case .actionResult: return "action_result"
        case .confirm: return "confirm"
        case .interrupt: return "interrupt"
        case .reset: return "reset"
        case .shutdown: return "shutdown"
        case .utterance: return "utterance"
        case .userActivity: return "user_activity"
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(type, forKey: Key("type"))
        switch self {
        case .start(let task): try c.encode(task, forKey: Key("task"))
        case .observation(let o):
            try c.encode(o.seq, forKey: Key("seq"))
            try c.encode(o.app, forKey: Key("app"))
            try c.encode(o.ui, forKey: Key("ui"))
            try c.encodeIfPresent(o.screenshotPngB64, forKey: Key("screenshot_png_b64"))
            try c.encodeIfPresent(o.note, forKey: Key("note"))
            try c.encodeIfPresent(o.regions, forKey: Key("regions"))
            try c.encodeIfPresent(o.crops, forKey: Key("crops"))
            try c.encodeIfPresent(o.settledMs, forKey: Key("settled_ms"))
            try c.encodeIfPresent(o.window, forKey: Key("window"))
        case .actionResult(let r):
            try c.encode(r.id, forKey: Key("id"))
            try c.encode(r.ok, forKey: Key("ok"))
            try c.encodeIfPresent(r.error, forKey: Key("error"))
        case .confirm(let id, let approved):
            try c.encode(id, forKey: Key("id"))
            try c.encode(approved, forKey: Key("approved"))
        case .interrupt(let text): try c.encode(text, forKey: Key("text"))
        case .utterance(let text, let isFinal):
            try c.encode(text, forKey: Key("text"))
            try c.encode(isFinal, forKey: Key("final"))
        case .userActivity(let kind): try c.encode(kind, forKey: Key("kind"))
        case .reset, .shutdown: break
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        let type = try c.decode(String.self, forKey: Key("type"))
        switch type {
        case "start": self = .start(task: try c.decode(String.self, forKey: Key("task")))
        case "observation":
            self = .observation(Observation(
                seq: try c.decode(UInt64.self, forKey: Key("seq")),
                app: try c.decode(String.self, forKey: Key("app")),
                ui: try c.decode([Element].self, forKey: Key("ui")),
                screenshotPngB64: try c.decodeIfPresent(String.self, forKey: Key("screenshot_png_b64")),
                note: try c.decodeIfPresent(String.self, forKey: Key("note")),
                regions: try c.decodeIfPresent([[Double]].self, forKey: Key("regions")),
                crops: try c.decodeIfPresent([Crop].self, forKey: Key("crops")),
                settledMs: try c.decodeIfPresent(UInt64.self, forKey: Key("settled_ms")),
                window: try c.decodeIfPresent(Crop.self, forKey: Key("window"))))
        case "action_result":
            self = .actionResult(ActionResult(
                id: try c.decode(String.self, forKey: Key("id")),
                ok: try c.decode(Bool.self, forKey: Key("ok")),
                error: try c.decodeIfPresent(String.self, forKey: Key("error"))))
        case "confirm":
            self = .confirm(id: try c.decode(String.self, forKey: Key("id")),
                            approved: try c.decode(Bool.self, forKey: Key("approved")))
        case "interrupt": self = .interrupt(text: try c.decode(String.self, forKey: Key("text")))
        case "reset": self = .reset
        case "shutdown": self = .shutdown
        case "utterance":
            self = .utterance(text: try c.decode(String.self, forKey: Key("text")),
                              final: try c.decode(Bool.self, forKey: Key("final")))
        case "user_activity": self = .userActivity(kind: try c.decode(String.self, forKey: Key("kind")))
        default:
            throw DecodingError.dataCorruptedError(forKey: Key("type"), in: c,
                                                   debugDescription: "unknown host message type \(type)")
        }
    }
}

// MARK: - Core -> Host

public struct Metrics: Equatable, Sendable {
    public var step: UInt32
    public var ttftMs: UInt64
    public var firstActionMs: UInt64?
    public var totalMs: UInt64
    public var actions: UInt32
    public init(step: UInt32, ttftMs: UInt64, firstActionMs: UInt64? = nil, totalMs: UInt64, actions: UInt32) {
        self.step = step; self.ttftMs = ttftMs; self.firstActionMs = firstActionMs
        self.totalMs = totalMs; self.actions = actions
    }
}

public enum AgentEvent: Codable, Equatable, Sendable {
    case ready(model: String, baseURL: String)
    /// v0.3 adds `settle` (wait for the screen to stop changing first, at most `maxWaitMs`).
    /// Both default so v0.2 call sites and messages keep working.
    case requestObservation(seq: UInt64, settle: Bool = false, maxWaitMs: UInt64? = nil)
    case action(id: String, step: UInt32, action: Action)
    case confirmRequest(id: String, action: Action, reason: String)
    case metrics(Metrics)
    case log(level: String, message: String)
    case finished(summary: String, steps: UInt32, ok: Bool)
    case error(message: String)
    /// v0.3 (live mode): `"idle"`, `"acting"` or `"paused"`.
    case state(String)
    /// Forward-compatible catch-all for message types this host does not know.
    case unknown(type: String)

    public var type: String {
        switch self {
        case .ready: return "ready"
        case .requestObservation: return "request_observation"
        case .action: return "action"
        case .confirmRequest: return "confirm_request"
        case .metrics: return "metrics"
        case .log: return "log"
        case .finished: return "finished"
        case .error: return "error"
        case .state: return "state"
        case .unknown(let t): return t
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        func s(_ k: String) throws -> String { try c.decode(String.self, forKey: Key(k)) }
        let type = try s("type")
        switch type {
        case "ready": self = .ready(model: try s("model"), baseURL: try s("base_url"))
        case "request_observation":
            self = .requestObservation(seq: try c.decode(UInt64.self, forKey: Key("seq")),
                                       settle: try c.decodeIfPresent(Bool.self, forKey: Key("settle")) ?? false,
                                       maxWaitMs: try c.decodeIfPresent(UInt64.self, forKey: Key("max_wait_ms")))
        case "action":
            self = .action(id: try s("id"), step: try c.decode(UInt32.self, forKey: Key("step")),
                           action: try c.decode(Action.self, forKey: Key("action")))
        case "confirm_request":
            self = .confirmRequest(id: try s("id"), action: try c.decode(Action.self, forKey: Key("action")),
                                   reason: try s("reason"))
        case "metrics":
            self = .metrics(Metrics(
                step: try c.decode(UInt32.self, forKey: Key("step")),
                ttftMs: try c.decode(UInt64.self, forKey: Key("ttft_ms")),
                firstActionMs: try c.decodeIfPresent(UInt64.self, forKey: Key("first_action_ms")),
                totalMs: try c.decode(UInt64.self, forKey: Key("total_ms")),
                actions: try c.decode(UInt32.self, forKey: Key("actions"))))
        case "log": self = .log(level: try s("level"), message: try s("message"))
        case "finished":
            self = .finished(summary: try s("summary"), steps: try c.decode(UInt32.self, forKey: Key("steps")),
                             ok: try c.decode(Bool.self, forKey: Key("ok")))
        case "error": self = .error(message: try s("message"))
        case "state": self = .state(try s("state"))
        default: self = .unknown(type: type)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(type, forKey: Key("type"))
        switch self {
        case .ready(let m, let b):
            try c.encode(m, forKey: Key("model")); try c.encode(b, forKey: Key("base_url"))
        case .requestObservation(let seq, let settle, let maxWaitMs):
            try c.encode(seq, forKey: Key("seq"))
            // `settle: false` is the default and stays off the wire, like a v0.2 core sends it.
            if settle { try c.encode(true, forKey: Key("settle")) }
            try c.encodeIfPresent(maxWaitMs, forKey: Key("max_wait_ms"))
        case .action(let id, let step, let a):
            try c.encode(id, forKey: Key("id")); try c.encode(step, forKey: Key("step"))
            try c.encode(a, forKey: Key("action"))
        case .confirmRequest(let id, let a, let r):
            try c.encode(id, forKey: Key("id")); try c.encode(a, forKey: Key("action"))
            try c.encode(r, forKey: Key("reason"))
        case .metrics(let m):
            try c.encode(m.step, forKey: Key("step")); try c.encode(m.ttftMs, forKey: Key("ttft_ms"))
            try c.encodeIfPresent(m.firstActionMs, forKey: Key("first_action_ms"))
            try c.encode(m.totalMs, forKey: Key("total_ms")); try c.encode(m.actions, forKey: Key("actions"))
        case .log(let l, let m):
            try c.encode(l, forKey: Key("level")); try c.encode(m, forKey: Key("message"))
        case .finished(let s, let st, let ok):
            try c.encode(s, forKey: Key("summary")); try c.encode(st, forKey: Key("steps"))
            try c.encode(ok, forKey: Key("ok"))
        case .error(let m): try c.encode(m, forKey: Key("message"))
        case .state(let st): try c.encode(st, forKey: Key("state"))
        case .unknown: break
        }
    }
}

// MARK: - NDJSON helpers

public enum NDJSON {
    public static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }

    /// One JSON line (with trailing `\n`).
    public static func line<T: Encodable>(_ value: T) throws -> Data {
        var d = try encoder().encode(value)
        d.append(0x0A)
        return d
    }

    public static func decode<T: Decodable>(_ type: T.Type, from line: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(line.utf8))
    }
}
