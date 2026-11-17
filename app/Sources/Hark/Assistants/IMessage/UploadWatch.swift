import Foundation
import SQLite3

/// Waits for a screenshot you just sent to finish uploading, by watching
/// chat.db (read-only), so the text that follows it lands after the image
/// and the assistant sees them in that order.
enum UploadWatch {
    private static let dbPath = NSHomeDirectory() + "/Library/Messages/chat.db"

    /// Newest message ROWID right now; nil if chat.db can't be read.
    static func latestRowID() async -> Int64? {
        await Task.detached { query("SELECT IFNULL(MAX(ROWID), 0) FROM message") { stmt in
            sqlite3_column_int64(stmt, 0)
        } }.value
    }

    /// Returns once the newest outgoing attachment after `baseline` is sent (or
    /// failed), or after `timeout`. Without chat.db access it just waits a moment.
    static func waitForImageSent(after baseline: Int64?, timeout: Duration = .seconds(12)) async {
        guard let baseline else {
            try? await Task.sleep(for: .seconds(2))
            return
        }
        let start = ContinuousClock.now
        let sql = """
            SELECT is_sent, error FROM message
            WHERE is_from_me = 1 AND cache_has_attachments = 1 AND ROWID > \(baseline)
            ORDER BY ROWID DESC LIMIT 1
            """
        while ContinuousClock.now - start < timeout {
            let status = await Task.detached {
                query(sql) { stmt in (sqlite3_column_int(stmt, 0), sqlite3_column_int(stmt, 1)) }
            }.value
            if let (sent, error) = status, sent == 1 || error != 0 {
                Log.send.info("Screenshot \(error == 0 ? "uploaded" : "failed (error \(error))", privacy: .public) after \((ContinuousClock.now - start).formatted(.units(allowed: [.seconds, .milliseconds])), privacy: .public)")
                return
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        Log.send.error("Screenshot still uploading after \(timeout, privacy: .public); sending the text anyway")
    }

    /// Runs a one-row query on a fresh read-only connection.
    private static func query<T>(_ sql: String, _ read: (OpaquePointer?) -> T) -> T? {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return nil }
        sqlite3_busy_timeout(db, 500)
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return read(stmt)
    }
}
