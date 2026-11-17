import AppKit

/// Hark's "h" mark as a menu bar template image, so macOS tints it for the
/// light/dark menu bar. (The app icon comes from Resources/h@1x.png; this is
/// the same shape, drawn in code, because menu bar icons must be monochrome.)
///
/// Geometry from h@1x.png (1024 px, y down): stem x 320–432, y 232–630; arch
/// centred (512, 600), outer r 192, inner r 80; right leg x 592–704 down to
/// y 792; dot centred (376, 736), r 56.
@MainActor
enum MenuBarIcon {
    /// `spokenResponses` off → the dot (Hark's voice) is faint.
    static func image(spokenResponses: Bool) -> NSImage {
        let bounds = NSRect(x: 320, y: 232, width: 384, height: 560)
        let height: CGFloat = 16
        let scale = height / bounds.height
        let size = NSSize(width: ceil(bounds.width * scale), height: height)

        let image = NSImage(size: size, flipped: true) { _ in
            let transform = NSAffineTransform()
            transform.scale(by: scale)
            transform.translateX(by: -bounds.minX, yBy: -bounds.minY)
            transform.concat()
            NSColor.black.setFill()

            // Stem and right leg.
            NSRect(x: 320, y: 232, width: 112, height: 398).fill()
            NSRect(x: 592, y: 600, width: 112, height: 192).fill()

            // Arch: the ring between the two circles, top half, right of the stem.
            NSGraphicsContext.saveGraphicsState()
            NSRect(x: 432, y: 0, width: 272, height: 600).clip()
            let center = NSPoint(x: 512, y: 600)
            let ring = NSBezierPath(ovalIn: NSRect(x: center.x - 192, y: center.y - 192, width: 384, height: 384))
            ring.append(NSBezierPath(ovalIn: NSRect(x: center.x - 80, y: center.y - 80, width: 160, height: 160)))
            ring.windingRule = .evenOdd
            ring.fill()
            NSGraphicsContext.restoreGraphicsState()

            // The dot.
            NSColor.black.withAlphaComponent(spokenResponses ? 1 : 0.3).setFill()
            NSBezierPath(ovalIn: NSRect(x: 376 - 56, y: 736 - 56, width: 112, height: 112)).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = spokenResponses ? "Hark (spoken responses on)" : "Hark"
        return image
    }
}
