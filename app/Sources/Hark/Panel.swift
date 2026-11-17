import AppKit
import Combine
import SwiftUI

/// A small glass pill near the bottom of the screen. It never takes focus,
/// and clicks pass straight through it, except while it shows Tap to Play's
/// ▶︎ button. Everything else is driven from the keyboard (Right ⌥, Esc).
@MainActor
final class PanelController {
    /// The window is a fixed transparent canvas; the pill inside grows and shrinks.
    /// Tall enough for a stack of reply rows (one per assistant).
    static let canvasSize = NSSize(width: 520, height: 240)

    private let panel: NSPanel
    private var phaseObserver: AnyCancellable?

    /// `onPlay` gets the assistant whose ▶︎ was clicked.
    init(state: AppState, onPlay: @escaping @MainActor (UUID?) -> Void) {
        let hosting = FirstClickHostingView(rootView: PillView(state: state, onPlay: onPlay))
        hosting.frame = NSRect(origin: .zero, size: Self.canvasSize)

        panel = NSPanel(contentRect: hosting.frame,
                        styleMask: [.nonactivatingPanel, .borderless],
                        backing: .buffered, defer: true)
        panel.contentView = hosting
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false // the glass effect draws its own
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true

        // Clickable only while there's something to click: the multiplayer
        // picker while you talk, the play button after. (The pill's transparent
        // surroundings still let clicks through to what's below.)
        phaseObserver = state.$phase.sink { [weak panel] phase in
            panel?.ignoresMouseEvents = !(phase == .ready || phase == .listening)
        }
    }

    func show() {
        if !panel.isVisible, let screen = NSScreen.main {
            let frame = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: frame.midX - Self.canvasSize.width / 2, y: frame.minY + 16))
        }
        panel.orderFrontRegardless()
    }

    func hide() {
        panel.orderOut(nil)
    }
}

/// The panel never becomes key, so the play button must respond to the very
/// first click rather than treating it as "focus this window".
private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct PillView: View {
    @ObservedObject var state: AppState
    let onPlay: @MainActor (UUID?) -> Void

    var body: some View {
        Group {
            if state.phase == .ready {
                ReplyStackView(items: state.readyItems, onPlay: onPlay)
                    .transition(.opacity)
            } else {
                pill
            }
        }
        .animation(.spring(duration: 0.3), value: state.readyItems)
        .frame(width: PanelController.canvasSize.width, height: PanelController.canvasSize.height, alignment: .bottom)
    }

    private var pill: some View {
        VStack(alignment: .leading, spacing: 8) {
            mainRow
            if state.phase == .listening && state.pickerOpen && state.roster.count > 1 {
                RecipientPicker(roster: state.roster, selected: state.selectedIDs, toggle: state.onToggleRecipient)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(minHeight: 36)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .animation(.spring(duration: 0.3), value: state.phase)
        .animation(.spring(duration: 0.3), value: message == nil)
        .animation(.spring(duration: 0.25), value: pickerShowing)
        .animation(.easeInOut(duration: 0.2), value: state.caption)
    }

    private var pickerShowing: Bool {
        state.phase == .listening && state.pickerOpen && state.roster.count > 1
    }

    private var mainRow: some View {
        HStack(spacing: 10) {
            indicator
            if state.phase == .listening && state.roster.count > 1 {
                MultiplayerButton(isOpen: state.pickerOpen, selectedCount: state.selectedIDs.count,
                                  action: state.onTogglePicker)
            }
            if state.phase == .sent {
                StatusText(text: state.sentWithScreen ? "Sent with screen" : "Sent", shimmer: false)
                    .transition(.opacity)
            } else if state.phase == .waiting, let since = state.waitingSince {
                WaitingStatus(since: since, variant: state.waitingVariant, name: state.assistantName,
                              acknowledgement: state.acknowledgement)
                    .transition(.opacity)
            } else if let text = message {
                Text(text)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isError ? .primary : .secondary)
                    .lineLimit(isError ? 2 : 1)
                    .truncationMode(isError ? .tail : .head) // while you talk, keep the latest words visible
                    .contentTransition(.opacity)
                    .frame(maxWidth: 380, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            }
            if showsBadge {
                HStack(spacing: 4) {
                    ForEach(badges) { AssistantBadge(name: $0.name, colorIndex: $0.colorIndex) }
                }
                .transition(.opacity)
            }
        }
    }

    /// The request's recipients, or the reply's sender; else the current assistant.
    private var badges: [PillBadge] {
        if !state.badges.isEmpty { return state.badges }
        guard let id = state.selectedIDs.first ?? state.roster.first?.id else { return [] }
        return [PillBadge(id: id, name: state.assistantName, colorIndex: state.assistantColorIndex)]
    }

    @ViewBuilder private var indicator: some View {
        switch state.phase {
        case .listening:
            LevelMeter(level: state.level)
        case .sending:
            ProgressView().controlSize(.mini)
        case .sent:
            Image(systemName: state.sentWithScreen ? "eye" : "checkmark")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.green)
        case .waiting:
            // The assistant is thinking.
            Image(systemName: "ellipsis")
                .foregroundStyle(.green.opacity(0.85))
                .font(.system(size: 15, weight: .bold))
                .symbolEffect(.variableColor.iterative.reversing, options: .repeating)
                .frame(height: 18)
        case .speaking:
            Image(systemName: "speaker.wave.2.fill")
                .font(.system(size: 13))
                .foregroundStyle(.tint)
                .symbolEffect(.variableColor.iterative, options: .repeating)
        case .ready:
            EmptyView() // the reply stack takes over (ReplyStackView)
        case .error:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 13))
                .foregroundStyle(.orange)
        case .idle:
            LevelMeter(level: 0)
        }
    }

    /// The live transcript while you talk, the assistant's current sentence while it
    /// speaks, and errors. Nothing else.
    private var message: String? {
        switch state.phase {
        case .listening:
            state.transcript.isEmpty ? nil : state.transcript
        case .speaking:
            state.caption.isEmpty ? nil : state.caption
        case .error(let text):
            text
        default:
            nil
        }
    }

    /// Who this request or reply is with. Not while you're still talking:
    /// you might name a different assistant than the default ("Noah, …"), so
    /// the badge appears once it's known who the message is going to.
    private var showsBadge: Bool {
        guard !badges.isEmpty, !(state.badges.isEmpty && state.assistantName.isEmpty) else { return false }
        switch state.phase {
        case .sending, .sent, .waiting, .speaking, .ready: return true
        case .idle, .listening, .error: return false
        }
    }

    /// Errors and captions get two lines and read from the start.
    private var isError: Bool {
        switch state.phase {
        case .error, .speaking: true
        default: false
        }
    }
}

// MARK: - Assistant badge

/// A micro tag with the assistant's name in its color, like the Dictation
/// page's badges but smaller.
private struct AssistantBadge: View {
    let name: String
    let colorIndex: Int?

    var body: some View {
        let color = AssistantColors.color(colorIndex ?? AssistantColors.fallbackIndex(for: name))
        Text(name)
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(color)
            .lineLimit(1)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(color.opacity(0.24), in: Capsule())
            .fixedSize()
    }
}

// MARK: - Multiplayer

/// Next to the mic meter while you talk: opens the row of assistants to send
/// to. Shows how many are picked when it's more than one.
private struct MultiplayerButton: View {
    let isOpen: Bool
    let selectedCount: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: isOpen || selectedCount > 1 ? "person.2.fill" : "person.2")
                    .font(.system(size: 11, weight: .semibold))
                if selectedCount > 1 {
                    Text("\(selectedCount)")
                        .font(.system(size: 10, weight: .bold).monospacedDigit())
                }
            }
            .foregroundStyle(isOpen || selectedCount > 1 ? AnyShapeStyle(harkOrange) : AnyShapeStyle(.secondary))
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(isOpen ? AnyShapeStyle(harkOrange.opacity(0.16)) : AnyShapeStyle(.quaternary.opacity(0.6)),
                        in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("Send to more than one assistant")
    }
}

/// Every assistant as a micro badge; tap to add or remove it. Picked ones are
/// in their color, the rest are grey.
private struct RecipientPicker: View {
    let roster: [PillBadge]
    let selected: Set<UUID>
    let toggle: (UUID) -> Void

    var body: some View {
        HStack(spacing: 5) {
            ForEach(roster) { badge in
                let isOn = selected.contains(badge.id)
                let color = AssistantColors.color(badge.colorIndex ?? AssistantColors.fallbackIndex(for: badge.name))
                Button {
                    toggle(badge.id)
                } label: {
                    HStack(spacing: 3) {
                        if isOn {
                            Image(systemName: "checkmark").font(.system(size: 7.5, weight: .heavy))
                        }
                        Text(badge.name).lineLimit(1)
                    }
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(isOn ? AnyShapeStyle(color) : AnyShapeStyle(.secondary))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2.5)
                    .background(isOn ? AnyShapeStyle(color.opacity(0.24)) : AnyShapeStyle(.quaternary.opacity(0.5)),
                                in: Capsule())
                    .overlay(Capsule().strokeBorder(isOn ? color.opacity(0.5) : .clear, lineWidth: 0.5))
                    .contentShape(Capsule())
                    .fixedSize()
                }
                .buttonStyle(.plain)
            }
        }
    }
}

// MARK: - Tap to Play

/// Hark's orange (the dot in the logo).
private let harkOrange = Color(red: 1, green: 0.318, blue: 0.129)

private struct PlayButton: View {
    let action: @MainActor () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "play.fill")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white)
                .offset(x: 1) // optically centre the triangle
                .frame(width: 26, height: 26)
                .background(harkOrange, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Play")
    }
}

/// Replies waiting to be played: one small glass row per assistant, newest
/// at the bottom, each with its own ▶︎. Playing one leaves the others.
private struct ReplyStackView: View {
    let items: [ReadyItem]
    let onPlay: @MainActor (UUID?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(items) { item in
                HStack(spacing: 9) {
                    PlayButton { onPlay(item.id) }
                    Text(item.count == 1 ? "replied" : "\(item.count) replies")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.primary)
                        .contentTransition(.numericText())
                        .lineLimit(1)
                    AssistantBadge(name: item.badge.name, colorIndex: item.badge.colorIndex)
                    if item.id == items.first?.id {
                        Text("Right ⌥ plays")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.quaternary, in: Capsule())
                            .lineLimit(1)
                    }
                }
                .padding(.leading, 6)
                .padding(.trailing, 12)
                .padding(.vertical, 5)
                .glassEffect(.regular, in: .capsule)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
    }
}

// MARK: - Waiting on the assistant

/// "Passing it to <name>…" → "Waiting on <name>… 12s" → "Still working
/// on it… 34s", or "<name> acknowledged 👍" for a moment when it reacts.
private struct WaitingStatus: View {
    let since: Date
    let variant: Int
    let name: String
    let acknowledgement: String?

    var body: some View {
        TimelineView(.periodic(from: since, by: 1)) { context in
            let elapsed = max(0, context.date.timeIntervalSince(since))
            let stage = WaitingStage(elapsed: elapsed)
            HStack(spacing: 6) {
                if let emoji = acknowledgement {
                    StatusText(text: "\(name) acknowledged \(emoji)", shimmer: false)
                        .id("ack")
                        .transition(.opacity)
                } else {
                    StatusText(text: stage.text(variant: variant, name: name), shimmer: true)
                        .id(stage) // a new stage fades in rather than swapping letters
                        .transition(.opacity)
                    if stage.showsTimer {
                        Text("\(Int(elapsed))s")
                            .font(.system(size: 12, weight: .medium).monospacedDigit())
                            .foregroundStyle(.green.opacity(0.55))
                            .contentTransition(.numericText(countsDown: false))
                            .transition(.opacity)
                    }
                }
            }
            .animation(.easeInOut(duration: 0.35), value: stage)
            .animation(.easeInOut(duration: 0.35), value: acknowledgement)
            .animation(.easeOut(duration: 0.2), value: Int(elapsed))
        }
    }
}

/// Small green status line, optionally with a light sweeping across it.
private struct StatusText: View {
    let text: String
    let shimmer: Bool

    var body: some View {
        let label = Text(text)
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(.green.opacity(0.9))
            .lineLimit(1)
        if shimmer {
            label.modifier(Shimmer())
        } else {
            label
        }
    }
}

/// A soft highlight that sweeps left to right over the content, on repeat.
/// Driven by the clock (no @State, which needs Xcode's SwiftUI macros).
private struct Shimmer: ViewModifier {
    private static let period: TimeInterval = 2.2 // 1.8 s sweep + a short rest
    private static let sweep: TimeInterval = 1.8

    func body(content: Content) -> some View {
        content
            .overlay {
                TimelineView(.animation) { context in
                    let t = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: Self.period)
                    let progress = min(1, t / Self.sweep)
                    GeometryReader { geo in
                        let band = max(30, geo.size.width * 0.35)
                        LinearGradient(colors: [.clear, .white.opacity(0.75), .clear],
                                       startPoint: .leading, endPoint: .trailing)
                            .frame(width: band)
                            .offset(x: -band + progress * (geo.size.width + band))
                    }
                }
                .mask(content)
                .allowsHitTesting(false)
            }
    }
}

private struct LevelMeter: View {
    let level: Float
    private let weights: [CGFloat] = [0.45, 0.75, 1.0, 0.75, 0.45]

    var body: some View {
        HStack(spacing: 2.5) {
            ForEach(weights.indices, id: \.self) { i in
                Capsule()
                    .fill(.primary.opacity(0.85))
                    .frame(width: 3, height: 4 + 14 * CGFloat(level) * weights[i])
            }
        }
        .frame(height: 18)
        .animation(.easeOut(duration: 0.08), value: level)
    }
}
