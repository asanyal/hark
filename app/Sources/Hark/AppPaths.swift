import Foundation

/// Where Hark keeps its files: ~/Library/Application Support/Hark
/// (the Kokoro voice model and your pronunciations.json).
enum AppPaths {
    static let support = URL(fileURLWithPath: NSHomeDirectory())
        .appending(path: "Library/Application Support/Hark")

    /// Before the rename this folder was "VoiceInstinct". Move it once, at
    /// launch, so the voice model (~380 MB) isn't downloaded again.
    static func migrateOldFolder() {
        let old = URL(fileURLWithPath: NSHomeDirectory())
            .appending(path: "Library/Application Support/VoiceInstinct")
        let files = FileManager.default
        guard files.fileExists(atPath: old.path), !files.fileExists(atPath: support.path) else { return }
        do {
            try files.moveItem(at: old, to: support)
            Log.app.info("Moved Application Support/VoiceInstinct to Application Support/Hark")
        } catch {
            Log.app.error("Couldn't move Application Support/VoiceInstinct: \(error.localizedDescription, privacy: .public)")
        }
    }
}
