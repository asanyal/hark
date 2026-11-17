// hark-read — prototype for reading a whole chat thread through Accessibility.
//
// Finds out what Webex, Slack (or any app) exposes to Accessibility:
//   1. the window's element tree: roles, ids and text
//   2. lists and tables: how many rows exist vs. how many are on screen
//      (tells us whether messages scrolled out of view can still be read)
//   3. web areas (Slack): the whole text in one call, via text markers
//   4. the plain text Hark would send, and how long each step took
//
// Usage:
//   swiftc -O prototypes/read-window/read-window.swift -o prototypes/read-window/hark-read
//   ./prototypes/read-window/hark-read --app webex     read Webex's front window (no need to switch)
//   ./prototypes/read-window/hark-read --app slack
//   ./prototypes/read-window/hark-read                 read the app in front, after a 3 s countdown
//
// Prints a summary; the full tree and text go to prototypes/read-window/last-run.txt
// (overwritten each run; it contains your messages, so delete it when done).
// Needs Accessibility for the app you run it from (iTerm2 already has it).

import AppKit
import ApplicationServices

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

let aliases = ["webex": "Cisco-Systems.Spark", "slack": "com.tinyspeck.slackmacgap"]
let outPath = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
    .appendingPathComponent("last-run.txt").path

guard AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary) else {
    fail("Needs Accessibility for this terminal: System Settings → Device Control and Data Access → Accessibility.")
}

// MARK: Pick the app

var app: NSRunningApplication
if let i = CommandLine.arguments.firstIndex(of: "--app"), i + 1 < CommandLine.arguments.count {
    let name = CommandLine.arguments[i + 1].lowercased()
    let id = aliases[name] ?? CommandLine.arguments[i + 1]
    guard let found = NSRunningApplication.runningApplications(withBundleIdentifier: id).first else {
        fail("\(id) isn't running.")
    }
    app = found
} else {
    for n in (1...3).reversed() { print("Switch to the app… \(n)"); sleep(1) }
    guard let front = NSWorkspace.shared.frontmostApplication else { fail("No app in front.") }
    app = front
}
print("App: \(app.localizedName ?? "?") (\(app.bundleIdentifier ?? "?"))")

// MARK: Accessibility helpers

func attr(_ e: AXUIElement, _ name: String) -> AnyObject? {
    var v: AnyObject?
    return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
}
func str(_ e: AXUIElement, _ name: String) -> String? {
    guard let s = attr(e, name) as? String else { return nil }
    let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
    return t.isEmpty ? nil : t
}
func elements(_ e: AXUIElement, _ name: String) -> [AXUIElement] {
    (attr(e, name) as? [AXUIElement]) ?? []
}
func ms(_ d: Duration) -> String { "\(Int(Double(d.components.attoseconds) / 1e15 + Double(d.components.seconds) * 1000)) ms" }

let axApp = AXUIElementCreateApplication(app.processIdentifier)
AXUIElementSetMessagingTimeout(axApp, 2)
// Electron/Chromium apps (Slack) build their tree only when asked.
AXUIElementSetAttributeValue(axApp, "AXManualAccessibility" as CFString, kCFBooleanTrue)
AXUIElementSetAttributeValue(axApp, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
usleep(600_000) // give it a moment to build

guard let window = (attr(axApp, kAXFocusedWindowAttribute) ?? attr(axApp, kAXMainWindowAttribute)).map({ $0 as! AXUIElement })
        ?? elements(axApp, kAXWindowsAttribute).first else { fail("No window found.") }
print("Window: \(str(window, kAXTitleAttribute) ?? "(untitled)")")

// MARK: 1. Walk the tree

var tree: [String] = []
var texts: [String] = []
var collections: [(role: String, rows: Int, visible: Int, el: AXUIElement)] = []
var webAreas: [AXUIElement] = []
var nodeCount = 0
let maxNodes = 30_000

func walk(_ e: AXUIElement, depth: Int) {
    guard nodeCount < maxNodes, depth < 80 else { return }
    nodeCount += 1
    let role = str(e, kAXRoleAttribute) ?? "?"
    let sub = str(e, kAXSubroleAttribute)
    let ident = str(e, kAXIdentifierAttribute)
    let title = str(e, kAXTitleAttribute)
    let desc = str(e, kAXDescriptionAttribute)
    let value = str(e, kAXValueAttribute)

    var line = String(repeating: "  ", count: depth) + role
    if let sub { line += "/\(sub)" }
    if let ident { line += " #\(ident)" }
    for (k, v) in [("title", title), ("desc", desc), ("value", value)] {
        if let v { line += " \(k)=\"\(v.count > 140 ? String(v.prefix(140)) + "…" : v)\"" }
    }
    if ["AXTable", "AXOutline", "AXList", "AXGrid", "AXCollection"].contains(role) || (role == "AXGroup" && sub == "AXList") {
        let rows = elements(e, kAXRowsAttribute).count
        let visible = elements(e, kAXVisibleRowsAttribute).count
        let kids = elements(e, kAXChildrenAttribute).count
        let vkids = elements(e, kAXVisibleChildrenAttribute).count
        line += "  [rows \(rows), visible rows \(visible), children \(kids), visible children \(vkids)]"
        collections.append((role, max(rows, kids), max(visible, vkids), e))
    }
    if role == "AXScrollArea", let bar = attr(e, kAXVerticalScrollBarAttribute), let pos = attr(bar as! AXUIElement, kAXValueAttribute) as? Double {
        line += "  [scrolled \(Int(pos * 100))%]"
    }
    if role == "AXWebArea" { webAreas.append(e) }
    tree.append(line)

    // Text a reader would see: values of text elements, else titles/descriptions.
    for t in [value, title, desc].compactMap({ $0 }) where role != "AXScrollBar" && role != "AXValueIndicator" {
        if texts.last != t { texts.append(t) }
        break
    }
    for child in elements(e, kAXChildrenAttribute) { walk(child, depth: depth + 1) }
}

var t0 = ContinuousClock.now
walk(window, depth: 0)
let walkTime = ContinuousClock.now - t0
print("\n1. Tree: \(nodeCount) elements, \(texts.count) text pieces, \(texts.joined(separator: "\n").count) chars in \(ms(walkTime))\(nodeCount >= maxNodes ? " (stopped at limit)" : "")")

// MARK: 2. Lists and tables: are off-screen rows readable?

print("\n2. Lists and tables (biggest first):")
var rowReport: [String] = []
for c in collections.sorted(by: { $0.rows > $1.rows }).prefix(5) {
    print("   \(c.role): \(c.rows) rows, \(c.visible) on screen")
    // Read the first and last row: if these aren't on screen and still have text,
    // scrolled-away messages are readable.
    let rows = elements(c.el, kAXRowsAttribute).isEmpty ? elements(c.el, kAXChildrenAttribute) : elements(c.el, kAXRowsAttribute)
    for (label, row) in [("first", rows.first), ("last", rows.last)] {
        guard let row else { continue }
        var bits: [String] = []
        func gather(_ e: AXUIElement, _ d: Int) {
            guard d < 12, bits.count < 6 else { return }
            if let v = str(e, kAXValueAttribute) ?? str(e, kAXTitleAttribute) ?? str(e, kAXDescriptionAttribute) { bits.append(v) }
            for k in elements(e, kAXChildrenAttribute) { gather(k, d + 1) }
        }
        gather(row, 0)
        let text = bits.joined(separator: " | ")
        let sample = text.isEmpty ? "(no text)" : String(text.prefix(100))
        print("     \(label) row: \(sample)")
        rowReport.append("\(c.role) \(label) row: \(text)")
    }
}
if collections.isEmpty { print("   none found") }

// MARK: 3. Web areas: everything in one call

var markerText = ""
if webAreas.isEmpty {
    print("\n3. Web areas: none (native app)")
} else {
    print("\n3. Web areas: \(webAreas.count)")
    for (i, web) in webAreas.enumerated() {
        t0 = ContinuousClock.now
        guard let start = attr(web, "AXStartTextMarker"), let end = attr(web, "AXEndTextMarker") else {
            print("   #\(i): no text markers"); continue
        }
        var range: AnyObject?, text: AnyObject?
        AXUIElementCopyParameterizedAttributeValue(web, "AXTextMarkerRangeForUnorderedTextMarkers" as CFString, [start, end] as CFArray, &range)
        if let range {
            AXUIElementCopyParameterizedAttributeValue(web, "AXStringForTextMarkerRange" as CFString, range, &text)
        }
        let s = (text as? String) ?? ""
        print("   #\(i) \"\(str(web, kAXTitleAttribute) ?? "")\": \(s.count) chars in \(ms(ContinuousClock.now - t0))")
        markerText += "\n--- web area #\(i) ---\n" + s
    }
}

// MARK: 4. Write everything out

let report = """
App: \(app.localizedName ?? "?")  Window: \(str(window, kAXTitleAttribute) ?? "")

===== TEXT (what Hark would send) =====
\(texts.joined(separator: "\n"))

===== ROW SAMPLES =====
\(rowReport.joined(separator: "\n"))

===== WEB AREA TEXT (text markers) =====
\(markerText)

===== TREE =====
\(tree.joined(separator: "\n"))
"""
try? report.write(toFile: outPath, atomically: true, encoding: .utf8)
print("\n4. Full tree and text → \(outPath)")
print("\nLast few text pieces:")
for t in texts.suffix(8) { print("   " + (t.count > 100 ? String(t.prefix(100)) + "…" : t)) }
