import Foundation

/// An assistant reached through a web API (Muse, …), using the OpenAI-style
/// Chat Completions format: one HTTPS request per question, and the reply
/// comes back on it. No other app is involved, and nothing appears on screen.
///
/// Unlike iMessage, the API remembers nothing between requests, so this keeps
/// the conversation itself (in memory only), and starts afresh after 30
/// minutes without a question.
@MainActor
final class APIConnection: AssistantConnection {
    enum APIError: LocalizedError {
        case missingKey(String)
        case badKey(String)
        case billing(String, URL)
        case http(Int, String?)
        case emptyReply

        var errorDescription: String? {
            switch self {
            case .missingKey(let name): "\(name) has no API key. Add it in Preferences."
            case .badKey(let name): "\(name) didn't accept the API key. Check it in Preferences."
            case .billing(let name, let page): "\(name)'s API account has a billing problem. Fix it at \(page.host() ?? "the developer site") → Billing."
            case .http(let status, let message): "The assistant's server said \(message ?? "error \(status)")."
            case .emptyReply: "The assistant sent back an empty reply."
            }
        }
    }

    var onEvent: ((AssistantEvent) -> Void)?

    private let assistantID: UUID
    private let name: String
    private let config: APIConfig
    private let session: URLSession
    private var history: [ChatMessage] = []
    private var lastAsked: Date?
    private var replyTask: Task<Void, Never>?
    private var key: String?

    /// The conversation is forgotten after this long without a question.
    private static let conversationTimeout: TimeInterval = 30 * 60
    /// Earlier turns kept and resent with each question (most recent first).
    private static let maxHistory = 20

    /// Replies are read aloud, so ask for short, plain spoken answers.
    private static let instructions = """
    You are a voice assistant. The user speaks to you from their Mac and \
    hears your reply read aloud. Answer in short, plain spoken sentences: \
    no markdown, no lists, no headings, no emoji, no links unless asked. \
    Keep it to a few sentences unless they ask for more. Their message may \
    end with lines describing what's on their screen (app, URL, selected \
    text), and may come with a screenshot of the window they're looking at.
    """

    init(assistantID: UUID, name: String, config: APIConfig, session: URLSession = .shared) {
        self.assistantID = assistantID
        self.name = name
        self.config = config
        self.session = session
    }

    /// Checks there's a key, then sends the question in the background; the
    /// reply (or what went wrong) arrives through `onEvent`.
    func send(_ request: AssistantRequest) async throws -> SendReceipt {
        // Read from the Keychain once, then kept in memory, so macOS asks at most once per launch.
        if key == nil { key = APIKeychain.key(for: assistantID) }
        guard let key, !key.isEmpty else { throw APIError.missingKey(name) }
        cancelReply() // a new question replaces one still being answered

        if let lastAsked, Date().timeIntervalSince(lastAsked) > Self.conversationTimeout { history.removeAll() }
        lastAsked = Date()

        let question = ChatMessage.user(request.text, screenshot: request.screenshot)
        let body = ChatRequest(model: config.model,
                               messages: [.system(Self.instructions)] + history + [question])
        // Earlier screenshots aren't resent: they're large, and the question is about the latest one.
        history.append(.user(request.text, screenshot: nil))
        let urlRequest = try makeRequest(body, key: key)

        Log.send.info("Asking \(self.name, privacy: .public) (\(self.config.model, privacy: .public)): \(request.text.count, privacy: .public) chars, screenshot \(request.screenshot?.count ?? 0, privacy: .public) bytes, \(self.history.count - 1, privacy: .public) earlier messages")
        replyTask = Task { [weak self] in
            guard let self else { return }
            do {
                let reply = try await fetchReply(urlRequest)
                guard !Task.isCancelled else { return }
                remember(.assistant(reply))
                onEvent?(.reply(reply))
            } catch is CancellationError {
            } catch let error as URLError where error.code == .cancelled {
            } catch {
                Log.send.error("\(self.name, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                if history.last?.role == "user" { history.removeLast() } // unanswered, so don't keep it
                onEvent?(.failed(error.localizedDescription))
            }
        }
        return SendReceipt(includedScreenshot: request.screenshot != nil)
    }

    func cancelReply() {
        replyTask?.cancel()
        replyTask = nil
    }

    // MARK: - HTTP

    private func makeRequest(_ body: ChatRequest, key: String) throws -> URLRequest {
        var request = URLRequest(url: config.provider.baseURL.appending(path: "chat/completions"))
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        return request
    }

    private func fetchReply(_ request: URLRequest) async throws -> String {
        let started = ContinuousClock.now
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let message = (try? JSONDecoder().decode(ErrorResponse.self, from: data))?.error.message
            Log.send.error("HTTP \(status, privacy: .public): \(message ?? String(decoding: data.prefix(500), as: UTF8.self), privacy: .public)")
            if status == 401 || status == 403 { throw APIError.badKey(name) }
            if status == 402 { throw APIError.billing(name, config.provider.keyPage) }
            throw APIError.http(status, message)
        }
        let reply = try JSONDecoder().decode(ChatResponse.self, from: data)
        let text = (reply.choices.first?.message.content ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw APIError.emptyReply }
        Log.send.info("\(self.name, privacy: .public) replied in \((ContinuousClock.now - started).formatted(.units(allowed: [.seconds, .milliseconds])), privacy: .public): \(text.count, privacy: .public) chars")
        return text
    }

    private func remember(_ message: ChatMessage) {
        history.append(message)
        if history.count > Self.maxHistory { history.removeFirst(history.count - Self.maxHistory) }
    }
}

// MARK: - Chat Completions format

/// One message in the conversation. Content is plain text, or text plus an
/// image (a PNG sent inline as a data: URL).
private struct ChatMessage: Encodable {
    let role: String
    let content: [Part]

    struct Part: Encodable {
        let type: String
        var text: String?
        var image_url: ImageURL?

        struct ImageURL: Encodable { let url: String }
    }

    /// Text-only messages are sent as a plain string, which every
    /// compatible server accepts; parts only when there's an image.
    func encode(to encoder: Encoder) throws {
        enum Keys: String, CodingKey { case role, content }
        var container = encoder.container(keyedBy: Keys.self)
        try container.encode(role, forKey: .role)
        if content.count == 1, let text = content[0].text {
            try container.encode(text, forKey: .content)
        } else {
            try container.encode(content, forKey: .content)
        }
    }

    static func system(_ text: String) -> ChatMessage {
        ChatMessage(role: "system", content: [Part(type: "text", text: text)])
    }

    static func user(_ text: String, screenshot: Data?) -> ChatMessage {
        var parts = [Part(type: "text", text: text)]
        if let screenshot {
            parts.append(Part(type: "image_url",
                              image_url: .init(url: "data:image/png;base64," + screenshot.base64EncodedString())))
        }
        return ChatMessage(role: "user", content: parts)
    }

    static func assistant(_ text: String) -> ChatMessage {
        ChatMessage(role: "assistant", content: [Part(type: "text", text: text)])
    }
}

private struct ChatRequest: Encodable {
    let model: String
    let messages: [ChatMessage]
}

private struct ChatResponse: Decodable {
    struct Choice: Decodable {
        struct Message: Decodable { let content: String? }
        let message: Message
    }
    let choices: [Choice]
}

private struct ErrorResponse: Decodable {
    struct Detail: Decodable { let message: String }
    let error: Detail
}
