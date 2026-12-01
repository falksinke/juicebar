import AppKit
import ImageIO

/// Keeps a real `.VolumeIcon.icns` in the root of the mount, drawn in the current macOS accent
/// colour, and marks the root as having a custom icon (like any disk). When the accent colour
/// changes the icon is redrawn, so Finder's sidebar follows it without remounting.
@MainActor
final class DriveIcon {
    static let shared = DriveIcon()
    static let defaultsKey = "driveIcon"

    var enabled: Bool {
        get { UserDefaults.standard.object(forKey: Self.defaultsKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.defaultsKey); newValue ? update(force: true) : remove() }
    }

    private var lastColor = ""
    private var timer: Timer?
    private var iconPath: String { mountPath + "/.VolumeIcon.icns" }

    func start() {
        let redraw: @Sendable (Notification) -> Void = { _ in Task { @MainActor in DriveIcon.shared.update() } }
        NotificationCenter.default.addObserver(forName: NSColor.systemColorsDidChangeNotification, object: nil, queue: .main, using: redraw)
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleColorPreferencesChangedNotification"), object: nil, queue: .main, using: redraw)
        // Also catches a fresh mount, where the icon file may be missing.
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in Task { @MainActor in DriveIcon.shared.update() } }
        update()
    }

    /// The accent colour as plain sRGB (Multicolour falls back to blue, like macOS does).
    nonisolated static func accent() -> NSColor {
        var c = NSColor.systemBlue
        NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
            c = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? .systemBlue
        }
        return c
    }

    func update(force: Bool = false) {
        guard enabled, Monitor.inMountTable(mountPath) else { return }
        let color = Self.accent()
        let key = String(format: "%.3f %.3f %.3f", color.redComponent, color.greenComponent, color.blueComponent)
        let path = iconPath, root = mountPath
        guard force || key != lastColor || !FileManager.default.fileExists(atPath: path) else { return }
        lastColor = key
        guard let data = Self.icns(color: color) else { return }
        DispatchQueue.global(qos: .utility).async {
            do {
                try data.write(to: URL(fileURLWithPath: path), options: .atomic)
                Self.setCustomIconFlag(root, on: true)
                DispatchQueue.main.async { NSWorkspace.shared.noteFileSystemChanged(root) }
            } catch {
                NSLog("JuiceBar: could not write drive icon: %@", error.localizedDescription)
            }
        }
    }

    func remove() {
        let path = iconPath, root = mountPath
        lastColor = ""
        DispatchQueue.global(qos: .utility).async {
            try? FileManager.default.removeItem(atPath: path)
            Self.setCustomIconFlag(root, on: false)
            DispatchQueue.main.async { NSWorkspace.shared.noteFileSystemChanged(root) }
        }
    }

    /// An .icns with every size Finder uses, rendered in `color`.
    static func icns(color: NSColor) -> Data? {
        let sizes = [16, 32, 64, 128, 256, 512, 1024]
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, "com.apple.icns" as CFString, sizes.count, nil) else { return nil }
        for px in sizes {
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                                             samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                  let ctx = NSGraphicsContext(bitmapImageRep: rep) else { continue }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = ctx
            drawVolumeIcon(px: CGFloat(px), color: color)
            NSGraphicsContext.restoreGraphicsState()
            if let cg = rep.cgImage { CGImageDestinationAddImage(dest, cg, nil) }
        }
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }

    /// Sets or clears the "has custom icon" Finder flag on a folder (FinderInfo byte 8, bit 0x04).
    nonisolated static func setCustomIconFlag(_ path: String, on: Bool) {
        let name = "com.apple.FinderInfo"
        var info = [UInt8](repeating: 0, count: 32)
        _ = getxattr(path, name, &info, 32, 0, 0)
        if on { info[8] |= 0x04 } else { info[8] &= ~0x04 }
        if info.allSatisfy({ $0 == 0 }) {
            removexattr(path, name, 0)
        } else {
            setxattr(path, name, info, 32, 0, 0)
        }
    }
}
