import Foundation

/// What you're sending: your words (with any screen context lines already
/// added) and, if your request was about the screen, a screenshot.
struct AssistantRequest {
    var text: String
    var screenshot: Data?
}

/// What came of a send.
struct SendReceipt {
    /// The screenshot went along (false if there wasn't one, or it failed).
    var includedScreenshot: Bool
}

/// What an assistant says back. Delivered on the main thread.
enum AssistantEvent {
    /// A reply to read out. Some assistants send several in a row.
    case reply(String)
    /// The assistant reacted to what you just sent (an emoji), before replying.
    case acknowledged(String)
    /// Sending went through but the reply couldn't be had, e.g. a bad API key.
    case failed(String)
}

/// The one thing that differs between assistants: how Hark reaches them.
/// AppController only ever talks to this, never to Messages or an API directly.
///
///   IMessageConnection: Messages.app (AppleScript out, chat.db back in)
///   APIConnection:      a web API (one HTTPS request, the reply comes back on it)
///
/// A connection is made for the current assistant and thrown away when you
/// switch (see `close()`).
@MainActor
protocol AssistantConnection: AnyObject {
    /// Called with replies, reactions and late failures.
    var onEvent: ((AssistantEvent) -> Void)? { get set }

    /// True if replies are also kept somewhere you can read them later (the
    /// Messages thread). False means a reply that isn't spoken is gone.
    var repliesAreKeptElsewhere: Bool { get }

    /// Sends your request. Returns once it's on its way; the reply comes
    /// later through `onEvent`.
    func send(_ request: AssistantRequest) async throws -> SendReceipt

    /// Start/stop hearing back. Only on while Spoken Responses is on, so an
    /// assistant whose replies cost something to watch for (reading Messages'
    /// database) doesn't do it otherwise.
    func startListening() throws
    func stopListening()

    /// Drop a reply that's still on its way (you interrupted or asked again).
    func cancelReply()

    /// Done with this connection: stop everything.
    func close()
}

/// Shared behaviour. Connections get these unless they say otherwise.
extension AssistantConnection {
    var repliesAreKeptElsewhere: Bool { false }
    func startListening() throws {}
    func stopListening() {}
    func cancelReply() {}

    func close() {
        cancelReply()
        stopListening()
        onEvent = nil
    }
}
