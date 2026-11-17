import Foundation

/// An AI assistant you can talk to. What differs between them is how Hark
/// reaches it (`kind`); everything else (dictation, screen context, spoken
/// replies) works the same for all of them.
///
/// This is plain data, saved in UserDefaults. The behaviour lives in an
/// `AssistantConnection` made from it (see `makeConnection()`).
struct Assistant: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var kind: Kind
    /// Which badge color it has (an index into the Dictation page's palette).
    /// Chosen when it's added, to differ from the others; nil only for
    /// assistants saved before colors existed, until the store assigns one.
    var colorIndex: Int?

    enum Kind: Codable, Equatable {
        /// A contact in Messages: "+16505550123" or "name@example.com".
        case iMessage(handle: String)
        /// An app reached through its web API (Muse, …). The API key isn't
        /// here: it's in the Keychain, under the assistant's id.
        case api(config: APIConfig)
    }

    /// What's shown under the name in Preferences and the menu.
    var detail: String {
        switch kind {
        case .iMessage(let handle): handle
        case .api(let config): "\(config.provider.displayName) · \(config.model)"
        }
    }

    /// Builds the object that sends to this assistant and hears back from it.
    @MainActor
    func makeConnection() -> any AssistantConnection {
        switch kind {
        case .iMessage(let handle): IMessageConnection(name: name, handle: handle)
        case .api(let config): APIConnection(assistantID: id, name: name, config: config)
        }
    }
}

/// How to reach an API assistant.
struct APIConfig: Codable, Equatable {
    var provider: APIProvider
    var model: String
}

/// The services Hark knows how to call. Adding one is a new case here; they
/// all speak the OpenAI-style Chat Completions format.
enum APIProvider: String, Codable, CaseIterable, Identifiable {
    case muse

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .muse: "Muse"
        }
    }

    var baseURL: URL {
        switch self {
        case .muse: URL(string: "https://api.meta.ai/v1")!
        }
    }

    var defaultModel: String {
        switch self {
        case .muse: "muse-spark-1.1"
        }
    }

    /// Where you get an API key, linked from Preferences.
    var keyPage: URL {
        switch self {
        case .muse: URL(string: "https://dev.meta.ai")!
        }
    }
}

// MARK: - Saving

extension Assistant {
    private enum CodingKeys: String, CodingKey {
        case id, name, kind, colorIndex
        case handle // before API assistants existed, every assistant was {id, name, handle}
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        colorIndex = try container.decodeIfPresent(Int.self, forKey: .colorIndex)
        if let kind = try container.decodeIfPresent(Kind.self, forKey: .kind) {
            self.kind = kind
        } else {
            kind = .iMessage(handle: try container.decode(String.self, forKey: .handle))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encodeIfPresent(colorIndex, forKey: .colorIndex)
        try container.encode(kind, forKey: .kind)
    }
}
