import Foundation

/// The assistants you've added and which one Right ⌥ talks to. Saved in
/// UserDefaults (keys "assistants" and "currentAssistantID"). Starts empty:
/// you add your own in Preferences.
@MainActor
final class AssistantStore: ObservableObject {
    enum AddError: LocalizedError {
        case missingName
        case invalidHandle
        case duplicate(String)
        case missingKey

        var errorDescription: String? {
            switch self {
            case .missingName: "Give the assistant a name."
            case .invalidHandle: "Enter a phone number (like +1 650 555 0123) or an email address used for iMessage."
            case .duplicate(let name): "\(name) already uses that handle."
            case .missingKey: "Paste the API key."
            }
        }
    }

    @Published private(set) var assistants: [Assistant]
    /// Nil only while there are no assistants.
    @Published private(set) var currentID: UUID?

    /// Called after the current assistant changes (not on launch). Nil when
    /// the last assistant was removed.
    var onCurrentChange: ((Assistant?) -> Void)?

    private static let listKey = "assistants"
    private static let currentKey = "currentAssistantID"

    init() {
        let defaults = UserDefaults.standard
        var list: [Assistant] = []
        if let data = defaults.data(forKey: Self.listKey),
           let saved = try? JSONDecoder().decode([Assistant].self, from: data) {
            list = saved
        }
        // Assistants saved before badge colors existed get one now, each different.
        let needsColor = list.contains { $0.colorIndex == nil }
        for i in list.indices where list[i].colorIndex == nil {
            list[i].colorIndex = Self.unusedColor(in: list)
        }
        assistants = list
        let savedID = defaults.string(forKey: Self.currentKey).flatMap(UUID.init(uuidString:))
        currentID = list.first { $0.id == savedID }?.id ?? list.first?.id
        if needsColor { save() }
    }

    /// The badge color for an assistant by name (Dictation rows store the
    /// name). Nil for a name no current assistant has.
    func colorIndex(forName name: String) -> Int? {
        assistants.first { $0.name == name }?.colorIndex
    }

    var current: Assistant? {
        assistants.first { $0.id == currentID }
    }

    /// Adds an assistant you text in Messages.
    @discardableResult
    func addIMessage(name rawName: String, handle rawHandle: String, colorIndex: Int? = nil) throws -> Assistant {
        let name = try Self.validName(rawName)
        guard let handle = Self.normalizedHandle(rawHandle) else { throw AddError.invalidHandle }
        if let existing = assistants.first(where: { $0.kind == .iMessage(handle: handle) }) { throw AddError.duplicate(existing.name) }
        return insert(Assistant(name: name, kind: .iMessage(handle: handle), colorIndex: colorIndex))
    }

    /// Adds an assistant reached through its API. The key goes to the Keychain.
    @discardableResult
    func addAPI(name rawName: String, provider: APIProvider, model rawModel: String, key rawKey: String,
                colorIndex: Int? = nil) throws -> Assistant {
        let name = try Self.validName(rawName)
        let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw AddError.missingKey }
        let model = rawModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let assistant = Assistant(name: name, kind: .api(config: APIConfig(provider: provider, model: model.isEmpty ? provider.defaultModel : model)),
                                  colorIndex: colorIndex)
        try APIKeychain.save(key, for: assistant.id)
        return insert(assistant)
    }

    private func insert(_ assistant: Assistant) -> Assistant {
        var assistant = assistant
        if assistant.colorIndex == nil { assistant.colorIndex = suggestedColor() } // you didn't pick one
        assistants.append(assistant)
        Log.app.info("Added assistant \(assistant.name, privacy: .public) (\(assistant.detail, privacy: .public))")
        if currentID == nil {
            setCurrent(assistant.id) // the first one you add is the one Right ⌥ talks to
        } else {
            save()
        }
        return assistant
    }

    private static func validName(_ raw: String) throws -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw AddError.missingName }
        return name
    }

    /// Removing the current assistant moves Right ⌥ to the first one left
    /// (or to none, if that was the last).
    func remove(_ id: UUID) {
        guard let index = assistants.firstIndex(where: { $0.id == id }) else { return }
        let removed = assistants.remove(at: index)
        if case .api = removed.kind { APIKeychain.delete(for: removed.id) }
        Log.app.info("Removed assistant \(removed.name, privacy: .public)")
        if id == currentID {
            setCurrent(assistants.first?.id)
        } else {
            save()
        }
    }

    func select(_ id: UUID) {
        guard id != currentID, assistants.contains(where: { $0.id == id }) else { return }
        setCurrent(id)
    }

    private func setCurrent(_ id: UUID?) {
        currentID = id
        save()
        if let current {
            Log.app.info("Current assistant: \(current.name, privacy: .public) (\(current.detail, privacy: .public))")
        } else {
            Log.app.info("No assistants left")
        }
        onCurrentChange?(current)
    }

    /// How many badge colors there are (the Dictation page's palette).
    static let colorCount = 8

    /// The color a new assistant gets unless you pick another: one no one has.
    func suggestedColor() -> Int {
        Self.unusedColor(in: assistants)
    }

    /// The first color no assistant has yet; once all are taken, the least used.
    private static func unusedColor(in list: [Assistant]) -> Int {
        let used = list.compactMap(\.colorIndex)
        return (0..<colorCount).min { a, b in
            let (ua, ub) = (used.filter { $0 == a }.count, used.filter { $0 == b }.count)
            return ua != ub ? ua < ub : a < b
        } ?? 0
    }

    private func save() {
        let defaults = UserDefaults.standard
        if let data = try? JSONEncoder().encode(assistants) { defaults.set(data, forKey: Self.listKey) }
        if let currentID {
            defaults.set(currentID.uuidString, forKey: Self.currentKey)
        } else {
            defaults.removeObject(forKey: Self.currentKey)
        }
    }

    /// Turns what you typed into the form Messages stores, or nil if it isn't
    /// a phone number or email:
    ///   "(650) 555-0123" → "+16505550123"   "+44 20 7946 0958" → "+442079460958"
    ///   "Bot@Example.com" → "bot@example.com"
    /// Ten-digit numbers without a country code are taken as US/Canada.
    nonisolated static func normalizedHandle(_ raw: String) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.contains("@") {
            let isEmail = text.range(of: #"^[^@\s]+@[^@\s]+\.[^@\s]+$"#, options: .regularExpression) != nil
            return isEmail ? text.lowercased() : nil
        }
        let allowed = Set("0123456789+()-. ")
        guard !text.isEmpty, text.allSatisfy(allowed.contains), text.lastIndex(of: "+") ?? text.startIndex == text.startIndex
        else { return nil }
        let digits = text.filter(\.isNumber)
        if text.hasPrefix("+") {
            return (8...15).contains(digits.count) ? "+" + digits : nil
        }
        switch digits.count {
        case 10: return "+1" + digits
        case 11 where digits.hasPrefix("1"): return "+" + digits
        default: return nil
        }
    }
}
