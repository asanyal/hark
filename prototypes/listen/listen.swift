// instinct-listen — print Instinct's iMessage replies as they arrive, by
// reading ~/Library/Messages/chat.db directly (read-only).
//
// Usage:
//   ./prototypes/listen/instinct-listen              # wait for new replies
//   ./prototypes/listen/instinct-listen --last 3     # print the last 3 replies first, then wait
//   ./prototypes/listen/instinct-listen --interval 0.25 --plain
//
// Options:
//   --last N            print the N most recent replies before waiting (default 0)
//   --interval SECONDS  how often to poll chat.db; fractions allowed (default 1)
//   --plain             print only the reply text, no timestamp (handy for piping)
//
// Needs Full Disk Access for the app you run it from (Terminal, iTerm, Claude…).
// Listens for TEST_ASSISTANT_NUMBER, from prototypes/.env or the environment.
//
// Output: replies go to stdout as "[HH:mm:ss] text"; status/errors go to stderr.

import Foundation
import SQLite3

let instinctHandle = testAssistantNumber()
let dbPath = NSHomeDirectory() + "/Library/Messages/chat.db"
let usage = "usage: instinct-listen [--last N] [--interval SECONDS] [--plain]"

setvbuf(stdout, nil, _IOLBF, 0) // flush each line, even when piped

func status(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}

func fail(_ message: String, code: Int32 = 1) -> Never {
    status(message)
    exit(code)
}

// MARK: - Arguments

var backlog = 0
var pollInterval: TimeInterval = 1.0
var plainOutput = false
var argIterator = CommandLine.arguments.dropFirst().makeIterator()
while let arg = argIterator.next() {
    switch arg {
    case "--last":
        guard let value = argIterator.next(), let n = Int(value), n >= 0 else { fail(usage, code: 64) }
        backlog = n
    case "--interval":
        guard let value = argIterator.next(), let s = Double(value), s >= 0.05, s <= 3600 else {
            fail("--interval must be between 0.05 and 3600 seconds\n" + usage, code: 64)
        }
        pollInterval = s
    case "--plain":
        plainOutput = true
    case "-h", "--help":
        print(usage)
        exit(0)
    default:
        fail(usage, code: 64)
    }
}

// MARK: - Database

let fullDiskAccessHint = """
Couldn't read \(dbPath).
This almost always means the app you ran this from lacks Full Disk Access:
System Settings → Privacy & Security → Full Disk Access → enable your terminal app
(Terminal, iTerm, Claude…), then quit and reopen it and retry.
"""

var db: OpaquePointer?
guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
    fail(fullDiskAccessHint)
}
sqlite3_busy_timeout(db, 2000) // Messages may be mid-write; wait instead of erroring

let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

func prepare(_ sql: String) -> OpaquePointer {
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
        // The first statement is where a missing permission actually surfaces.
        fail(fullDiskAccessHint + "\n(sqlite: \(String(cString: sqlite3_errmsg(db))))")
    }
    return stmt
}

/// Incoming, real (non-tapback, non-system) messages from Instinct.
let replyFilter = """
    FROM message m
    JOIN handle h ON h.ROWID = m.handle_id
    WHERE h.id = ?1
      AND m.is_from_me = 0
      AND m.associated_message_type = 0
      AND m.item_type = 0
    """

func scalarInt(_ sql: String, bind: (OpaquePointer) -> Void = { _ in }) -> Int64 {
    let stmt = prepare(sql)
    defer { sqlite3_finalize(stmt) }
    bind(stmt)
    return sqlite3_step(stmt) == SQLITE_ROW ? sqlite3_column_int64(stmt, 0) : 0
}

func bindHandle(_ stmt: OpaquePointer) {
    sqlite3_bind_text(stmt, 1, instinctHandle, -1, SQLITE_TRANSIENT)
}

// MARK: - Message body decoding

/// Recent macOS versions often leave `message.text` NULL and store the body
/// only in `attributedBody`, an NSAttributedString in NeXT "typedstream"
/// format. The plain string sits right after the "NSString" class name:
///   ... "NSString" <version bytes> '+' <length> <utf8 bytes> ...
/// where <length> is one byte, or 0x81 + UInt16 LE, or 0x82 + UInt32 LE.
func decodeAttributedBody(_ data: Data) -> String? {
    let bytes = [UInt8](data)
    guard let classRange = bytes.firstRange(of: Array("NSString".utf8)) else { return nil }

    // Find the '+' marker that precedes the string length (a few bytes later).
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

func messageText(_ stmt: OpaquePointer, textColumn: Int32, bodyColumn: Int32) -> String {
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

/// `message.date` is seconds since 2001-01-01 on old macOS, nanoseconds on newer.
func messageDate(_ raw: Int64) -> Date {
    let seconds = raw > 1_000_000_000_000 ? Double(raw) / 1_000_000_000 : Double(raw)
    return Date(timeIntervalSinceReferenceDate: seconds)
}

// MARK: - Main loop

if scalarInt("SELECT COUNT(*) FROM handle WHERE id = ?1", bind: bindHandle) == 0 {
    status("warning: no conversation with \(instinctHandle) found in chat.db yet — will keep watching.")
}

var lastSeen: Int64
if backlog > 0 {
    // Start just before the Nth most recent reply so those get printed first.
    let oldest = scalarInt("""
        SELECT MIN(rowid) FROM (SELECT m.ROWID AS rowid \(replyFilter) ORDER BY m.ROWID DESC LIMIT ?2)
        """) { stmt in
        bindHandle(stmt)
        sqlite3_bind_int(stmt, 2, Int32(backlog))
    }
    lastSeen = max(oldest - 1, 0)
} else {
    lastSeen = scalarInt("SELECT IFNULL(MAX(ROWID), 0) FROM message")
}

let pollStatement = prepare("""
    SELECT m.ROWID, m.date, m.text, m.attributedBody
    \(replyFilter)
      AND m.ROWID > ?2
    ORDER BY m.ROWID
    """)

let timeFormatter = DateFormatter()
timeFormatter.dateFormat = "HH:mm:ss"

status("Listening for replies from Instinct (\(instinctHandle)), polling every \(pollInterval)s. Ctrl-C to stop.")

while true {
    sqlite3_reset(pollStatement) // each step after a reset starts a fresh read, so new WAL commits are visible
    bindHandle(pollStatement)
    sqlite3_bind_int64(pollStatement, 2, lastSeen)

    while true {
        let rc = sqlite3_step(pollStatement)
        if rc == SQLITE_DONE { break }
        guard rc == SQLITE_ROW else {
            status("sqlite error: \(String(cString: sqlite3_errmsg(db))) — retrying")
            break
        }
        lastSeen = sqlite3_column_int64(pollStatement, 0)
        let date = messageDate(sqlite3_column_int64(pollStatement, 1))
        let text = messageText(pollStatement, textColumn: 2, bodyColumn: 3)
        let body = text.isEmpty ? "(non-text message)" : text
        print(plainOutput ? body : "[\(timeFormatter.string(from: date))] \(body)")
    }

    Thread.sleep(forTimeInterval: pollInterval)
}

/// The assistant to test with (its iMessage phone number or email): $TEST_ASSISTANT_NUMBER, or the
/// TEST_ASSISTANT_NUMBER line in prototypes/.env (kept out of git; copy
/// prototypes/.env.example to start). Looked for next to this program and in
/// the folders above it, and the same from the current folder.
func testAssistantNumber() -> String {
    let key = "TEST_ASSISTANT_NUMBER"
    if let value = ProcessInfo.processInfo.environment[key], !value.isEmpty { return value }
    let starts = [
        URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent(),
        URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
    ]
    for start in starts {
        var dir = start.standardizedFileURL
        for _ in 0..<5 {
            for candidate in [dir.appendingPathComponent(".env"), dir.appendingPathComponent("prototypes/.env")] {
                if let value = envValue(key, in: candidate) { return value }
            }
            dir = dir.deletingLastPathComponent()
        }
    }
    FileHandle.standardError.write(Data("""
    No test assistant number. Set it in prototypes/.env:
        cp prototypes/.env.example prototypes/.env   (then edit TEST_ASSISTANT_NUMBER)
    or run with TEST_ASSISTANT_NUMBER=+15551234567 in front of the command.

    """.utf8))
    exit(78)
}

/// Reads KEY=value from a .env file (ignores comments and surrounding quotes).
func envValue(_ key: String, in file: URL) -> String? {
    guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
    for line in text.split(whereSeparator: \.isNewline) {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.hasPrefix("#"), let eq = trimmed.firstIndex(of: "=") else { continue }
        guard trimmed[..<eq].trimmingCharacters(in: .whitespaces) == key else { continue }
        let value = trimmed[trimmed.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        return value.isEmpty ? nil : value
    }
    return nil
}
