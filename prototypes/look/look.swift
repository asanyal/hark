// hark-look — prototype for "Look at this": capture what you're looking at.
//
// Captures four things from the app in front:
//   1. a screenshot of its front window, with a ring drawn where the pointer is
//   2. the selected text
//   3. the page URL and title (Safari, Chrome, Arc, Brave, Edge)
//   4. the pointer position, and the on-screen element under it
//
// Usage:
//   swiftc -O prototypes/look/look.swift -o prototypes/look/hark-look
//   ./prototypes/look/hark-look                               capture and print (after a 3 s countdown)
//   ./prototypes/look/hark-look --send +15551234567 "what's this?"
//                                                             also send text + screenshot over iMessage
//
// The countdown gives you time to switch to the app, select text and point.
// Permissions go to whatever app you run this from (Terminal, iTerm, …):
//   Screen Recording (screenshot), Accessibility (selected text, element under
//   pointer), Automation → your browser (URL), Automation → Messages (--send).

import AppKit
import ApplicationServices
import Carbon
import ScreenCaptureKit
import UniformTypeIdentifiers

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}

// MARK: - Arguments

var args = Array(CommandLine.arguments.dropFirst())
var sendHandle: String?
var sendText = ""
if args.first == "--send" {
    guard args.count >= 3 else { fail("usage: hark-look [--send <handle> <message>]", code: 64) }
    sendHandle = args[1]
    sendText = args.dropFirst(2).joined(separator: " ")
    args.removeAll()
}
guard args.isEmpty else { fail("usage: hark-look [--send <handle> <message>]", code: 64) }

for i in (1...3).reversed() {
    print("Capturing in \(i)…  (switch to the app, select text, point)")
    try? await Task.sleep(for: .seconds(1))
}

// MARK: - Front app

guard let app = NSWorkspace.shared.frontmostApplication else { fail("No frontmost app") }
let appName = app.localizedName ?? "?"
let bundleID = app.bundleIdentifier ?? ""
let pid = app.processIdentifier

// MARK: - Pointer (global coordinates, top-left origin, in points)

let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
let cocoaPointer = NSEvent.mouseLocation // bottom-left origin
let pointer = CGPoint(x: cocoaPointer.x, y: primaryHeight - cocoaPointer.y)

// MARK: - Accessibility: selected text, element under pointer

let axTrusted = AXIsProcessTrusted()

func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
    var value: AnyObject?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}

func string(_ element: AXUIElement, _ name: String) -> String? {
    (attribute(element, name) as? String).flatMap { $0.isEmpty ? nil : $0 }
}

var selectedText: String?
var underPointer: String?
if axTrusted {
    let appElement = AXUIElementCreateApplication(pid)
    // Electron apps (Slack, VS Code, …) only expose their text once asked to.
    AXUIElementSetAttributeValue(appElement, "AXManualAccessibility" as CFString, kCFBooleanTrue)

    if let focused = attribute(appElement, kAXFocusedUIElementAttribute) {
        selectedText = string(focused as! AXUIElement, kAXSelectedTextAttribute)
    }

    var element: AXUIElement?
    if AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(pointer.x), Float(pointer.y), &element) == .success,
       let element {
        let role = string(element, kAXRoleDescriptionAttribute) ?? string(element, kAXRoleAttribute) ?? "element"
        let label = string(element, kAXTitleAttribute)
            ?? string(element, kAXDescriptionAttribute)
            ?? (attribute(element, kAXValueAttribute) as? String)
                .flatMap { $0.isEmpty ? nil : $0 }
                .map { $0.count > 200 ? String($0.prefix(200)) + "…" : $0 }
        underPointer = label.map { "\(role): \"\($0)\"" } ?? role
    }
}

// MARK: - Browser URL (AppleScript; Automation permission per browser)

let chromeFamily = ["com.google.Chrome", "com.brave.Browser", "com.microsoft.edgemac", "company.thebrowser.Browser"]
var pageURL: String?
var pageTitle: String?
var urlError: String?
if bundleID == "com.apple.Safari" || chromeFamily.contains(bundleID) {
    let target = bundleID == "com.apple.Safari"
        ? "tell application id \"\(bundleID)\" to return {URL, name} of front document"
        : "tell application id \"\(bundleID)\" to return {URL, title} of active tab of front window"
    var error: NSDictionary?
    let result = NSAppleScript(source: target)?.executeAndReturnError(&error)
    if let result, result.numberOfItems == 2 {
        pageURL = result.atIndex(1)?.stringValue
        pageTitle = result.atIndex(2)?.stringValue
    } else if let error {
        urlError = "\(error[NSAppleScript.errorNumber] ?? "?"): \(error[NSAppleScript.errorMessage] ?? "")"
    }
}

// MARK: - Screenshot of the front window, with the pointer marked

/// The app's frontmost normal window. CGWindowList is ordered front to back.
func frontWindowID() -> CGWindowID? {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    return list.first {
        ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && ($0[kCGWindowLayer as String] as? Int) == 0
    }?[kCGWindowNumber as String] as? CGWindowID
}

func capture() async throws -> (CGImage, CGRect)? {
    guard let windowID = frontWindowID() else { return nil }
    let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
    guard let window = content.windows.first(where: { $0.windowID == windowID }) else { return nil }
    let filter = SCContentFilter(desktopIndependentWindow: window)
    let config = SCStreamConfiguration()
    let scale = CGFloat(filter.pointPixelScale)
    config.width = Int(filter.contentRect.width * scale)
    config.height = Int(filter.contentRect.height * scale)
    config.showsCursor = false // we draw our own, more visible marker
    let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    return (image, window.frame)
}

/// Draws a ring at the pointer (if it's over the window) and caps the long edge.
func annotate(_ image: CGImage, windowFrame: CGRect) -> CGImage {
    let maxEdge: CGFloat = 2560
    let scale = min(1, maxEdge / CGFloat(max(image.width, image.height)))
    let width = Int(CGFloat(image.width) * scale), height = Int(CGFloat(image.height) * scale)
    guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
    ctx.interpolationQuality = .high
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

    if windowFrame.contains(pointer) {
        let px = CGFloat(width) / windowFrame.width // pixels per point
        let x = (pointer.x - windowFrame.minX) * px
        let y = CGFloat(height) - (pointer.y - windowFrame.minY) * px // CGContext is bottom-up
        let r = 22 * px
        ctx.setStrokeColor(CGColor(red: 1, green: 0.318, blue: 0.129, alpha: 0.95)) // Hark orange
        ctx.setLineWidth(4 * px)
        ctx.strokeEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
        ctx.setFillColor(CGColor(red: 1, green: 0.318, blue: 0.129, alpha: 0.95))
        ctx.fillEllipse(in: CGRect(x: x - 3 * px, y: y - 3 * px, width: 6 * px, height: 6 * px))
    }
    return ctx.makeImage() ?? image
}

/// Saved under ~/Pictures: Messages can't always attach files from /tmp.
func save(_ image: CGImage) -> URL? {
    let dir = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Pictures/Hark")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
    let url = dir.appending(path: "look-\(stamp).png")
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(dest, image, nil)
    return CGImageDestinationFinalize(dest) ? url : nil
}

var screenshotURL: URL?
var screenshotNote: String?
var pointerInWindow = false
if !CGPreflightScreenCaptureAccess() {
    CGRequestScreenCaptureAccess()
    screenshotNote = "no Screen Recording permission (allow it, then re-run)"
} else {
    do {
        if let (image, frame) = try await capture() {
            pointerInWindow = frame.contains(pointer)
            screenshotURL = save(annotate(image, windowFrame: frame))
            if screenshotURL == nil { screenshotNote = "couldn't save the PNG" }
        } else {
            screenshotNote = "no window found for \(appName)"
        }
    } catch {
        screenshotNote = "capture failed: \(error.localizedDescription)"
    }
}

// MARK: - Report

func show(_ label: String, _ value: String?) {
    print(label.padding(toLength: 16, withPad: " ", startingAt: 0) + (value ?? "—"))
}
print("")
show("App", "\(appName) (\(bundleID))")
show("Screenshot", screenshotURL?.path ?? screenshotNote)
show("Selected text", axTrusted ? selectedText.map { "\"\($0)\"" } : "no Accessibility permission")
show("URL", pageURL ?? urlError.map { "error \($0)" } ?? (chromeFamily.contains(bundleID) || bundleID == "com.apple.Safari" ? nil : "not a browser"))
show("Page title", pageTitle)
show("Pointer", "(\(Int(pointer.x)), \(Int(pointer.y)))" + (screenshotURL == nil ? "" : pointerInWindow ? ", ringed in screenshot" : ", outside the window"))
show("Under pointer", axTrusted ? underPointer : "no Accessibility permission")
if !axTrusted {
    print("\nFor Accessibility, add the app you ran this from in System Settings → Privacy & Security → Accessibility.")
}

// MARK: - Send (text first, then the screenshot)

guard let handle = sendHandle else { exit(0) }

var context = ["Looking at: \(appName)" + (pageTitle.map { " — \($0)" } ?? "")]
if let pageURL { context.append("URL: \(pageURL)") }
if let selectedText { context.append("Selected text: \"\(selectedText)\"") }
if let underPointer { context.append("Pointing at: \(underPointer)" + (pointerInWindow ? " (orange ring in the screenshot)" : "")) }
let message = sendText + "\n\n" + context.joined(separator: "\n")

let source = """
on send_look(theText, theHandle, thePath)
    tell application "Messages"
        set svc to 1st account whose service type = iMessage
        set who to participant theHandle of svc
        send theText to who
        if thePath is not "" then send (POSIX file thePath) to who
    end tell
end send_look
"""
guard let script = NSAppleScript(source: source) else { fail("Could not create AppleScript") }
let params = NSAppleEventDescriptor.list()
params.insert(NSAppleEventDescriptor(string: message), at: 1)
params.insert(NSAppleEventDescriptor(string: handle), at: 2)
params.insert(NSAppleEventDescriptor(string: screenshotURL?.path ?? ""), at: 3)
let event = NSAppleEventDescriptor(
    eventClass: AEEventClass(kASAppleScriptSuite), eventID: AEEventID(kASSubroutineEvent),
    targetDescriptor: .currentProcess(), returnID: AEReturnID(kAutoGenerateReturnID),
    transactionID: AETransactionID(kAnyTransactionID))
event.setParam(NSAppleEventDescriptor(string: "send_look"), forKeyword: AEKeyword(keyASSubroutineName))
event.setParam(params, forKeyword: AEKeyword(keyDirectObject))

var runError: NSDictionary?
script.executeAppleEvent(event, error: &runError)
if let runError {
    fail("Send failed (\(runError[NSAppleScript.errorNumber] ?? "?")): \(runError[NSAppleScript.errorMessage] ?? "")")
}
print("\nSent to \(handle):\n\(message)" + (screenshotURL == nil ? "\n(no screenshot)" : "\n+ screenshot"))
