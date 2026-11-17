import AppKit

/// Short, quiet system sounds so the flow works without looking at the screen.
/// Toggle with "Sound Effects" in the menu bar menu (on by default).
@MainActor
enum SoundCues {
    enum Cue {
        case listening // mic opened
        case sent      // message handed to Messages
        case reply     // the assistant's reply arrived

        var soundName: NSSound.Name {
            switch self {
            case .listening: "Tink"
            case .sent: "Pop"
            case .reply: "Purr"
            }
        }
    }

    private static let defaultsKey = "soundEffects"
    private static var cache: [NSSound.Name: NSSound] = [:]

    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: defaultsKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: defaultsKey) }
    }

    static func play(_ cue: Cue) {
        guard enabled else { return }
        let name = cue.soundName
        let sound = cache[name] ?? NSSound(named: name)
        guard let sound else { return }
        cache[name] = sound
        sound.stop() // restart if it's still playing from last time
        sound.volume = 0.35
        sound.play()
    }
}
