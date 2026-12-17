// The "활동 로그" window: the session log the old developer window showed (the log file at
// ~/Library/Logs/OpenSkydive.log keeps the same lines, with typed text redacted).
#if os(macOS)
import SwiftUI

struct ActivityLogView: View {
    static let windowId = "log"

    @ObservedObject var model: HUDModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(model.log.enumerated()), id: \.offset) { i, line in
                        Text(line)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(model.logDropped + i)
                    }
                }
                .padding(10)
            }
            // Keyed on the newest line's id, which grows with every line even once the log is
            // capped at 500 (its count stops changing then).
            .onChange(of: lastLineId) { id in
                if let id { proxy.scrollTo(id, anchor: .bottom) }
            }
            .onAppear {
                // SwiftUI may open this window by itself at launch (first window scene, or
                // restored): only a window the user asked for from the menu stays.
                guard model.logWindowWanted else { dismiss(); return }
                if let id = lastLineId { proxy.scrollTo(id, anchor: .bottom) }
            }
        }
        .frame(minWidth: 520, minHeight: 300)
    }

    private var lastLineId: Int? {
        model.log.isEmpty ? nil : model.logDropped + model.log.count - 1
    }
}
#endif
