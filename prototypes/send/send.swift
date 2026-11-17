// instinct-send — send a text to Instinct over iMessage via Messages.app.
//
// Usage:
//   swift prototypes/send/send.swift "hello"          (run as a script)
//   ./prototypes/send/instinct-send hello there      (compiled; args are joined with spaces)
//
// Sends to TEST_ASSISTANT_NUMBER, from prototypes/.env or the environment.
//
// The message text and handle are passed to AppleScript as *parameters* of a
// handler, never spliced into the script source, so quotes, backslashes or
// anything else in (eventually dictated) text can't break or inject into it.

import Carbon
import Foundation

let instinctHandle = testAssistantNumber()

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}

let args = CommandLine.arguments.dropFirst()
guard !args.isEmpty else { fail("usage: instinct-send <message>", code: 64) }
let text = args.joined(separator: " ")

let source = """
on send_to_instinct(theText, theHandle)
    tell application "Messages"
        set svc to 1st account whose service type = iMessage
        send theText to participant theHandle of svc
    end tell
end send_to_instinct
"""

guard let script = NSAppleScript(source: source) else { fail("Could not create AppleScript") }

var compileError: NSDictionary?
guard script.compileAndReturnError(&compileError) else {
    fail("AppleScript compile error: \(compileError ?? [:])")
}

// Build a "call handler send_to_instinct(text, handle)" Apple event.
let params = NSAppleEventDescriptor.list()
params.insert(NSAppleEventDescriptor(string: text), at: 1)
params.insert(NSAppleEventDescriptor(string: instinctHandle), at: 2)

let event = NSAppleEventDescriptor(
    eventClass: AEEventClass(kASAppleScriptSuite),
    eventID: AEEventID(kASSubroutineEvent),
    targetDescriptor: .currentProcess(),
    returnID: AEReturnID(kAutoGenerateReturnID),
    transactionID: AETransactionID(kAnyTransactionID)
)
// Handler names must be lowercase here.
event.setParam(NSAppleEventDescriptor(string: "send_to_instinct"), forKeyword: AEKeyword(keyASSubroutineName))
event.setParam(params, forKeyword: AEKeyword(keyDirectObject))

var runError: NSDictionary?
script.executeAppleEvent(event, error: &runError)

if let runError {
    let number = runError[NSAppleScript.errorNumber] as? Int ?? 0
    let message = runError[NSAppleScript.errorMessage] as? String ?? "\(runError)"
    switch number {
    case -1743:
        fail("""
        Not allowed to control Messages (error -1743).
        Open System Settings → Privacy & Security → Automation, find the app you ran
        this from (Terminal, iTerm, Claude…), enable "Messages" under it, and retry.
        """)
    case -1728:
        fail("""
        Messages couldn't find participant \(instinctHandle) (error -1728).
        Make sure Messages is signed in to iMessage and you've chatted with this number at least once.
        """)
    default:
        fail("Send failed (\(number)): \(message)")
    }
}

print("Sent to Instinct (\(instinctHandle)): \(text)")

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
