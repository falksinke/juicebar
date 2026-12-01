import SwiftUI
import AppKit

/// Draws the milkshake glyph into the current context, in an 18x18 design grid scaled by `s`.
/// The state badge sits bottom-right in a knocked-out circle so it stays readable at menu bar size.
private func drawMilkshake(_ state: Monitor.State, s: CGFloat, origin: NSPoint = .zero, fill: CGFloat? = nil, phase: CGFloat = 0) {
    func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: origin.x + x * s, y: origin.y + y * s) }
    let ink = NSColor.black.withAlphaComponent(state == .notMounted && fill == nil ? 0.5 : 1.0)
    ink.setStroke(); ink.setFill()

    // Glass (tapered)
    let glass = NSBezierPath()
    glass.move(to: p(3.6, 1.6)); glass.line(to: p(12.4, 1.6))
    glass.line(to: p(13.6, 9.8)); glass.line(to: p(2.4, 9.8)); glass.close()
    glass.lineWidth = 1.3 * s; glass.lineJoinStyle = .round
    glass.stroke()

    // Shake level
    let level = NSBezierPath()
    if let fill {
        // Mounting: the shake pours in from the bottom with a small wave on top.
        let top = 2.2 + 4.6 * max(0, min(1, fill))
        let lx = 4.0 - 0.6 * (top - 2.2) / 4.6, rx = 12.0 + 0.6 * (top - 2.2) / 4.6
        let w = 0.5 * sin(phase)
        level.move(to: p(4.0, 2.2)); level.line(to: p(12.0, 2.2)); level.line(to: p(rx, top - w))
        level.curve(to: p(lx, top + w), controlPoint1: p((lx + rx) / 2 + 2, top - w - 0.9), controlPoint2: p((lx + rx) / 2 - 2, top + w + 0.9))
        level.close()
        if fill > 0.02 { level.fill() }
    } else {
        level.move(to: p(4.0, 2.2)); level.line(to: p(12.0, 2.2))
        level.line(to: p(12.6, 6.8)); level.line(to: p(3.4, 6.8)); level.close()
        level.fill()
    }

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

    // While mounting the glyph is just the pouring shake, without a badge.
    if fill != nil { return }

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

/// ImageRenderer can paint a CGImage without asking WindowServer to snapshot an NSImage.
func previewMilkshake(_ state: Monitor.State, size: CGFloat) -> CGImage? {
    let pixels = Int((size * 2).rounded(.up))
    guard let bitmap = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                                 bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: false)
    drawMilkshake(state, s: CGFloat(pixels) / 18)
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.makeImage()
}

@MainActor
final class MenuBarStatus: ObservableObject {
    private struct Key: Hashable {
        let state: Monitor.State
        let text: String?
        let frame: Int?   // mounting animation frame, nil otherwise
    }

    /// Frames in one pour: fills up over most of the loop, holds full briefly, then starts again.
    nonisolated static let frames = 24

    @Published private var key = Key(state: .notMounted, text: "Off", frame: nil)
    private var images: [Key: NSImage] = [:]
    private var state = Monitor.State.notMounted, text: String? = "Off"
    private var timer: Timer?
    private var frame = 0

    func update(_ state: Monitor.State, text: String?, mounting: Bool = false) {
        self.state = state; self.text = text
        if mounting && !Motion.reduce {
            if timer == nil {
                frame = 0
                timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
                    Task { @MainActor in self.tick() }
                }
            }
        } else {
            timer?.invalidate(); timer = nil
        }
        publish()
    }

    private func tick() { frame = (frame + 1) % Self.frames; publish() }

    private func publish() {
        let next = Key(state: timer == nil ? state : .idle, text: timer == nil ? text : nil, frame: timer == nil ? nil : frame)
        if key != next { key = next }
    }

    var image: NSImage {
        if let image = images[key] { return image }
        let image = key.frame.map(mountingImage) ?? menuBarImage(key.state, text: key.text)
        images[key] = image
        return image
    }
}

/// One frame of the mounting animation: the shake pours in and sloshes.
func mountingImage(_ frame: Int) -> NSImage {
    let n = CGFloat(MenuBarStatus.frames)
    let t = CGFloat(frame) / n
    let fill = min(1, t / 0.8)                       // fill over 80% of the loop, then hold
    let eased = 1 - (1 - fill) * (1 - fill)          // ease out, like liquid settling
    let img = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
        drawMilkshake(.idle, s: 1, fill: eased, phase: t * 2 * .pi * 3)
        return true
    }
    img.isTemplate = true
    return img
}

struct MenuBarLabel: View {
    @ObservedObject var status: MenuBarStatus
    var body: some View { Image(nsImage: status.image) }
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

// MARK: - App icon

/// Full-colour app icon in the macOS shape: a rounded square on a strawberry gradient with the
/// milkshake in cream and pink. `px` is the canvas size; the tile leaves Apple's standard margin.
func drawAppIcon(px: CGFloat) {
    let u = px / 1024
    let tile = NSRect(x: 100 * u, y: 100 * u, width: 824 * u, height: 824 * u)
    let shape = NSBezierPath(roundedRect: tile, xRadius: 185 * u, yRadius: 185 * u)

    // soft drop shadow under the tile
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.28)
    shadow.shadowBlurRadius = 22 * u; shadow.shadowOffset = NSSize(width: 0, height: -10 * u)
    shadow.set()
    NSColor(red: 0.96, green: 0.42, blue: 0.53, alpha: 1).setFill(); shape.fill()
    NSGraphicsContext.restoreGraphicsState()

    NSGraphicsContext.saveGraphicsState()
    shape.addClip()
    NSGradient(colors: [NSColor(red: 1.00, green: 0.62, blue: 0.66, alpha: 1),
                        NSColor(red: 0.93, green: 0.33, blue: 0.47, alpha: 1)])?.draw(in: tile, angle: -90)
    // a gentle highlight at the top
    NSGradient(colors: [NSColor.white.withAlphaComponent(0.22), NSColor.white.withAlphaComponent(0)])?
        .draw(in: NSRect(x: tile.minX, y: tile.midY, width: tile.width, height: tile.height / 2), angle: -90)
    NSGraphicsContext.restoreGraphicsState()

    // Milkshake in the 18-unit design grid, centred on the tile.
    let s = 34 * u
    let o = NSPoint(x: 512 * u - 8 * s, y: 512 * u - 9.3 * s)
    func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: o.x + x * s, y: o.y + y * s) }
    let cream = NSColor(red: 1.0, green: 0.97, blue: 0.92, alpha: 1)
    let berry = NSColor(red: 0.78, green: 0.16, blue: 0.33, alpha: 1)

    // glass: frosted fill, cream outline
    let glass = NSBezierPath()
    glass.move(to: p(3.6, 1.6)); glass.line(to: p(12.4, 1.6))
    glass.line(to: p(13.6, 9.8)); glass.line(to: p(2.4, 9.8)); glass.close()
    glass.lineJoinStyle = .round
    NSColor.white.withAlphaComponent(0.22).setFill(); glass.fill()

    // shake
    let level = NSBezierPath()
    level.move(to: p(4.0, 2.2)); level.line(to: p(12.0, 2.2))
    level.line(to: p(12.8, 7.6)); level.line(to: p(3.2, 7.6)); level.close()
    NSGradient(colors: [NSColor(red: 1.0, green: 0.80, blue: 0.84, alpha: 1),
                        NSColor(red: 1.0, green: 0.90, blue: 0.92, alpha: 1)])?.draw(in: level, angle: 90)

    glass.lineWidth = 0.9 * s; cream.setStroke(); glass.stroke()

    // straw, behind the cream
    let straw = NSBezierPath()
    straw.move(to: p(9.2, 11.0)); straw.line(to: p(11.8, 17.2))
    straw.lineWidth = 1.1 * s; straw.lineCapStyle = .round
    berry.setStroke(); straw.stroke()

    // whipped cream
    let dome = NSBezierPath()
    dome.move(to: p(2.0, 9.9))
    dome.curve(to: p(14.0, 9.9), controlPoint1: p(2.3, 14.6), controlPoint2: p(13.7, 14.6))
    dome.close()
    cream.setFill(); dome.fill()

    // cherry
    berry.setFill()
    NSBezierPath(ovalIn: NSRect(x: o.x + 6.6 * s, y: o.y + 12.3 * s, width: 2.0 * s, height: 2.0 * s)).fill()
    NSColor.white.withAlphaComponent(0.55).setFill()
    NSBezierPath(ovalIn: NSRect(x: o.x + 7.0 * s, y: o.y + 13.4 * s, width: 0.55 * s, height: 0.55 * s)).fill()
}

/// Writes an .iconset folder with every size macOS asks for.
func writeAppIconset(_ dir: String) {
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    for base in [16, 32, 128, 256, 512] {
        for scale in [1, 2] {
            let px = base * scale
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                                             samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                  let ctx = NSGraphicsContext(bitmapImageRep: rep) else { continue }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = ctx
            drawAppIcon(px: CGFloat(px))
            NSGraphicsContext.restoreGraphicsState()
            let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/" + name))
        }
    }
}

// MARK: - Drive icon

/// Drive icon for Finder, in the style of the sidebar's own folders: an outlined folder in the
/// system accent colour with the milkshake inside it.
func drawVolumeIcon(px: CGFloat) { drawVolumeIcon(px: px, color: DriveIcon.accent()) }

func drawVolumeIcon(px: CGFloat, color green: NSColor) {
    let u = px / 1024

    // Folder outline from SF Symbols, so it matches the sidebar's folders.
    let config = NSImage.SymbolConfiguration(pointSize: 700 * u, weight: .medium)
        .applying(NSImage.SymbolConfiguration(paletteColors: [green]))
    if let folder = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)?.withSymbolConfiguration(config) {
        let fit = 980 * u / max(folder.size.width, folder.size.height)
        let w = folder.size.width * fit, h = folder.size.height * fit
        folder.draw(in: NSRect(x: (px - w) / 2, y: (px - h) / 2, width: w, height: h))
    }

    // Milkshake inside the folder body.
    let s = 19 * u
    let o = NSPoint(x: 512 * u - 8 * s, y: 388 * u - 9 * s)
    func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: o.x + x * s, y: o.y + y * s) }
    green.setStroke(); green.setFill()
    let glass = NSBezierPath()
    glass.move(to: p(3.6, 1.6)); glass.line(to: p(12.4, 1.6))
    glass.line(to: p(13.6, 9.8)); glass.line(to: p(2.4, 9.8)); glass.close()
    glass.lineWidth = 1.5 * s; glass.lineJoinStyle = .round; glass.stroke()
    let level = NSBezierPath()
    level.move(to: p(4.3, 2.4)); level.line(to: p(11.7, 2.4))
    level.line(to: p(12.3, 6.6)); level.line(to: p(3.7, 6.6)); level.close(); level.fill()
    let dome = NSBezierPath()
    dome.move(to: p(2.0, 10.0))
    dome.curve(to: p(14.0, 10.0), controlPoint1: p(2.3, 14.6), controlPoint2: p(13.7, 14.6)); dome.close(); dome.fill()
    let straw = NSBezierPath()
    straw.move(to: p(9.2, 12.0)); straw.line(to: p(11.4, 16.0))
    straw.lineWidth = 1.6 * s; straw.lineCapStyle = .round; straw.stroke()
}

/// Writes an .iconset for any drawing function.
func writeIconset(_ dir: String, draw: (CGFloat) -> Void) {
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    for base in [16, 32, 128, 256, 512] {
        for scale in [1, 2] {
            let px = base * scale
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                                             samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                  let ctx = NSGraphicsContext(bitmapImageRep: rep) else { continue }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = ctx
            draw(CGFloat(px))
            NSGraphicsContext.restoreGraphicsState()
            let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/" + name))
        }
    }
}
