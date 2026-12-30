import AppKit
import SwiftUI
import SwoopCore

/// What a big character on screen should be doing (onboarding, the Console). The view reads it every frame.
final class FaceModel: ObservableObject {
    let face: Face
    var speaking = false, working = false
    /// Look at the mouse when it moves.
    var followsPointer = true
    /// Drawn on a light background: a lighter glow around it.
    var onLight = false
    init(reduceMotion: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) {
        face = Face(reduceMotion: reduceMotion)
    }
    func sleep(_ on: Bool) { face.setAsleep(on) }
    func cheer() { face.cheer() }
}

/// The character, large: the same `Face` and drawing as the chip and the Dock, redrawn every frame of the display.
final class FaceNSView: NSView {
    var model: FaceModel
    private var pose = FacePose()
    private var link: CADisplayLink?
    private var last = CACurrentMediaTime()
    private var lastMouse = NSPoint.zero
    private var mouseMovedAt = 0.0

    init(model: FaceModel) {
        self.model = model
        super.init(frame: .zero)
        wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate(); link = nil
        guard window != nil else { return }
        let l = displayLink(target: self, selector: #selector(frame(_:)))
        l.add(to: .main, forMode: .common)
        link = l
        last = CACurrentMediaTime()
    }

    @objc private func frame(_ l: CADisplayLink) {
        let now = CACurrentMediaTime()
        let dt = min(now - last, 0.05)
        last = now
        var toward: (x: Double, y: Double)?
        if model.followsPointer, let w = window {
            let m = NSEvent.mouseLocation
            if hypot(m.x - lastMouse.x, m.y - lastMouse.y) > 2 { lastMouse = m; mouseMovedAt = now }
            if now - mouseMovedAt < 1.6 {
                let c = w.convertPoint(toScreen: convert(NSPoint(x: bounds.midX, y: bounds.midY), to: nil))
                let dx = m.x - c.x, dy = m.y - c.y, d = max(1, hypot(dx, dy)), reach = min(1, d / 420)
                toward = (Double(dx / d * reach), Double(dy / d * reach))
            }
        }
        pose = model.face.step(dt, speaking: model.speaking, level: model.speaking ? 0.5 : 0, working: model.working, pointer: toward)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let r = min(bounds.width, bounds.height) * 0.36
        IconArt.face(ctx, center: CGPoint(x: bounds.midX, y: bounds.midY - r * 0.05), radius: r, pose: pose, k: r / 266, glow: model.onLight ? 0.35 : 1, glass: true)
    }
}

struct CharacterView: NSViewRepresentable {
    let model: FaceModel
    func makeNSView(context: Context) -> FaceNSView { FaceNSView(model: model) }
    func updateNSView(_ v: FaceNSView, context: Context) { v.model = model }
}

// MARK: Shared look for Swoop's windows

enum SwoopStyle {
    static let lilac = Color(red: 0.76, green: 0.66, blue: 0.99)
    static let violet = Color(red: 0.55, green: 0.41, blue: 0.95)
    static let plumTop = Color(red: 0.2, green: 0.14, blue: 0.38)
    static let plumBottom = Color(red: 0.06, green: 0.04, blue: 0.13)
    static func title(_ size: CGFloat = 34) -> Font { .system(size: size, weight: .heavy, design: .rounded) }
}

/// The deep plum backdrop with a soft lilac light behind the character.
struct PlumBackdrop: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [SwoopStyle.plumTop, SwoopStyle.plumBottom], startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [SwoopStyle.violet.opacity(0.28), .clear], center: UnitPoint(x: 0.5, y: 0.28), startRadius: 10, endRadius: 320)
        }
        .ignoresSafeArea()
    }
}

/// The main button: a lilac capsule with dark text.
struct PrimaryButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold, design: .rounded))
            .foregroundStyle(Color(red: 0.1, green: 0.06, blue: 0.2))
            .padding(.horizontal, 22).padding(.vertical, 10)
            .background(Capsule().fill(SwoopStyle.lilac))
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 1), value: configuration.isPressed)
    }
}

/// A quiet button: white text on a faint capsule.
struct QuietButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .medium, design: .rounded))
            .foregroundStyle(.white.opacity(0.85))
            .padding(.horizontal, 18).padding(.vertical, 10)
            .background(Capsule().fill(.white.opacity(configuration.isPressed ? 0.16 : 0.09)))
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 1), value: configuration.isPressed)
    }
}
