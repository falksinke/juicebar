import AppKit

/// Draws the milkshake glyph into the current context, in an 18x18 design grid scaled by `s`.
/// The state badge sits bottom-right in a knocked-out circle so it stays readable at menu bar size.
private func drawMilkshake(_ state: Monitor.State, s: CGFloat, origin: NSPoint = .zero) {
    func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: origin.x + x * s, y: origin.y + y * s) }
    let ink = NSColor.black.withAlphaComponent(state == .notMounted ? 0.5 : 1.0)
    ink.setStroke(); ink.setFill()

    // Glass (tapered)
    let glass = NSBezierPath()
    glass.move(to: p(3.6, 1.6)); glass.line(to: p(12.4, 1.6))
    glass.line(to: p(13.6, 9.8)); glass.line(to: p(2.4, 9.8)); glass.close()
    glass.lineWidth = 1.3 * s; glass.lineJoinStyle = .round
    glass.stroke()

    // Shake level
    let level = NSBezierPath()
    level.move(to: p(4.0, 2.2)); level.line(to: p(12.0, 2.2))
    level.line(to: p(12.6, 6.8)); level.line(to: p(3.4, 6.8)); level.close()
    level.fill()

    // Whipped cream dome
    let dome = NSBezierPath()
    dome.move(to: p(2.1, 10.0))
    dome.curve(to: p(13.9, 10.0), controlPoint1: p(2.4, 14.4), controlPoint2: p(13.6, 14.4))
    dome.close()
    dome.fill()

    // Straw
    let straw = NSBezierPath()
    straw.move(to: p(9.2, 12.0)); straw.line(to: p(11.6, 17.0))
    straw.lineWidth = 1.4 * s; straw.lineCapStyle = .round
    straw.stroke()

    // Badge, bottom-right
    let cx: CGFloat = 14.0, cy: CGFloat = 4.4
    func badgeDisc() {
        // knock out a ring around the badge, then fill it
        NSGraphicsContext.current?.compositingOperation = .clear
        NSBezierPath(ovalIn: NSRect(x: origin.x + (cx - 5.0) * s, y: origin.y + (cy - 5.0) * s, width: 10 * s, height: 10 * s)).fill()
        NSGraphicsContext.current?.compositingOperation = .sourceOver
        NSColor.black.setFill()
        NSBezierPath(ovalIn: NSRect(x: origin.x + (cx - 4.0) * s, y: origin.y + (cy - 4.0) * s, width: 8 * s, height: 8 * s)).fill()
        NSGraphicsContext.current?.compositingOperation = .clear
    }
    func endBadge() { NSGraphicsContext.current?.compositingOperation = .sourceOver }

    switch state {
    case .uploading, .downloading:
        badgeDisc()
        let up = state == .uploading
        let dir: CGFloat = up ? 1 : -1
        let shaft = NSBezierPath()
        shaft.move(to: p(cx, cy - 2.4 * dir)); shaft.line(to: p(cx, cy + 1.2 * dir))
        shaft.lineWidth = 1.3 * s; shaft.lineCapStyle = .round
        shaft.stroke()
        let head = NSBezierPath()
        head.move(to: p(cx - 2.2, cy + 0.4 * dir)); head.line(to: p(cx + 2.2, cy + 0.4 * dir))
        head.line(to: p(cx, cy + 2.7 * dir)); head.close()
        head.fill()
        endBadge()
    case .error:
        badgeDisc()
        NSBezierPath(roundedRect: NSRect(x: origin.x + (cx - 0.65) * s, y: origin.y + (cy - 0.6) * s, width: 1.3 * s, height: 3.2 * s),
                     xRadius: 0.6 * s, yRadius: 0.6 * s).fill()
        NSBezierPath(ovalIn: NSRect(x: origin.x + (cx - 0.75) * s, y: origin.y + (cy - 2.7) * s, width: 1.5 * s, height: 1.5 * s)).fill()
        endBadge()
    case .notMounted:
        // knocked-out slash
        NSGraphicsContext.current?.compositingOperation = .clear
        let gap = NSBezierPath()
        gap.move(to: p(1.0, 0.5)); gap.line(to: p(17.0, 16.5))
        gap.lineWidth = 3.4 * s; gap.lineCapStyle = .round
        gap.stroke()
        NSGraphicsContext.current?.compositingOperation = .sourceOver
        NSColor.black.setStroke()
        let slash = NSBezierPath()
        slash.move(to: p(1.0, 0.5)); slash.line(to: p(17.0, 16.5))
        slash.lineWidth = 1.4 * s; slash.lineCapStyle = .round
        slash.stroke()
    case .idle:
        break
    }
}

/// Square glyph, used inside the app.
func milkshakeImage(_ state: Monitor.State, size: CGFloat = 18) -> NSImage {
    let img = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
        drawMilkshake(state, s: rect.width / 18.0)
        return true
    }
    img.isTemplate = true
    return img
}

/// Menu bar image: glyph plus optional short status text (e.g. "42%"), as one template image.
func menuBarImage(_ state: Monitor.State, text: String?) -> NSImage {
    let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
    let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black]
    let textSize = text.map { ($0 as NSString).size(withAttributes: attrs) } ?? .zero
    // Percentages get a fixed slot as wide as "100%", so the icon doesn't shift as the number changes.
    let slot = text?.hasSuffix("%") == true
        ? max(textSize.width, ("100%" as NSString).size(withAttributes: attrs).width)
        : textSize.width
    let width = (18 + (text == nil ? 0 : slot + 3)).rounded(.up)
    let img = NSImage(size: NSSize(width: width, height: 18), flipped: false) { _ in
        drawMilkshake(state, s: 1)
        if let text {
            (text as NSString).draw(at: NSPoint(x: 21, y: (18 - textSize.height) / 2), withAttributes: attrs)
        }
        return true
    }
    img.isTemplate = true
    return img
}
