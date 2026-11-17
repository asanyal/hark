import Foundation
import FoundationModels

/// Decides whether what you said is about what's on your screen ("look at
/// this", "what does this error mean", "summarize this thread"), so the
/// captured ScreenContext goes along with it.
///   1. Clear phrases match instantly.
///   2. Anything else asks Apple's on-device model (Apple Intelligence):
///      local, free, about 0.3 s. If it's off or slow, the phrase check stands.
enum ScreenIntent {
    static func isAboutScreen(_ text: String) async -> Bool {
        if matchesPhrase(text) {
            Log.app.info("Screen intent: phrase match")
            return true
        }
        guard case .available = SystemLanguageModel.default.availability else { return false }
        let answer = await withTaskGroup(of: Bool?.self) { group in
            group.addTask { await askModel(text) }
            group.addTask {
                try? await Task.sleep(for: .seconds(2.5))
                return nil // too slow: don't hold up the send
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        Log.app.info("Screen intent: model said \(answer.map { $0 ? "yes" : "no" } ?? "nothing in time", privacy: .public)")
        return answer ?? false
    }

    // MARK: - Phrases

    private static let phrases: [String] = [
        #"\b(look|looking|see|seeing|check|checking)\b.{0,20}\b(this|that|here)\b"#,
        #"\bwhat am i (looking at|seeing)\b"#,
        #"\b(on|of) (my|the) screen\b"#,
        #"\bscreen ?shot\b"#,
        #"\b(this|that|the current) (window|page|screen|tab|site|website|message|thread|conversation|chat|email|doc|document|file|error|code|image|picture|photo|chart|graph|table|form|article|post|slide)\b"#,
        #"\bwhat i('ve| have)? (got )?(open|selected)\b"#,
        #"\b(which|any|all|each|one|none) of (these|those)\b"#,
        #"\b(the |my )?(selected|highlighted) (text|part|bit|words?|line|lines|paragraph)\b"#,
        #"\b(rewrite|reword|rephrase|proofread|fix|translate|explain|summari[sz]e|shorten|improve|reply to|respond to|answer) (this|that|these|those)\b"#,
    ]

    static func matchesPhrase(_ text: String) -> Bool {
        let lower = text.lowercased()
        return phrases.contains { lower.range(of: $0, options: .regularExpression) != nil }
    }

    // MARK: - On-device model

    private static let instructions = """
    The user is talking to an AI assistant while sitting at their computer. \
    Decide if their request needs a picture of their screen to answer: does \
    it point at something visible right now (a window, page, message thread, \
    email, document, code, error, price, person, image or selected text)?

    Pointing words such as "this", "that", "these", "here", "the thread", \
    "this guy", "this price" usually mean the screen. Time words such as \
    "this weekend", "this Friday", "this year" don't. Reminders, general \
    questions and tasks about other people don't need the screen.

    Examples:
    "what's this guy's name in the thread" → YES
    "who sent the last message here" → YES
    "is this price any good" → YES
    "explain this paragraph" → YES
    "remind me to call mom at 5" → NO
    "what's the weather tomorrow" → NO
    "book a table this Friday" → NO
    "text Sam happy birthday" → NO

    Answer with exactly one word: YES or NO.
    """

    /// Loads the model ahead of the first request.
    static func prewarm() {
        guard case .available = SystemLanguageModel.default.availability else { return }
        LanguageModelSession(instructions: instructions).prewarm()
    }

    private static func askModel(_ text: String) async -> Bool? {
        // A fresh session each time, so earlier requests don't sway the answer.
        let session = LanguageModelSession(instructions: instructions)
        do {
            let reply = try await session.respond(to: "Request: \"\(text)\"")
            return reply.content.trimmingCharacters(in: .whitespacesAndNewlines).uppercased().hasPrefix("YES")
        } catch {
            Log.app.error("Screen intent model failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}
