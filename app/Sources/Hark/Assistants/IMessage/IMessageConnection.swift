import Foundation

/// An assistant you text in Messages (Instinct, …).
///   Out:  MessageSender (AppleScript; screenshots from Messages' own folder)
///   Back: ChatDBWatcher (reads Messages' database for replies and reactions)
@MainActor
final class IMessageConnection: AssistantConnection {
    var onEvent: ((AssistantEvent) -> Void)?
    /// Every reply is in the Messages thread too.
    var repliesAreKeptElsewhere: Bool { true }

    private let sender: MessageSender
    private let watcher: ChatDBWatcher
    private var listening = false
    /// Newest chat.db row before the last send: a reaction to anything newer
    /// is a reaction to what you just sent (older ones are ignored).
    private var sendBaselineRowID: Int64 = .max

    init(name: String, handle: String) {
        sender = MessageSender(name: name, handle: handle)
        watcher = ChatDBWatcher(handle: handle)
    }

    /// Screenshot first, then your words once it's uploaded, so the assistant
    /// has the picture when it reads the question. A screenshot that fails is
    /// logged and skipped; your words still go.
    func send(_ request: AssistantRequest) async throws -> SendReceipt {
        sendBaselineRowID = listening ? watcher.latestRowID() : .max
        var includedScreenshot = false
        if let screenshot = request.screenshot {
            do {
                let baseline = await UploadWatch.latestRowID()
                try sender.sendImage(png: screenshot)
                await UploadWatch.waitForImageSent(after: baseline)
                includedScreenshot = true
            } catch {
                Log.send.error("Screenshot not sent: \(error.localizedDescription, privacy: .public)")
            }
        }
        try sender.send(request.text)
        return SendReceipt(includedScreenshot: includedScreenshot)
    }

    func startListening() throws {
        guard !listening else { return }
        try watcher.start { [weak self] event in self?.received(event) }
        listening = true
    }

    func stopListening() {
        guard listening else { return }
        watcher.stop()
        listening = false
    }

    private func received(_ event: ChatDBWatcher.Event) {
        switch event {
        case .reply(let text):
            onEvent?(.reply(text))
        case .reaction(let emoji, let target):
            guard target > sendBaselineRowID else { return } // on an older message
            onEvent?(.acknowledged(emoji))
        }
    }

    /// Clears out screenshots a previous run left in Messages' folder.
    static func cleanUp() {
        MessageSender.emptyOutbox()
    }
}
