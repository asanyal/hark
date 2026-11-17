import AppKit
import SwiftUI

/// What you've said to your assistants, newest first, grouped under Today,
/// Yesterday and Older. Each row: when on the left, your words, and a copy
/// button on the right.
struct DictationPage: View {
    @ObservedObject var history: DictationHistory
    @ObservedObject var store: AssistantStore
    @ObservedObject private var rows = RowState.shared

    var body: some View {
        if history.entries.isEmpty {
            emptyState
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(groups, id: \.day) { group in
                        DayDivider(title: group.day.title)
                        ForEach(group.entries) { entry in
                            DictationRow(entry: entry,
                                         timeText: group.day.timeText(entry.date),
                                         colorIndex: store.colorIndex(forName: entry.assistantName),
                                         isCopied: rows.copiedID == entry.id,
                                         isHovered: rows.hoveredID == entry.id,
                                         hover: { rows.hover(entry.id, $0) },
                                         copy: { rows.copy(entry) },
                                         delete: { history.remove(entry.id) })
                            if entry.id != group.entries.last?.id {
                                Divider().opacity(0.5).padding(.leading, DictationRow.textInset)
                            }
                        }
                    }
                }
                .frame(maxWidth: 820)
                .padding(.horizontal, 28)
                .padding(.bottom, 28)
                .frame(maxWidth: .infinity)
            }
        }
    }

    // MARK: Grouping

    private enum Day: Hashable {
        case today, yesterday, older

        var title: String {
            switch self {
            case .today: "Today"
            case .yesterday: "Yesterday"
            case .older: "Older"
            }
        }

        /// "2:41 PM" for today and yesterday; "Nov 11, 5:40 PM" for older.
        func timeText(_ date: Date) -> String {
            switch self {
            case .today, .yesterday: date.formatted(date: .omitted, time: .shortened)
            case .older:
                date.formatted(.dateTime.month(.abbreviated).day()) + ", " + date.formatted(date: .omitted, time: .shortened)
            }
        }
    }

    private var groups: [(day: Day, entries: [Dictation])] {
        let calendar = Calendar.current
        let byDay = Dictionary(grouping: history.entries) { entry -> Day in
            if calendar.isDateInToday(entry.date) { return .today }
            if calendar.isDateInYesterday(entry.date) { return .yesterday }
            return .older
        }
        return [Day.today, .yesterday, .older].compactMap { day in
            byDay[day].map { (day, $0) }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "waveform")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(.secondary)
            Text("No dictations yet")
                .font(.title2.weight(.semibold))
            Text("What you say to your assistants will show up here, newest first, with a button to copy each one.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 340)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// "TODAY ────────────"
private struct DayDivider: View {
    let title: String

    var body: some View {
        HStack(spacing: 10) {
            Text(title.uppercased())
                .font(.caption.weight(.semibold))
                .tracking(0.8)
                .foregroundStyle(.secondary)
            Rectangle()
                .fill(.separator)
                .frame(height: 1)
        }
        .padding(.top, 26)
        .padding(.bottom, 6)
    }
}

private struct DictationRow: View {
    static let timeWidth: CGFloat = 128
    /// Where the words start, so dividers line up under them.
    static let textInset: CGFloat = 10 + timeWidth + 16

    let entry: Dictation
    let timeText: String
    let colorIndex: Int?
    let isCopied: Bool
    let isHovered: Bool
    let hover: (Bool) -> Void
    let copy: () -> Void
    let delete: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(timeText)
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                AssistantTag(name: entry.assistantName, withScreen: entry.withScreen, colorIndex: colorIndex)
            }
            .frame(width: Self.timeWidth, alignment: .leading)
            Text(entry.text)
                .font(.body)
                .lineSpacing(3)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: copy) {
                Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                    .frame(width: 18, height: 18)
                    .foregroundStyle(isCopied ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            }
            .buttonStyle(.plain)
            .contentShape(Rectangle())
            .help(isCopied ? "Copied" : "Copy")
            .opacity(isHovered || isCopied ? 1 : 0.55)
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 10)
        .background(isHovered ? Color.primary.opacity(0.04) : .clear, in: RoundedRectangle(cornerRadius: 8))
        .onHover(perform: hover)
        .contextMenu {
            Button("Copy", action: copy)
            Divider()
            Button("Delete", role: .destructive, action: delete)
        }
    }
}

/// Who it went to, as a small tag: "Instinct", with an eye if a screenshot
/// went along.
private struct AssistantTag: View {
    let name: String
    let withScreen: Bool
    /// The assistant's own color, if it still exists; otherwise one is
    /// picked from the name, so a removed assistant's rows still look consistent.
    let colorIndex: Int?

    private var color: Color {
        AssistantColors.color(colorIndex ?? AssistantColors.fallbackIndex(for: name))
    }

    var body: some View {
        HStack(spacing: 4) {
            if withScreen {
                Image(systemName: "eye.fill").imageScale(.small)
            }
            Text(name.isEmpty ? "Assistant" : name).lineLimit(1)
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(color)
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(color.opacity(0.16), in: Capsule())
        .help(withScreen ? "Sent to \(name) with a screenshot" : "Sent to \(name)")
    }
}

/// Which row the pointer is over, and which was just copied (its button
/// shows a checkmark briefly). Held here rather than in @State, which needs
/// Xcode's SwiftUI macros.
@MainActor
final class RowState: ObservableObject {
    static let shared = RowState()
    @Published private(set) var copiedID: UUID?
    @Published private(set) var hoveredID: UUID?
    private var resetTask: Task<Void, Never>?

    func hover(_ id: UUID, _ inside: Bool) {
        if inside {
            hoveredID = id
        } else if hoveredID == id {
            hoveredID = nil
        }
    }

    func copy(_ entry: Dictation) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(entry.text, forType: .string)
        copiedID = entry.id
        resetTask?.cancel()
        resetTask = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            copiedID = nil
        }
    }
}
