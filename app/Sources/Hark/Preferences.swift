import AppKit
import AVFoundation

/// The settings you can change from the menu bar or the Hark window. One
/// copy, shared by both: the window shows these values, and changes go
/// through `PreferencesActions` (AppController), which applies them and
/// updates this. So the menu's checkmarks and the window never disagree.
@MainActor
final class PreferencesModel: ObservableObject {
    @Published var spokenResponses: SpokenResponses = .off
    /// The chosen voice (`Speaker.Choice.storage`; nil = Automatic).
    @Published var voice: String?
    @Published var showCaptions = true
    @Published var soundHaptics = true
}

/// What the Preferences page can ask for. AppController does the work.
@MainActor
protocol PreferencesActions: AnyObject {
    func setSpokenResponses(_ mode: SpokenResponses)
    func setVoice(_ storage: String?)
    func previewVoice()
    func setShowCaptions(_ on: Bool)
    func setSoundHaptics(_ on: Bool)
}

/// Every voice you can pick, grouped the same way in the menu and the window.
@MainActor
enum VoiceCatalog {
    struct Option: Identifiable, Hashable {
        let title: String
        /// `Speaker.Choice.storage`; nil = Automatic.
        let storage: String?
        var id: String { storage ?? "automatic" }
    }

    struct Group: Identifiable {
        let title: String?
        let options: [Option]
        var id: String { title ?? "" }
    }

    static func groups() -> [Group] {
        var groups = [Group(title: nil, options: [
            Option(title: KokoroEngine.isInstalled ? "Automatic (Kokoro · Heart)" : "Automatic (best installed)", storage: nil),
        ])]
        if KokoroEngine.isInstalled {
            groups.append(Group(title: "Kokoro (local, natural)", options: KokoroVoices.english.map {
                Option(title: $0.displayName, storage: Speaker.Choice.kokoro($0.id).storage)
            }))
        }
        groups.append(Group(title: "Apple", options: AppleSpeech.availableVoices().map { voice in
            // Only call out the better tiers; plain voices just show name and language.
            let quality = voice.quality == .default ? "" : " — \(AppleSpeech.qualityLabel(voice))"
            return Option(title: "\(voice.name)\(quality) · \(voice.language)", storage: voice.identifier)
        }))
        return groups
    }

    /// Opens System Settings where better Apple voices are downloaded.
    static func openDownloadSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.universalaccess?SpokenContent") {
            NSWorkspace.shared.open(url)
        }
    }
}
