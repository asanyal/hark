import Foundation
import SQLite3

/// Watches ~/Library/Messages/chat.db (read-only) for new incoming messages
/// and reactions from one handle — the logic proven in prototypes/listen, running
/// on its own background queue. Only active while Voice Mode is on.
final class ChatDBWatcher: @unchecked Sendable {
    enum WatchError: LocalizedError {
        case noAccess

        var errorDescription: String? {
            "Spoken responses can't read Messages. Allow Hark in System Settings → Privacy & Security → Full Disk Access, then turn on Enable Spoken Responses again."
        }
    }

    enum Event: Sendable {
        /// A real message from the handle.
        case reply(String)
        /// The handle reacted (tapback / emoji) to one of your messages.
        case reaction(emoji: String, targetRowID: Int64)
    }

    private let handle: String
    private let dbPath: String
    private let queue = DispatchQueue(label: "com.atins.hark.chatdb")
    private let pollInterval: DispatchTimeInterval = .milliseconds(750)
    private var db: OpaquePointer?
    private var pollStatement: OpaquePointer?
    private var timer: DispatchSourceTimer?
    private var lastSeen: Int64 = 0

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    /// Tapback codes. 2000–2005 are the classic six, 2006 is "react with any
    /// emoji" (the emoji is in associated_message_emoji), 2007 is a sticker.
    /// 3000+ are removals and are ignored.
    private static let classicReactions: [Int: String] = [
        2000: "❤️", 2001: "👍", 2002: "👎", 2003: "😂", 2004: "‼️", 2005: "❓",
    ]

    init(handle: String, dbPath: String = NSHomeDirectory() + "/Library/Messages/chat.db") {
        self.handle = handle
        self.dbPath = dbPath
    }

    /// Opens chat.db and starts polling for messages newer than now.
    /// `onEvent` is called on the main thread.
    func start(onEvent: @escaping @MainActor (Event) -> Void) throws {
        try queue.sync {
            guard timer == nil else { return }
            try open()

            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + pollInterval, repeating: pollInterval)
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                let events = self.poll()
                guard !events.isEmpty else { return }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { events.forEach(onEvent) }
                }
            }
            timer.resume()
            self.timer = timer
        }
        Log.listener.info("Watching chat.db for messages from \(self.handle, privacy: .public) (after ROWID \(self.lastSeen, privacy: .public))")
    }

    func stop() {
        queue.sync {
            timer?.cancel()
            timer = nil
            close()
        }
        Log.listener.info("Stopped watching chat.db")
    }

    /// Newest ROWID in the database right now (0 if not watching). Taken just
    /// before sending, so a reaction can be matched to "the message you just sent".
    func latestRowID() -> Int64 {
        queue.sync {
            guard let db else { return 0 }
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_prepare_v2(db, "SELECT IFNULL(MAX(ROWID), 0) FROM message", -1, &stmt, nil) == SQLITE_OK,
                  sqlite3_step(stmt) == SQLITE_ROW
            else { return 0 }
            return sqlite3_column_int64(stmt, 0)
        }
    }

    // MARK: - Database (queue only)

    private func open() throws {
        guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            Log.listener.error("Can't open chat.db: \(String(cString: sqlite3_errmsg(self.db)), privacy: .public)")
            close()
            throw WatchError.noAccess
        }
        sqlite3_busy_timeout(db, 500) // Messages may be mid-write

        // Without Full Disk Access, the first statement is where it fails.
        var maxStatement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT IFNULL(MAX(ROWID), 0) FROM message", -1, &maxStatement, nil) == SQLITE_OK else {
            Log.listener.error("Can't read chat.db: \(String(cString: sqlite3_errmsg(self.db)), privacy: .public)")
            close()
            throw WatchError.noAccess
        }
        lastSeen = sqlite3_step(maxStatement) == SQLITE_ROW ? sqlite3_column_int64(maxStatement, 0) : 0
        sqlite3_finalize(maxStatement)

        // Older macOS has no custom-emoji column.
        let emojiColumn = hasColumn("associated_message_emoji") ? "m.associated_message_emoji" : "NULL"

        // A reaction points at its target as "p:0/<guid>" (or "bp:<guid>").
        // Only reactions to your own messages count.
        let sql = """
            SELECT m.ROWID, m.text, m.attributedBody, m.associated_message_type, \(emojiColumn),
                   (SELECT t.ROWID FROM message t
                     WHERE t.is_from_me = 1
                       AND t.guid = CASE
                           WHEN instr(m.associated_message_guid, '/') > 0
                               THEN substr(m.associated_message_guid, instr(m.associated_message_guid, '/') + 1)
                           WHEN m.associated_message_guid LIKE 'bp:%'
                               THEN substr(m.associated_message_guid, 4)
                           ELSE m.associated_message_guid END)
            FROM message m
            JOIN handle h ON h.ROWID = m.handle_id
            WHERE h.id = ?1
              AND m.is_from_me = 0
              AND m.item_type = 0
              AND (m.associated_message_type = 0 OR m.associated_message_type BETWEEN 2000 AND 2007)
              AND m.ROWID > ?2
            ORDER BY m.ROWID
            """
        guard sqlite3_prepare_v2(db, sql, -1, &pollStatement, nil) == SQLITE_OK else {
            Log.listener.error("Can't prepare poll query: \(String(cString: sqlite3_errmsg(self.db)), privacy: .public)")
            close()
            throw WatchError.noAccess
        }
    }

    private func hasColumn(_ name: String) -> Bool {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let sql = "SELECT COUNT(*) FROM pragma_table_info('message') WHERE name = ?1"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
        sqlite3_bind_text(stmt, 1, name, -1, Self.transient)
        return sqlite3_step(stmt) == SQLITE_ROW && sqlite3_column_int(stmt, 0) > 0
    }

    private func close() {
        if let pollStatement { sqlite3_finalize(pollStatement) }
        pollStatement = nil
        if let db { sqlite3_close(db) }
        db = nil
    }

    private func poll() -> [Event] {
        guard let stmt = pollStatement else { return [] }
        sqlite3_reset(stmt) // fresh read each poll, so new WAL commits are visible
        sqlite3_bind_text(stmt, 1, handle, -1, Self.transient)
        sqlite3_bind_int64(stmt, 2, lastSeen)

        var events: [Event] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else {
                Log.listener.error("Poll error: \(String(cString: sqlite3_errmsg(self.db)), privacy: .public)")
                break
            }
            lastSeen = sqlite3_column_int64(stmt, 0)
            let type = Int(sqlite3_column_int(stmt, 3))

            if type == 0 {
                let text = Self.messageText(stmt, textColumn: 1, bodyColumn: 2)
                Log.listener.info("New message (ROWID \(self.lastSeen, privacy: .public)): \"\(text, privacy: .public)\"")
                if !text.isEmpty { events.append(.reply(text)) } // skip attachment-only messages
                continue
            }

            guard sqlite3_column_type(stmt, 5) != SQLITE_NULL else {
                Log.listener.debug("Reaction \(type, privacy: .public) (ROWID \(self.lastSeen, privacy: .public)) isn't on one of your messages; ignoring")
                continue
            }
            let target = sqlite3_column_int64(stmt, 5)
            var emoji = Self.classicReactions[type] ?? ""
            if emoji.isEmpty, let cEmoji = sqlite3_column_text(stmt, 4) { emoji = String(cString: cEmoji) }
            if emoji.isEmpty { emoji = "✨" } // sticker, or an emoji we couldn't read
            Log.listener.info("Reaction \(emoji, privacy: .public) (type \(type, privacy: .public)) on your message ROWID \(target, privacy: .public)")
            events.append(.reaction(emoji: emoji, targetRowID: target))
        }
        return events
    }

    // MARK: - Message body decoding

    private static func messageText(_ stmt: OpaquePointer, textColumn: Int32, bodyColumn: Int32) -> String {
        var text = ""
        if let cText = sqlite3_column_text(stmt, textColumn) {
            text = String(cString: cText)
        }
        if text.isEmpty, let blob = sqlite3_column_blob(stmt, bodyColumn) {
            let data = Data(bytes: blob, count: Int(sqlite3_column_bytes(stmt, bodyColumn)))
            text = decodeAttributedBody(data) ?? ""
        }
        // U+FFFC is the placeholder Messages uses for inline attachments.
        return text.replacingOccurrences(of: "\u{FFFC}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Recent macOS often leaves `message.text` NULL and stores the body only
    /// in `attributedBody` (typedstream). The string follows "NSString":
    ///   "NSString" <version bytes> '+' <length> <utf8 bytes>
    /// where <length> is one byte, or 0x81 + UInt16 LE, or 0x82 + UInt32 LE.
    private static func decodeAttributedBody(_ data: Data) -> String? {
        let bytes = [UInt8](data)
        guard let classRange = bytes.firstRange(of: Array("NSString".utf8)) else { return nil }

        let searchEnd = min(classRange.upperBound + 12, bytes.count)
        guard let plus = bytes[classRange.upperBound..<searchEnd].firstIndex(of: 0x2B) else { return nil }
        var i = plus + 1
        guard i < bytes.count else { return nil }

        let length: Int
        switch bytes[i] {
        case 0x81:
            guard i + 2 < bytes.count else { return nil }
            length = Int(bytes[i + 1]) | Int(bytes[i + 2]) << 8
            i += 3
        case 0x82:
            guard i + 4 < bytes.count else { return nil }
            length = Int(bytes[i + 1]) | Int(bytes[i + 2]) << 8 | Int(bytes[i + 3]) << 16 | Int(bytes[i + 4]) << 24
            i += 5
        default:
            length = Int(bytes[i])
            i += 1
        }
        guard length > 0, i + length <= bytes.count else { return nil }
        return String(bytes: bytes[i..<(i + length)], encoding: .utf8)
    }
}
