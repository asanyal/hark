import Carbon
import Foundation

/// Sends text and screenshots to one Messages contact via AppleScript, in the
/// background (Messages never comes to the front) — the approach proven in
/// prototypes/send and prototypes/look. Text and paths are passed as handler
/// parameters, never spliced into the script source. Used by IMessageConnection.
@MainActor
final class MessageSender {
    enum SendError: LocalizedError {
        case script(String)
        case notAuthorized
        case participantNotFound(name: String, handle: String)
        case failed(Int, String)

        var errorDescription: String? {
            switch self {
            case .script(let detail):
                "Couldn't prepare the Messages script: \(detail)"
            case .notAuthorized:
                "Not allowed to control Messages. Enable it in System Settings → Privacy & Security → Automation → Hark."
            case .participantNotFound(let name, let handle):
                "Messages couldn't find \(name) (\(handle)). Check the handle in Preferences."
            case .failed(let number, let message):
                "Send failed (\(number)): \(message)"
            }
        }
    }

    private static let source = """
    on send_to_assistant(theText, theHandle)
        tell application "Messages"
            set svc to 1st account whose service type = iMessage
            send theText to participant theHandle of svc
        end tell
    end send_to_assistant

    on send_file_to_assistant(thePath, theHandle)
        tell application "Messages"
            set svc to 1st account whose service type = iMessage
            send (POSIX file thePath) to participant theHandle of svc
        end tell
    end send_file_to_assistant
    """

    /// Messages is sandboxed: a file it's handed from anywhere else uploads and
    /// then shows "Not Delivered". Inside its own folder it sends fine. (Hark
    /// can write here because it has Full Disk Access.)
    static let outbox = URL(fileURLWithPath: NSHomeDirectory())
        .appending(path: "Library/Messages/Attachments/Hark")
    /// How long a screenshot stays in the outbox: long enough for Messages to
    /// upload it. Messages keeps its own copy in the chat.
    private static let outboxLifetime: Duration = .seconds(120)

    private let name: String
    private let handle: String
    private var script: NSAppleScript?

    init(name: String, handle: String) {
        self.name = name
        self.handle = handle
    }

    /// Blocks the main thread for the duration of the Apple event (usually well
    /// under a second; NSAppleScript must be used from the main thread).
    func send(_ text: String) throws {
        Log.send.info("Sending \(text.count, privacy: .public) chars to \(self.name, privacy: .public) (\(self.handle, privacy: .public))")
        try call("send_to_assistant", text)
    }

    /// Sends a PNG (held in memory until now) as an image message. It's
    /// written to Messages' own folder just for the upload, then deleted.
    func sendImage(png: Data) throws {
        let files = FileManager.default
        try files.createDirectory(at: Self.outbox, withIntermediateDirectories: true)
        let file = Self.outbox.appending(path: "Screen \(UUID().uuidString.prefix(8)).png")
        try png.write(to: file)
        Log.send.info("Sending screenshot (\(png.count, privacy: .public) bytes) to \(self.name, privacy: .public)")
        defer {
            Task {
                try? await Task.sleep(for: Self.outboxLifetime)
                try? FileManager.default.removeItem(at: file)
            }
        }
        try call("send_file_to_assistant", file.path)
    }

    /// Deletes screenshots left in the outbox (e.g. if Hark quit mid-upload).
    static func emptyOutbox() {
        let files = FileManager.default
        let cutoff = Date().addingTimeInterval(-120)
        for file in (try? files.contentsOfDirectory(at: outbox, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if modified < cutoff { try? files.removeItem(at: file) }
        }
    }

    private func call(_ handler: String, _ value: String) throws {
        let script = try compiledScript()

        let params = NSAppleEventDescriptor.list()
        params.insert(NSAppleEventDescriptor(string: value), at: 1)
        params.insert(NSAppleEventDescriptor(string: handle), at: 2)

        let event = NSAppleEventDescriptor(
            eventClass: AEEventClass(kASAppleScriptSuite),
            eventID: AEEventID(kASSubroutineEvent),
            targetDescriptor: .currentProcess(),
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
        event.setParam(NSAppleEventDescriptor(string: handler), forKeyword: AEKeyword(keyASSubroutineName))
        event.setParam(params, forKeyword: AEKeyword(keyDirectObject))

        var errorInfo: NSDictionary?
        script.executeAppleEvent(event, error: &errorInfo)
        guard let errorInfo else {
            Log.send.info("Sent")
            return
        }

        let number = errorInfo[NSAppleScript.errorNumber] as? Int ?? 0
        let message = errorInfo[NSAppleScript.errorMessage] as? String ?? "\(errorInfo)"
        Log.send.error("AppleScript error \(number, privacy: .public): \(message, privacy: .public)")
        switch number {
        case -1743: throw SendError.notAuthorized
        case -1728: throw SendError.participantNotFound(name: name, handle: handle)
        default: throw SendError.failed(number, message)
        }
    }

    private func compiledScript() throws -> NSAppleScript {
        if let script { return script }
        guard let script = NSAppleScript(source: Self.source) else { throw SendError.script("init failed") }
        var errorInfo: NSDictionary?
        guard script.compileAndReturnError(&errorInfo) else {
            throw SendError.script("\(errorInfo ?? [:])")
        }
        self.script = script
        return script
    }
}
