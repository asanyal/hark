import Carbon
import CoreGraphics
import Foundation

/// Detects clean taps of the Right Option key, system-wide.
///
/// A modifier key on its own can't be registered as a Carbon hotkey, so this
/// uses a listen-only CGEvent tap on modifier changes. That needs the Input
/// Monitoring permission. Listen-only means events are observed, never
/// blocked or changed, so Right Option keeps working normally everywhere.
///
/// A "tap" is Right Option going down and up within `maxTapDuration`, with no
/// other key or modifier involved, so typing Option-characters (⌥E etc.) with
/// Right Option never counts.
@MainActor
final class RightOptionMonitor {
    /// Called for every clean tap. `isDouble` is true when it completes a double tap.
    var onTap: ((_ isDouble: Bool) -> Void)?

    static let maxTapDuration: TimeInterval = 0.35
    static let doubleTapWindow: TimeInterval = 0.45

    /// NX_DEVICERALTKEYMASK from IOLLEvent.h: set while the *right* Option key is down.
    private static let deviceRightAltMask: UInt64 = 0x40

    private var tap: CFMachPort?
    private var downAt: TimeInterval?
    private var lastTapAt: TimeInterval?

    /// Input Monitoring permission state, without prompting.
    static var hasPermission: Bool { CGPreflightListenEventAccess() }

    /// Shows the system Input Monitoring prompt (once) and adds the app to the list in Settings.
    static func requestPermission() { CGRequestListenEventAccess() }

    /// Returns false if the tap can't be created (no Input Monitoring permission yet).
    func start() -> Bool {
        if tap != nil { return true }
        let mask = CGEventMask(1 << CGEventType.flagsChanged.rawValue) | CGEventMask(1 << CGEventType.keyDown.rawValue)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon in
                if let refcon {
                    let monitor = Unmanaged<RightOptionMonitor>.fromOpaque(refcon).takeUnretainedValue()
                    // The tap's run loop source is on the main run loop.
                    MainActor.assumeIsolated { monitor.handle(type: type, event: event) }
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }

        self.tap = tap
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    private func handle(type: CGEventType, event: CGEvent) {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            Log.app.notice("Event tap was disabled by the system; re-enabling")
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }

        case .keyDown:
            // Another key while Right Option is held (e.g. ⌥E) → not a tap.
            reset()

        case .flagsChanged:
            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            guard keyCode == Int64(kVK_RightOption) else {
                reset() // some other modifier changed
                return
            }
            let now = ProcessInfo.processInfo.systemUptime
            let rightOptionDown = event.flags.rawValue & Self.deviceRightAltMask != 0
            if rightOptionDown {
                let otherModifiers: CGEventFlags = [.maskShift, .maskControl, .maskCommand]
                downAt = event.flags.isDisjoint(with: otherModifiers) ? now : nil
            } else if let start = downAt {
                downAt = nil
                guard now - start <= Self.maxTapDuration else {
                    lastTapAt = nil // a hold, not a tap
                    return
                }
                let isDouble = lastTapAt.map { now - $0 <= Self.doubleTapWindow } ?? false
                lastTapAt = isDouble ? nil : now // a third tap starts a fresh sequence
                Log.app.debug("Right Option tap (double: \(isDouble, privacy: .public))")
                onTap?(isDouble)
            }

        default:
            break
        }
    }

    private func reset() {
        downAt = nil
        lastTapAt = nil
    }
}
