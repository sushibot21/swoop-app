import AppKit
import SwoopCore

/// The Dock icon is the character too: asleep while Swoop is off (or after 10 quiet seconds), awake while it listens,
/// listening while you talk, thinking while it works, happy when thanked. It runs a calm `Face` (no blinks, glances or
/// breathing), redraws at 24 fps only while something moves, and checks once a second otherwise.
final class DockFace: NSView {
    static let shared = DockFace(frame: NSRect(x: 0, y: 0, width: 128, height: 128))

    private let face = Face(calm: true, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    private var pose = FacePose()
    private var timer: Timer?
    private var fast = false
    private var listening = false, speaking = false, working = false
    private var last = CACurrentMediaTime()
    private var installed = false

    /// Main thread.
    func install() {
        guard !installed else { return }
        installed = true
        face.setAsleep(true)
        for _ in 0..<480 { pose = face.step(1.0 / 60) }      // start already asleep, no animation on launch
        NSApp.dockTile.contentView = self
        NSApp.dockTile.display()
        NotificationCenter.default.addObserver(forName: StatusChip.cheer, object: nil, queue: .main) { [weak self] _ in
            self?.face.cheer(); self?.run(fast: true)
        }
        run(fast: false)
    }

    func uninstall() {
        guard installed else { return }
        installed = false
        timer?.invalidate(); timer = nil
        NSApp.dockTile.contentView = nil
        NSApp.dockTile.display()
    }

    /// What Swoop is doing (main thread). Cheap: it only notes it and wakes the animation if something changed.
    func feed(listening: Bool, speaking: Bool, working: Bool) {
        guard installed else { return }
        let changed = listening != self.listening || speaking != self.speaking || working != self.working
        self.listening = listening; self.speaking = speaking; self.working = working
        face.setAsleep(!listening && !working)
        if changed { run(fast: true) }
    }

    private func run(fast: Bool) {
        if timer != nil && self.fast == fast { return }
        timer?.invalidate()
        self.fast = fast
        last = CACurrentMediaTime()
        let t = Timer(timeInterval: fast ? 1.0 / 24 : 1.0, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func tick() {
        let now = CACurrentMediaTime()
        let dt = min(now - last, 1.5)
        last = now
        let before = face.mood
        pose = face.step(dt, speaking: speaking, working: working)
        let moving = !face.settled || face.mood == .thinking || face.mood != before
        if moving || fast { NSApp.dockTile.display() }
        // Fast while it moves (and while it thinks, the lobes turn); once a second otherwise, to fall asleep on time.
        if moving != fast { run(fast: moving) }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext,
              let img = IconArt.draw(.twist, inner: .eyes, px: 256, pose: pose) else { return }
        ctx.interpolationQuality = .high
        ctx.draw(img, in: bounds)
    }
}
