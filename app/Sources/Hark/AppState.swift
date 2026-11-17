import Foundation

@MainActor
final class AppState: ObservableObject {
    enum Phase: Equatable {
        case idle
        case listening
        case sending
        case sent
        /// Sent, Voice Mode is on, and no reply has arrived yet.
        case waiting
        /// Speaking the assistant's reply (caption in `caption`).
        case speaking
        /// Tap to Play: replies are waiting behind a play button (`readyCount`).
        case ready
        case error(String)
    }

    @Published var phase: Phase = .idle {
        didSet {
            guard phase != oldValue else { return }
            Log.app.info("Phase: \(String(describing: oldValue), privacy: .public) → \(String(describing: self.phase), privacy: .public)")
        }
    }
    @Published var transcript = ""
    /// The sentence being spoken right now.
    @Published var caption = ""
    /// Mic input level, 0...1, for the meter.
    @Published var level: Float = 0

    /// The current assistant's name, for the pill ("Waiting on <name>…").
    @Published var assistantName = ""
    /// Its badge color (AssistantColors), for the pill's name badge.
    @Published var assistantColorIndex: Int?

    /// Who the request or reply in the pill is with: the micro badges. Empty
    /// means just the current assistant (`assistantName`).
    @Published var badges: [PillBadge] = []

    // Multiplayer: choose who a request goes to, from the pill.
    /// Every assistant, for the picker.
    @Published var roster: [PillBadge] = []
    /// Who the request will go to (starts as just the default).
    @Published var selectedIDs: Set<UUID> = []
    /// The picker's row of badges is showing.
    @Published var pickerOpen = false
    /// The pill's multiplayer button and badges call these (AppController).
    var onTogglePicker: () -> Void = {}
    var onToggleRecipient: (UUID) -> Void = { _ in }

    // Waiting on the assistant (Voice Mode)
    /// When the waiting stages started; the pill's timer counts from here.
    @Published var waitingSince: Date?
    /// Picks which wording each stage uses this time, so it doesn't repeat.
    @Published var waitingVariant = 0
    /// The assistant's reaction emoji, shown briefly as "<name> acknowledged".
    @Published var acknowledgement: String?

    /// The last message went with a screenshot ("Look at this").
    @Published var sentWithScreen = false

    /// Tap to Play: how many replies are waiting in all.
    @Published var readyCount = 0
    /// The rows of the reply stack: one per assistant with unplayed replies.
    @Published var readyItems: [ReadyItem] = []
}

/// What happens when the assistant replies (menu bar → Spoken Responses).
enum SpokenResponses: String, CaseIterable {
    /// Nothing is spoken and Messages isn't watched; you read replies yourself.
    case off
    /// Each reply is read out as soon as it arrives.
    case automatic
    /// Replies wait behind a play button. Replies within 2 minutes of each
    /// other are batched, and play reads them all in order.
    case tapToPlay

    var title: String {
        switch self {
        case .off: "Off"
        case .automatic: "Automatic"
        case .tapToPlay: "Tap to Play"
        }
    }

    private static let defaultsKey = "spokenResponses"

    static var saved: SpokenResponses {
        get {
            let defaults = UserDefaults.standard
            if let raw = defaults.string(forKey: defaultsKey), let mode = SpokenResponses(rawValue: raw) { return mode }
            // Before modes existed this was an on/off switch (Listener Mode).
            return defaults.bool(forKey: "listenerMode") ? .automatic : .off
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey) }
    }
}

/// The text-only progress shown while waiting on the assistant. The widget
/// narrates and always refers to the assistant by name (never "I").
enum WaitingStage: Equatable {
    case opener   // 0–4 s
    case waiting  // 4–20 s
    case still    // 20–60 s

    static func closingLine(name: String, tapToPlay: Bool) -> String {
        tapToPlay ? "You'll get a play button when \(name) replies." : "You'll hear back when \(name) replies."
    }
    /// When the closing line is said and the pill closes.
    static let closeAfter: TimeInterval = 60

    init(elapsed: TimeInterval) {
        switch elapsed {
        case ..<4: self = .opener
        case ..<20: self = .waiting
        default: self = .still
        }
    }

    func text(variant: Int, name: String) -> String {
        let options: [String]
        switch self {
        case .opener: options = ["Passing it to \(name)…", "Handing this to \(name)…", "Sending it \(name)'s way…"]
        case .waiting: options = ["Waiting on \(name)…"]
        case .still: options = ["\(name) is still working on it…", "Still working on it…"]
        }
        return options[variant % options.count]
    }

    /// The opener is short-lived, so it doesn't show a timer.
    var showsTimer: Bool { self != .opener }
}

/// An assistant as a micro badge: its name in its color.
struct PillBadge: Identifiable, Equatable {
    let id: UUID
    let name: String
    let colorIndex: Int?

    init(id: UUID, name: String, colorIndex: Int?) {
        self.id = id
        self.name = name
        self.colorIndex = colorIndex
    }

    init(_ assistant: Assistant) {
        id = assistant.id
        name = assistant.name
        colorIndex = assistant.colorIndex
    }
}

/// A row in the pill's reply stack: an assistant's unplayed replies.
struct ReadyItem: Identifiable, Equatable {
    let id: UUID
    let badge: PillBadge
    let count: Int
}
