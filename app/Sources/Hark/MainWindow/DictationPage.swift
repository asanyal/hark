import AppKit
import SwiftUI

/// What you've said to your assistants, newest first, grouped under Today,
/// Yesterday and Older. Each row: when and to whom on the left, your words,
/// and copy / expand buttons on the right. Expanding shows the replies: one
/// assistant's underneath, or several side by side to compare.
struct DictationPage: View {
    @ObservedObject var history: DictationHistory
    @ObservedObject var store: AssistantStore
    /// Opens a request's replies in the larger compare window.
    let openCompare: (UUID) -> Void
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
                                         colorIndex: { store.colorIndex(forName: $0) },
                                         rows: rows,
                                         isHovered: rows.hoveredID == entry.id,
                                         isExpanded: rows.expandedIDs.contains(entry.id),
                                         hover: { rows.hover(entry.id, $0) },
                                         toggle: { rows.toggleExpanded(entry.id) },
                                         delete: { history.remove(entry.id) },
                                         expand: { openCompare(entry.id) })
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
    /// An assistant's badge color by name (nil if it's since been removed).
    let colorIndex: (String) -> Int?
    @ObservedObject var rows: RowState
    let isHovered: Bool
    let isExpanded: Bool
    let hover: (Bool) -> Void
    let toggle: () -> Void
    let delete: () -> Void
    let expand: () -> Void

    private var copyKey: String { entry.id.uuidString }
    private var isCopied: Bool { rows.copiedKey == copyKey }
    private func copy() { rows.copy(entry.text, key: copyKey) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            requestRow
            if isExpanded {
                ResponsesView(entry: entry, colorIndex: colorIndex, rows: rows, expand: expand)
                    .padding(.leading, Self.timeWidth + 16)
                    .transition(.opacity)
            }
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 10)
        .background(isHovered || isExpanded ? Color.primary.opacity(0.04) : .clear, in: RoundedRectangle(cornerRadius: 10))
        .onHover(perform: hover)
        .contextMenu {
            Button("Copy", action: copy)
            Button(isExpanded ? "Hide Replies" : "Show Replies", action: toggle)
            Button("Compare in Large Window", action: expand)
            Divider()
            Button("Delete", role: .destructive, action: delete)
        }
        .animation(.easeInOut(duration: 0.2), value: isExpanded)
    }

    private var requestRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(timeText)
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                // One tag per assistant it went to; the eye (screenshot) on the first.
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(entry.assistantNames.enumerated()), id: \.offset) { index, name in
                        AssistantTag(name: name, withScreen: entry.withScreen && index == 0, colorIndex: colorIndex(name))
                    }
                }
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
            // Deletes the request and its replies from the saved history.
            Button(action: delete) {
                Image(systemName: "trash")
                    .frame(width: 18, height: 18)
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Delete")
            .opacity(isHovered ? 1 : 0.55)
            Button(action: toggle) {
                HStack(spacing: 4) {
                    if !entry.responses.isEmpty {
                        Text(entry.responses.count == 1 ? "1 reply" : "\(entry.responses.count) replies")
                            .font(.caption)
                    }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .foregroundStyle(.secondary)
                // Fixed width, so copy and delete line up whether or not there are replies.
                .frame(width: 72, height: 18, alignment: .trailing)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isExpanded ? "Hide replies" : "Show replies")
            .opacity(isHovered || isExpanded || !entry.responses.isEmpty ? 1 : 0.55)
        }
    }
}

/// The replies under a request: one card, or a column per assistant side by
/// side (A / B / C) so they're easy to compare. More than three scroll sideways.
private struct ResponsesView: View {
    let entry: Dictation
    let colorIndex: (String) -> Int?
    @ObservedObject var rows: RowState
    let expand: () -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            Button(action: expand) {
                Label("Expand", systemImage: "arrow.up.left.and.arrow.down.right")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Open the replies side by side in a larger window")
            columns
        }
    }

    @ViewBuilder private var columns: some View {
        if entry.assistantNames.count > 3 {
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 10) {
                    cards.frame(width: 240)
                }
            }
        } else {
            HStack(alignment: .top, spacing: 10) {
                cards.frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
    }

    private var cards: some View {
        ForEach(entry.assistantNames, id: \.self) { name in
            ResponseCard(name: name, response: entry.response(from: name), requestDate: entry.date,
                         colorIndex: colorIndex(name), rows: rows, copyKey: "\(entry.id.uuidString)/\(name)")
        }
    }
}

/// One assistant's reply: its badge, how long it took, and the text. Long
/// replies scroll inside the card. In the compare window (`fillsHeight`) the
/// card takes the full height and always scrolls.
struct ResponseCard: View {
    let name: String
    let response: DictationResponse?
    let requestDate: Date
    let colorIndex: Int?
    @ObservedObject var rows: RowState
    let copyKey: String
    var fillsHeight = false
    var textFont: Font = .callout

    /// Taller replies scroll inside the card on the Dictation page.
    static let maxTextHeight: CGFloat = 260

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                AssistantTag(name: name, withScreen: false, colorIndex: colorIndex)
                if let response {
                    Text(Self.replyTime(response.date.timeIntervalSince(requestDate)))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .help("Time to reply")
                }
                Spacer(minLength: 0)
                if let response {
                    Button {
                        rows.copy(response.text, key: copyKey)
                    } label: {
                        Image(systemName: rows.copiedKey == copyKey ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 11))
                            .foregroundStyle(rows.copiedKey == copyKey ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                            .frame(width: 16, height: 16)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Copy reply")
                }
            }
            if let response {
                if fillsHeight {
                    ScrollView { replyText(response) }
                } else {
                    // Short replies sit as they are; long ones scroll in a fixed-height box.
                    ViewThatFits(in: .vertical) {
                        replyText(response)
                        ScrollView { replyText(response) }
                    }
                    .frame(maxHeight: Self.maxTextHeight, alignment: .top)
                }
            } else {
                Text(Date().timeIntervalSince(requestDate) < 15 * 60 ? "Waiting for a reply…" : "No reply saved")
                    .font(.callout)
                    .italic()
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: fillsHeight ? .infinity : nil, alignment: .topLeading)
        .background(.background.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator.opacity(0.6), lineWidth: 0.5))
    }

    private func replyText(_ response: DictationResponse) -> some View {
        Text(response.text)
            .font(textFont)
            .lineSpacing(3)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.trailing, 4) // room for the scroll bar
    }

    /// "8s", "2m 10s", "1h 5m".
    static func replyTime(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        if s < 60 { return "\(s)s" }
        if s < 3600 { return s % 60 == 0 ? "\(s / 60)m" : "\(s / 60)m \(s % 60)s" }
        return "\(s / 3600)h \(s % 3600 / 60)m"
    }
}

/// Who it went to, as a small tag: "Instinct", with an eye if a screenshot
/// went along.
struct AssistantTag: View {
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
    /// What was just copied: a request (its id) or a reply (id/assistant).
    @Published private(set) var copiedKey: String?
    @Published private(set) var hoveredID: UUID?
    /// Requests whose replies are showing.
    @Published private(set) var expandedIDs: Set<UUID> = []

    func toggleExpanded(_ id: UUID) {
        if expandedIDs.contains(id) { expandedIDs.remove(id) } else { expandedIDs.insert(id) }
    }
    private var resetTask: Task<Void, Never>?

    func hover(_ id: UUID, _ inside: Bool) {
        if inside {
            hoveredID = id
        } else if hoveredID == id {
            hoveredID = nil
        }
    }

    func copy(_ text: String, key: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copiedKey = key
        resetTask?.cancel()
        resetTask = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            copiedKey = nil
        }
    }
}
