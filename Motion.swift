import SwiftUI
import AppKit

/// Shared timing. Everything returns nil when the user has Reduce Motion on.
@MainActor
enum Motion {
    static var reduce: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    static func anim(_ a: Animation) -> Animation? { reduce ? nil : a }
    static var hover: Animation? { .easeOut(duration: 0.15) }             // colour fades are fine with Reduce Motion
    static var press: Animation? { anim(.spring(response: 0.22, dampingFraction: 0.65)) }
    static var smooth: Animation? { anim(.spring(response: 0.42, dampingFraction: 0.86)) }
    static var quick: Animation? { anim(.easeOut(duration: 0.25)) }
    static var fill: Animation? { anim(.spring(response: 0.7, dampingFraction: 0.9)) }

    /// New rows slide down from the top; leaving rows just fade.
    static var rowTransition: AnyTransition {
        .asymmetric(insertion: .move(edge: .top).combined(with: .opacity), removal: .opacity)
    }
}

final class HoverBox: ObservableObject { @Published var on = false }

// MARK: - Hover surfaces

/// Soft rounded highlight behind content on hover. `inset` lets the highlight bleed past the content's edges.
struct HoverHighlight: ViewModifier {
    var radius: CGFloat = 8
    var inset: CGFloat = 0
    @StateObject private var h = HoverBox()
    func body(content: Content) -> some View {
        content
            .padding(inset)
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(Color.primary.opacity(h.on ? 0.06 : 0)))
            .padding(-inset)
            .contentShape(Rectangle())
            .onHover { v in withAnimation(Motion.hover) { h.on = v } }
    }
}

/// Tiles lift a little and sharpen their border on hover.
struct HoverLift: ViewModifier {
    var radius: CGFloat = 12
    @StateObject private var h = HoverBox()
    func body(content: Content) -> some View {
        content
            .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(Color.primary.opacity(h.on ? 0.14 : 0)))
            .shadow(color: .black.opacity(h.on ? 0.10 : 0), radius: h.on ? 8 : 0, y: h.on ? 3 : 0)
            .scaleEffect(h.on && !Motion.reduce ? 1.015 : 1)
            .onHover { v in withAnimation(Motion.anim(.spring(response: 0.3, dampingFraction: 0.75)) ?? Motion.hover) { h.on = v } }
    }
}

extension View {
    func hoverHighlight(radius: CGFloat = 8, inset: CGFloat = 0) -> some View {
        modifier(HoverHighlight(radius: radius, inset: inset))
    }
    func hoverLift(radius: CGFloat = 12) -> some View { modifier(HoverLift(radius: radius)) }
}

// MARK: - Button styles

/// Round icon button: circle appears on hover, squishes on press.
struct IconButtonStyle: ButtonStyle {
    var size: CGFloat = 24
    func makeBody(configuration: Configuration) -> some View { IconButtonBody(configuration: configuration, size: size) }
}

private struct IconButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let size: CGFloat
    @StateObject private var h = HoverBox()
    var body: some View {
        configuration.label
            .foregroundStyle(h.on ? .primary : .secondary)
            .frame(width: size, height: size)
            .background(Circle().fill(Color.primary.opacity(configuration.isPressed ? 0.15 : h.on ? 0.08 : 0)))
            .scaleEffect(configuration.isPressed && !Motion.reduce ? 0.86 : 1)
            .contentShape(Circle())
            .onHover { v in withAnimation(Motion.hover) { h.on = v } }
            .animation(Motion.press, value: configuration.isPressed)
    }
}

/// Full-width clickable row or card: soft highlight on hover, slight press-in.
struct RowButtonStyle: ButtonStyle {
    var radius: CGFloat = 8
    var inset: CGFloat = 6
    /// Vertical reach of the highlight; defaults to `inset`.
    var vInset: CGFloat? = nil
    /// Keyboard selection: drawn in the same shape as the hover highlight.
    var selected = false
    func makeBody(configuration: Configuration) -> some View {
        RowButtonBody(configuration: configuration, radius: radius, inset: inset, vInset: vInset ?? inset, selected: selected)
    }
}

private struct RowButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let radius: CGFloat
    let inset: CGFloat
    var vInset: CGFloat = 0
    var selected = false
    @StateObject private var h = HoverBox()
    var body: some View {
        configuration.label
            .padding(.horizontal, inset).padding(.vertical, vInset)
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(selected ? Color.accentColor.opacity(configuration.isPressed ? 0.24 : 0.16)
                               : Color.primary.opacity(configuration.isPressed ? 0.11 : h.on ? 0.06 : 0)))
            .padding(.horizontal, -inset).padding(.vertical, -vInset)
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed && !Motion.reduce ? 0.985 : 1)
            .onHover { v in withAnimation(Motion.hover) { h.on = v } }
            .animation(Motion.press, value: configuration.isPressed)
    }
}

/// Quiet text link: secondary, brightens on hover, dims on press.
struct TextLinkStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { TextLinkBody(configuration: configuration) }
}

private struct TextLinkBody: View {
    let configuration: ButtonStyle.Configuration
    @StateObject private var h = HoverBox()
    var body: some View {
        configuration.label
            .foregroundStyle(h.on ? .primary : .secondary)
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(Rectangle())
            .onHover { v in withAnimation(Motion.hover) { h.on = v } }
    }
}

// Tracks the actual hosting window, including MenuBarExtra's panel. An inactive
// app can still have a visible panel; application activation is not a visibility test.
private final class MotionVisibilityBox: ObservableObject {
    @Published var visible = false
}

private struct MotionVisibility: NSViewRepresentable {
    // ImageRenderer paints unsupported native views as placeholders. Omit only
    // this probe in the existing headless UI-rendering mode; live geometry stays intact.
    static let enabled = !CommandLine.arguments.contains("--render-ui")
    let visibility: MotionVisibilityBox

    func makeNSView(context: Context) -> MotionVisibilityView {
        let view = MotionVisibilityView()
        view.visibility = visibility
        return view
    }

    func updateNSView(_ view: MotionVisibilityView, context: Context) {
        guard view.visibility !== visibility else { return }
        view.visibility = visibility
        view.refresh()
    }
}

private final class MotionVisibilityView: NSView {
    weak var visibility: MotionVisibilityBox?
    private weak var observedWindow: NSWindow?
    private weak var observedClip: NSClipView?
    private var refreshPending = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observeVisibility()
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        observeVisibility()
    }

    private func observeVisibility() {
        let clip = window == nil ? nil : enclosingScrollView?.contentView
        guard window !== observedWindow || clip !== observedClip else { refresh(); return }
        let center = NotificationCenter.default
        center.removeObserver(self)
        observedWindow = window
        observedClip = clip
        if let window {
            for name in [NSWindow.didChangeOcclusionStateNotification,
                         NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
                         NSWindow.didResizeNotification] {
                center.addObserver(self, selector: #selector(refresh), name: name, object: window)
            }
            for name in [NSApplication.didHideNotification, NSApplication.didUnhideNotification] {
                center.addObserver(self, selector: #selector(refresh), name: name, object: NSApp)
            }
            if let clip {
                clip.postsBoundsChangedNotifications = true
                center.addObserver(self, selector: #selector(refresh), name: NSView.boundsDidChangeNotification, object: clip)
            }
        }
        refresh()
    }

    override func viewDidHide() { super.viewDidHide(); refresh() }
    override func viewDidUnhide() { super.viewDidUnhide(); refresh() }
    override func layout() { super.layout(); refresh() }

    private var motionVisible: Bool {
        window.map {
            $0.isVisible && !$0.isMiniaturized && $0.occlusionState.contains(.visible)
                && !NSApp.isHidden && !isHiddenOrHasHiddenAncestor && !visibleRect.isEmpty
        } ?? false
    }

    @objc func refresh() {
        guard !refreshPending, let visibility, motionVisible != visibility.visible else { return }
        refreshPending = true
        // Window callbacks can arrive during SwiftUI layout; publish afterwards.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.refreshPending = false
            guard let visibility = self.visibility else { return }
            let visible = self.motionVisible
            if visible != visibility.visible { visibility.visible = visible }
        }
    }

    deinit { NotificationCenter.default.removeObserver(self) }
}

// MARK: - Milkshake

final class Shaker: ObservableObject { @Published var count = 0 }

/// The milkshake glyph. It pops when the status changes, and shakes when clicked.
struct Milkshake: View {
    let state: Monitor.State
    var size: CGFloat = 20
    var tint: Color? = nil
    @StateObject private var s = Shaker()
    @StateObject private var visibility = MotionVisibilityBox()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var glyph: some View {
        Group {
            if !MotionVisibility.enabled, let bitmap = previewMilkshake(state, size: size) {
                Image(decorative: bitmap, scale: 2).renderingMode(.template)
            } else {
                Image(nsImage: milkshakeImage(state, size: size)).renderingMode(.template)
            }
        }
        .foregroundStyle(tint ?? .primary)
    }

    var body: some View {
        Group {
            if visibility.visible && !reduceMotion { animatedGlyph } else { glyph }
        }
        .background {
            if MotionVisibility.enabled {
                MotionVisibility(visibility: visibility).allowsHitTesting(false)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { if visibility.visible && !reduceMotion { s.count += 1 } }
    }

    private var animatedGlyph: some View {
        glyph
            .keyframeAnimator(initialValue: 0.0, trigger: s.count) { c, a in
                c.rotationEffect(.degrees(a), anchor: .bottom)
            } keyframes: { _ in
                KeyframeTrack {
                    CubicKeyframe(-14, duration: 0.08)
                    CubicKeyframe(11, duration: 0.10)
                    CubicKeyframe(-7, duration: 0.10)
                    CubicKeyframe(4, duration: 0.10)
                    CubicKeyframe(0, duration: 0.14)
                }
            }
            .keyframeAnimator(initialValue: 1.0, trigger: state) { c, v in
                c.scaleEffect(v)
            } keyframes: { _ in
                KeyframeTrack {
                    SpringKeyframe(1.22, duration: 0.14)
                    SpringKeyframe(1.0, duration: 0.45, spring: .bouncy)
                }
            }
    }
}

// MARK: - Progress

/// Upload-volume bar. Fills with a spring; while active a soft sheen sweeps across the filled part.
struct VolumeBar: View {
    let value: Double
    var active: Bool = true
    @StateObject private var visibility = MotionVisibilityBox()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { g in
            let w = max(4, g.size.width * min(max(value, 0), 1))
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.10))
                Capsule().fill(Color.primary.opacity(0.55))
                    .overlay { if active && visibility.visible && !reduceMotion { Sheen() } }
                    .clipShape(Capsule())
                    .frame(width: w)
            }
        }
        .frame(height: 4)
        .background {
            if MotionVisibility.enabled {
                MotionVisibility(visibility: visibility).allowsHitTesting(false)
            }
        }
        .animation(visibility.visible && !reduceMotion ? Motion.fill : nil, value: value)
    }
}

private struct Sheen: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { tl in
            GeometryReader { g in
                // 1.4s sweep, then a 1s rest
                let cycle = 2.4, sweep = 1.4
                let t = tl.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: cycle)
                let p = min(t / sweep, 1)
                let eased = p < 1 ? 1 - pow(1 - p, 3) : 1
                let band = max(28, g.size.width * 0.4)
                LinearGradient(colors: [.clear, Color(nsColor: .windowBackgroundColor).opacity(0.55), .clear],
                               startPoint: .leading, endPoint: .trailing)
                    .frame(width: band)
                    .offset(x: -band + (g.size.width + band) * eased)
                    .opacity(p < 1 ? 1 : 0)
            }
        }
        .allowsHitTesting(false)
    }
}
