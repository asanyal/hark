import Foundation

/// One thing you said and sent to an assistant.
struct Dictation: Codable, Identifiable, Equatable {
    var id = UUID()
    /// Your words as transcribed, without the screen-context lines Hark adds.
    var text: String
    var date: Date
    /// Who it went to: one assistant, or several in multiplayer.
    var assistantNames: [String]
    /// A screenshot went along ("Look at this"). The image itself isn't kept.
    var withScreen: Bool
    /// What each assistant replied, in the order they replied.
    var responses: [DictationResponse] = []

    init(text: String, date: Date, assistantNames: [String], withScreen: Bool) {
        self.text = text
        self.date = date
        self.assistantNames = assistantNames
        self.withScreen = withScreen
    }

    private enum CodingKeys: String, CodingKey {
        case id, text, date, assistantNames, withScreen, responses
        case assistantName // before multiplayer, a single name
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        text = try c.decode(String.self, forKey: .text)
        date = try c.decode(Date.self, forKey: .date)
        withScreen = try c.decode(Bool.self, forKey: .withScreen)
        assistantNames = try c.decodeIfPresent([String].self, forKey: .assistantNames)
            ?? [try c.decode(String.self, forKey: .assistantName)]
        responses = try c.decodeIfPresent([DictationResponse].self, forKey: .responses) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(text, forKey: .text)
        try c.encode(date, forKey: .date)
        try c.encode(assistantNames, forKey: .assistantNames)
        try c.encode(withScreen, forKey: .withScreen)
        try c.encode(responses, forKey: .responses)
    }

    func response(from name: String) -> DictationResponse? {
        responses.first { $0.assistantName == name }
    }
}

/// An assistant's reply to a dictation.
struct DictationResponse: Codable, Equatable {
    var assistantName: String
    var text: String
    /// When the first part arrived (for "replied in 12s").
    var date: Date
    /// When the latest part arrived.
    var lastDate: Date

    init(assistantName: String, text: String, date: Date) {
        self.assistantName = assistantName
        self.text = text
        self.date = date
        lastDate = date
    }
}

/// The Dictation page's list: what you've said, newest first, with each
/// assistant's reply. Text only (no screenshots), capped at the latest 500
/// requests, so it can't pile up. Saved to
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

    /// Adds a request; returns its id, to save the replies under.
    @discardableResult
    func add(_ text: String, assistantNames: [String], withScreen: Bool) -> UUID {
        let entry = Dictation(text: text, date: Date(), assistantNames: assistantNames, withScreen: withScreen)
        entries.insert(entry, at: 0)
        if entries.count > Self.limit { entries.removeLast(entries.count - Self.limit) }
        save()
        return entry.id
    }

    /// Saves a reply under its request. Several messages from the same
    /// assistant (iMessage bubbles) join into one reply.
    func addResponse(_ text: String, from name: String, to entryID: UUID) {
        guard let i = entries.firstIndex(where: { $0.id == entryID }) else { return }
        if let j = entries[i].responses.firstIndex(where: { $0.assistantName == name }) {
            entries[i].responses[j].text += "\n\n" + text
            entries[i].responses[j].lastDate = Date()
        } else {
            entries[i].responses.append(DictationResponse(assistantName: name, text: text, date: Date()))
        }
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
