import AppKit
import ApplicationServices
import ScreenCaptureKit
import UniformTypeIdentifiers

/// "Look at this": what you're looking at when you start talking. Captured
/// into memory and only sent if your request is about the screen (see
/// ScreenIntent); the screenshot touches disk only briefly, in Messages' own
/// folder, while it uploads (MessageSender.sendImage).
///   - a screenshot of the front window, with a ring where the pointer is
///   - the selected text
///   - the page URL and title (Safari, Chrome, Arc, Brave, Edge)
///   - the element under the pointer ("button: Save")
/// Proven in prototypes/look.
struct ScreenContext {
    var appName: String
    var screenshotPNG: Data?
    var selectedText: String?
    var pageURL: String?
    var pageTitle: String?
    var underPointer: String?
    var pointerInWindow = false

    /// The lines added under your message, e.g. "Looking at: Slack".
    var summary: String {
        var lines = ["Looking at: \(appName)" + (pageTitle.map { " — \($0)" } ?? "")]
        if let pageURL { lines.append("URL: \(pageURL)") }
        if let selectedText { lines.append("Selected text: \"\(selectedText)\"") }
        if let underPointer {
            lines.append("Pointing at: \(underPointer)" + (pointerInWindow && screenshotPNG != nil ? " (orange ring in the screenshot)" : ""))
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Permissions

    /// Screenshot needs Screen Recording.
    static var canCaptureScreen: Bool { CGPreflightScreenCaptureAccess() }
    /// Selected text and the element under the pointer need Accessibility.
    static var hasAccessibility: Bool { AXIsProcessTrusted() }

    /// Shows macOS's prompts (once each; after that, System Settings).
    static func requestPermissions() {
        if !canCaptureScreen { CGRequestScreenCaptureAccess() }
        if !hasAccessibility {
            AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary)
        }
    }

    // MARK: - Capture

    /// Nil when Hark itself is in front (e.g. Preferences): nothing to look at.
    @MainActor
    static func capture() async -> ScreenContext? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        let pid = app.processIdentifier
        let bundleID = app.bundleIdentifier ?? ""
        let pointer = currentPointer()
        var context = ScreenContext(appName: app.localizedName ?? "an app")

        if hasAccessibility {
            context.selectedText = selectedText(pid: pid)
            context.underPointer = element(at: pointer)
        }
        (context.pageURL, context.pageTitle) = browserPage(bundleID: bundleID)

        if canCaptureScreen {
            do {
                if let (image, frame) = try await windowImage(pid: pid) {
                    context.pointerInWindow = frame.contains(pointer)
                    context.screenshotPNG = png(annotate(image, windowFrame: frame, pointer: pointer))
                }
            } catch {
                Log.app.error("Screenshot failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        Log.app.info("Captured \(context.appName, privacy: .public): screenshot \(context.screenshotPNG?.count ?? 0, privacy: .public) bytes, selection \(context.selectedText?.count ?? 0, privacy: .public) chars, URL \(context.pageURL != nil, privacy: .public)")
        return context
    }

    /// Global coordinates, top-left origin, in points.
    private static func currentPointer() -> CGPoint {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let p = NSEvent.mouseLocation // bottom-left origin
        return CGPoint(x: p.x, y: primaryHeight - p.y)
    }

    // MARK: Accessibility

    private static func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
        var value: AnyObject?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static func string(_ element: AXUIElement, _ name: String) -> String? {
        (attribute(element, name) as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    private static func selectedText(pid: pid_t) -> String? {
        let app = AXUIElementCreateApplication(pid)
        // Electron apps (Slack, VS Code, …) only expose their text once asked to.
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        guard let focused = attribute(app, kAXFocusedUIElementAttribute) else { return nil }
        return string(focused as! AXUIElement, kAXSelectedTextAttribute)
    }

    private static func element(at point: CGPoint) -> String? {
        var element: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &element) == .success,
              let element else { return nil }
        let role = string(element, kAXRoleDescriptionAttribute) ?? string(element, kAXRoleAttribute) ?? "element"
        let label = string(element, kAXTitleAttribute)
            ?? string(element, kAXDescriptionAttribute)
            ?? (attribute(element, kAXValueAttribute) as? String)
                .flatMap { $0.isEmpty ? nil : $0 }
                .map { $0.count > 200 ? String($0.prefix(200)) + "…" : $0 }
        return label.map { "\(role): \"\($0)\"" } ?? role
    }

    // MARK: Browser

    private static let chromeFamily: Set = ["com.google.Chrome", "com.brave.Browser", "com.microsoft.edgemac", "company.thebrowser.Browser"]

    /// Asks the browser (Automation permission, prompted once per browser).
    @MainActor
    private static func browserPage(bundleID: String) -> (String?, String?) {
        let source: String
        if bundleID == "com.apple.Safari" {
            source = "tell application id \"com.apple.Safari\" to return {URL, name} of front document"
        } else if chromeFamily.contains(bundleID) {
            source = "tell application id \"\(bundleID)\" to return {URL, title} of active tab of front window"
        } else {
            return (nil, nil)
        }
        var error: NSDictionary?
        guard let result = NSAppleScript(source: source)?.executeAndReturnError(&error), result.numberOfItems == 2 else {
            if let error { Log.app.error("Browser URL failed: \(error, privacy: .public)") }
            return (nil, nil)
        }
        return (result.atIndex(1)?.stringValue, result.atIndex(2)?.stringValue)
    }

    // MARK: Screenshot

    /// The app's frontmost normal window (CGWindowList is ordered front to back).
    private static func frontWindowID(pid: pid_t) -> CGWindowID? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.first {
            ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && ($0[kCGWindowLayer as String] as? Int) == 0
        }?[kCGWindowNumber as String] as? CGWindowID
    }

    private static func windowImage(pid: pid_t) async throws -> (CGImage, CGRect)? {
        guard let windowID = frontWindowID(pid: pid) else { return nil }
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

    /// Rings the pointer (if it's over the window) and caps the long edge.
    private static func annotate(_ image: CGImage, windowFrame: CGRect, pointer: CGPoint) -> CGImage {
        let scale = min(1, 2560 / CGFloat(max(image.width, image.height)))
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
            let orange = CGColor(red: 1, green: 0.318, blue: 0.129, alpha: 0.95) // Hark orange
            ctx.setStrokeColor(orange)
            ctx.setLineWidth(4 * px)
            ctx.strokeEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
            ctx.setFillColor(orange)
            ctx.fillEllipse(in: CGRect(x: x - 3 * px, y: y - 3 * px, width: 6 * px, height: 6 * px))
        }
        return ctx.makeImage() ?? image
    }

    private static func png(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }
}
