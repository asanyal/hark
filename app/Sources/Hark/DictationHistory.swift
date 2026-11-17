import Foundation

/// One thing you said and sent to an assistant.
struct Dictation: Codable, Identifiable, Equatable {
    var id = UUID()
    /// Your words as transcribed, without the screen-context lines Hark adds.
    var text: String
    var date: Date
    var assistantName: String
    /// A screenshot went along ("Look at this"). The image itself isn't kept.
    var withScreen: Bool
}

/// The Dictation page's list: what you've said, newest first. Text only (no
/// screenshots), capped at the latest 500, so it can't pile up. Saved to
/// ~/Library/Application Support/Hark/dictations.json.
@MainActor
final class DictationHistory: ObservableObject {
    @Published private(set) var entries: [Dictation] = []

    private static let limit = 500
    private let file: URL

    init(file: URL = AppPaths.support.appending(path: "dictations.json")) {
        self.file = file
        if let data = try? Data(contentsOf: file),
           let saved = try? JSONDecoder.iso.decode([Dictation].self, from: data) {
            entries = saved
        }
    }

    func add(_ text: String, assistantName: String, withScreen: Bool) {
        entries.insert(Dictation(text: text, date: Date(), assistantName: assistantName, withScreen: withScreen), at: 0)
        if entries.count > Self.limit { entries.removeLast(entries.count - Self.limit) }
        save()
    }

    func remove(_ id: UUID) {
        entries.removeAll { $0.id == id }
        save()
    }

    func removeAll() {
        entries.removeAll()
        save()
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder.iso.encode(entries).write(to: file, options: .atomic)
        } catch {
            Log.app.error("Couldn't save dictation history: \(error.localizedDescription, privacy: .public)")
        }
    }
}

private extension JSONEncoder {
    static let iso: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()
}

private extension JSONDecoder {
    static let iso: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
