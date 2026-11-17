import AppKit
import SwiftUI

/// A large window with one request's replies side by side, each taking the
/// full height and scrolling on its own. Opened from Expand on the Dictation
/// page; Esc closes it. Replies that arrive while it's open appear in it.
@MainActor
final class CompareWindowController: NSObject, NSWindowDelegate {
    private let history: DictationHistory
    private let store: AssistantStore
    private var window: NSWindow?

    init(history: DictationHistory, store: AssistantStore) {
        self.history = history
        self.store = store
    }

    func show(_ entryID: UUID) {
        window?.close()
        let view = CompareView(history: history, store: store, entryID: entryID) { [weak self] in
            self?.window?.close()
        }
        let hosting = NSHostingController(rootView: view)
        hosting.sizingOptions = []
        let window = NSWindow(contentViewController: hosting)
        window.styleMask = [.titled, .closable, .resizable, .fullSizeContentView]
        window.title = "Compare Replies"
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.delegate = self
        // Most of the screen, so long replies have room.
        let screen = (NSApp.keyWindow?.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1400, height: 900)
        window.setFrame(screen.insetBy(dx: screen.width * 0.05, dy: screen.height * 0.05), display: false)
        window.contentMinSize = NSSize(width: 640, height: 420)
        self.window = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
    }
}

private struct CompareView: View {
    @ObservedObject var history: DictationHistory
    @ObservedObject var store: AssistantStore
    let entryID: UUID
    let close: () -> Void
    @ObservedObject private var rows = RowState.shared

    private var entry: Dictation? { history.entries.first { $0.id == entryID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let entry {
                header(entry)
                HStack(alignment: .top, spacing: 14) {
                    ForEach(entry.assistantNames, id: \.self) { name in
                        ResponseCard(name: name, response: entry.response(from: name), requestDate: entry.date,
                                     colorIndex: store.colorIndex(forName: name), rows: rows,
                                     copyKey: "\(entry.id.uuidString)/\(name)/large",
                                     fillsHeight: true, textFont: .body)
                    }
                }
                .frame(maxHeight: .infinity)
            } else {
                Text("This request was deleted.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 34)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func header(_ entry: Dictation) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(entry.text)
                    .font(.title3.weight(.semibold))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    Text(entry.date.formatted(date: .abbreviated, time: .shortened))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    ForEach(entry.assistantNames, id: \.self) { name in
                        AssistantTag(name: name, withScreen: false, colorIndex: store.colorIndex(forName: name))
                    }
                }
            }
            Spacer()
            Button("Close", action: close)
                .keyboardShortcut(.cancelAction) // Esc
                .help("Close (Esc)")
        }
    }
}
