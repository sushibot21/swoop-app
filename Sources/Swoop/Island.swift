import AppKit
import QuartzCore
import SwoopCore

/// The island at the top centre of the screen. On a Mac with a notch it grows out of the notch; elsewhere it is a
/// small floating pill under the menu bar. It shows Swoop's mark, a live mic meter, and one line of status: what it
/// hears, what it is doing, and what it says (word by word while speaking). Click it to start or stop listening,
/// right-click for the Swoop menu. Shown in screen recordings and shares unless that is turned off in the menu.
final class Island {
    enum Phase: Equatable { case idle, listening, hearing, thinking, acting, speaking, done, warn }

    private let config: Config
    private var panel: NSPanel?
    private var view: IslandView?
    private(set) var phase: Phase = .idle
    private(set) var listening = false
    private var settleWork: DispatchWorkItem?
    private var hoverTimer: Timer?
    private var hovering = false
    var onClick: (() -> Void)?
    var onRightClick: (() -> Void)?
    private(set) lazy var chip = StatusChip(config: config)
    private var busy = false
    private var connecting = false   // turning on: the pill says Connecting until the local Gemma is up

    init(config: Config) { self.config = config }

    func setup() {
        rebuild()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.rebuild()
        }
    }

    /// The screen with the menu bar.
    private var screen: NSScreen? { NSScreen.screens.first }

    private func rebuild() {
        panel?.orderOut(nil)
        guard let screen else { return }
        let g = IslandView.Geometry(screen: screen)
        let size = NSSize(width: 640, height: g.notchHeight + 96)
        let frame = NSRect(x: screen.frame.midX - size.width / 2, y: screen.frame.maxY - size.height, width: size.width, height: size.height)
        let p = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.sharingType = config.overlayInScreenshots ? .readOnly : .none
        let v = IslandView(frame: NSRect(origin: .zero, size: size), geometry: g, scale: screen.backingScaleFactor)
        v.onClick = { [weak self] in self?.onClick?() }
        v.onRightClick = { [weak self] in self?.onRightClick?() }
        p.contentView = v
        p.orderFrontRegardless()
        panel = p
        view = v
        render(animated: false)
        startHoverWatch()
    }

    func updateSharing() {
        DispatchQueue.main.async {
            self.panel?.sharingType = self.config.overlayInScreenshots ? .readOnly : .none
            self.chip.updateSharing()
        }
    }

    /// A request is running (any thread). Drives the chip's "Working".
    func setBusy(_ on: Bool) {
        DispatchQueue.main.async {
            guard self.busy != on else { return }
            self.busy = on
            self.render(animated: true)
        }
    }

    /// Turning on, waiting for the local Gemma (any thread).
    func setConnecting(_ on: Bool) {
        DispatchQueue.main.async {
            guard self.connecting != on else { return }
            self.connecting = on
            self.render(animated: true)
        }
    }

    /// The chip was turned on or off in the menu.
    func refreshChip() { DispatchQueue.main.async { self.render(animated: true) } }

    // MARK: API (any thread)

    func setListening(_ on: Bool) {
        DispatchQueue.main.async {
            self.listening = on
            if self.phase == .idle || self.phase == .listening || self.phase == .hearing {
                self.phase = on ? .listening : .idle
                self.text = ""
            }
            self.render(animated: true)
        }
    }

    func level(_ v: Double) { DispatchQueue.main.async { self.view?.level(v); self.chip.level(v) } }

    private var text = ""
    private var detail = ""
    private var spokenUpTo = 0
    private var queued: [String] = []
    private var lastLine = ""              // the last thing it did, shown when you hover

    /// Requests heard and waiting their turn, in order. Shown after the current line.
    func setQueue(_ items: [String]) {
        DispatchQueue.main.async {
            self.queued = items
            self.render(animated: true)
        }
    }

    /// One line of status. `hold` nil keeps it until something replaces it.
    func show(_ text: String, detail: String? = nil, phase: Phase, hold: Double?) {
        DispatchQueue.main.async {
            self.settleWork?.cancel()
            self.phase = phase
            self.text = text
            self.detail = detail ?? ""
            self.spokenUpTo = phase == .speaking ? 0 : text.count
            if !text.isEmpty && phase != .hearing { self.lastLine = text.count > 48 ? String(text.prefix(48)) + "\u{2026}" : text }
            self.render(animated: true)
            if let hold { self.settle(after: hold) }
        }
    }

    /// While speaking: how much of the sentence has been said.
    func caption(_ text: String, spokenUpTo n: Int) {
        DispatchQueue.main.async {
            self.settleWork?.cancel()
            let changed = self.phase != .speaking || self.text != text
            self.phase = .speaking
            self.text = text
            self.detail = ""
            self.spokenUpTo = n
            if changed { self.render(animated: true) } else { self.view?.setCaption(text, spokenUpTo: n) }
        }
    }

    func settle(after s: Double = 0) {
        DispatchQueue.main.async {
            self.settleWork?.cancel()
            let w = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.phase = self.listening ? .listening : .idle
                self.text = ""; self.detail = ""
                self.render(animated: true)
            }
            self.settleWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: w)
        }
    }

    // MARK: Main-thread internals

    private func render(animated: Bool) {
        guard let view else { return }
        var t = text, d = detail
        if t.isEmpty && hovering {
            t = listening ? "Listening" : "Click to talk to Swoop"
            d = lastLine.isEmpty ? (listening ? "click to stop" : "right-click for the menu") : "last: " + lastLine
        }
        if !queued.isEmpty {
            let next = queued[0].count > 34 ? String(queued[0].prefix(34)) + "\u{2026}" : queued[0]
            let more = queued.count > 1 ? "  +\(queued.count - 1)" : ""
            if t.isEmpty { t = "Up next: \u{201C}\(next)\u{201D}\(more)" }
            else { d = (d.isEmpty ? "" : d + "  \u{00B7}  ") + "next: \(next)\(more)" }
        }
        // At rest (nothing to say, listening or not) it hides exactly behind the notch; it opens when the cursor goes
        // into the notch, and for a moment when there is something to show.
        // With "only when I hover", everything waits behind the notch except a warning (something was not done).
        // What you are saying shows while you say it: that one always opens the island.
        // With the chip on, your words show in its pill instead, so the island stays shut while you talk; and while the
        // chip says Working the island does not say it a second time.
        let chipHears = config.statusChip && (phase == .hearing || busy || connecting) && phase != .warn
        let hoverOnly = config.islandOnHover && phase != .warn && (phase != .hearing || chipHears)
        let resting = t.isEmpty && (phase == .idle || phase == .listening)
        let visible = hovering || (!hoverOnly && !chipHears && (!resting || config.islandIdle))
        view.apply(phase: phase, text: t, detail: d, spokenUpTo: phase == .speaking ? spokenUpTo : t.count,
                   listening: listening, visible: visible, animated: animated)
        // The chip under the notch: your words while you say them, Working while a request runs, Listening while
        // hands-free is on, else nothing. It steps aside while the island itself is open in the same place.
        // Only real work counts: the island's own lines linger on a timer after a task ends.
        let words = phase == .hearing && !text.hasPrefix("Listening") ? text.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        var state: StatusChip.State = !config.statusChip ? .hidden
            : connecting ? .working("Connecting")
            : !words.isEmpty && listening ? .hearing(words)
            : busy ? .working("Working") : (listening ? .listening : .hidden)
        if visible && chip.anchoredCentre { state = .hidden }
        chip.set(state)
        // The Dock icon shows the same character: asleep while off, listening, thinking, happy.
        DockFace.shared.feed(listening: listening || connecting, speaking: !words.isEmpty, working: busy || connecting)
        // What it is doing right now, under the pill (Skydive shows its steps the same way).
        // The step under way; never a second "Thinking…" or "Working" under a pill that already says Working.
        chip.caption(busy && !connecting && phase != .hearing && phase != .speaking && !Island.isStatusWord(text) ? text : nil)
    }

    /// "Thinking…", "Working", "Planning…": what the pill already says, not a step worth a second line.
    static func isStatusWord(_ text: String) -> Bool {
        let k = Norm.text(text)
        return ["thinking", "working", "planning", "checking", "writing down the tasks", "looking", "connecting", "one moment", "on it"].contains(k)
    }

    /// Clicks go through the panel except over the island itself.
    private func startHoverWatch() {
        hoverTimer?.invalidate()
        hoverTimer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
            guard let self, let panel = self.panel, let view = self.view else { return }
            let m = NSEvent.mouseLocation
            let local = CGPoint(x: m.x - panel.frame.minX, y: m.y - panel.frame.minY)
            let inside = view.shapeContains(local)
            if panel.ignoresMouseEvents == inside { panel.ignoresMouseEvents = !inside }
            if inside != self.hovering {
                self.hovering = inside
                self.render(animated: true)
            }
        }
        RunLoop.main.add(hoverTimer!, forMode: .common)
    }
}

/// Draws the island. Bottom-left coordinates; the top edge of the view is the top edge of the screen.
final class IslandView: NSView {
    struct Geometry {
        let hasNotch: Bool
        let notchWidth: CGFloat
        let notchHeight: CGFloat
        let menuBar: CGFloat

        init(hasNotch: Bool, notchWidth: CGFloat, notchHeight: CGFloat, menuBar: CGFloat) {
            self.hasNotch = hasNotch; self.notchWidth = notchWidth; self.notchHeight = notchHeight; self.menuBar = menuBar
        }

        init(screen: NSScreen) {
            let top = screen.safeAreaInsets.top
            menuBar = max(screen.frame.maxY - screen.visibleFrame.maxY, 24)
            if top > 0, let l = screen.auxiliaryTopLeftArea, let r = screen.auxiliaryTopRightArea {
                hasNotch = true
                notchWidth = max(screen.frame.width - l.width - r.width, 120)
                notchHeight = top
            } else {
                hasNotch = false
                notchWidth = 0
                notchHeight = menuBar
            }
        }
    }

    private let g: Geometry
    private let scale: CGFloat
    private let body = CAShapeLayer()
    private let mark = CAShapeLayer()
    private let ring = CAShapeLayer()           // thinking
    private let check = CAShapeLayer()          // done
    private let label = CATextLayer()
    private var bars: [CALayer] = []
    private var shape = CGRect.zero              // current island rect
    private(set) var isVisibleShape = false
    private var phase: Island.Phase = .idle
    private var listening = false
    var onClick: (() -> Void)?
    var onRightClick: (() -> Void)?

    private static let font = NSFont.systemFont(ofSize: 13, weight: .semibold)
    private static let detailFont = NSFont.systemFont(ofSize: 12, weight: .medium)
    static let green = NSColor(srgbRed: 0.2, green: 0.84, blue: 0.4, alpha: 1)

    init(frame: NSRect, geometry: Geometry, scale: CGFloat) {
        self.g = geometry
        self.scale = scale
        super.init(frame: frame)
        wantsLayer = true
        layer = CALayer()
        body.fillColor = NSColor.black.cgColor
        body.shadowColor = NSColor.black.cgColor
        body.shadowOpacity = 0
        body.shadowRadius = 14
        body.shadowOffset = CGSize(width: 0, height: -4)
        layer?.addSublayer(body)

        // Swoop's mark: the companion's pick shape, small.
        let s: CGFloat = 13 / Buddy.size
        var t = CGAffineTransform(scaleX: s, y: s)
        mark.path = Buddy.bodyPath.copy(using: &t)
        mark.bounds = CGRect(x: 0, y: 0, width: 13, height: 13)
        mark.fillColor = NSColor.white.cgColor
        layer?.addSublayer(mark)

        ring.path = CGPath(ellipseIn: CGRect(x: 0, y: 0, width: 13, height: 13), transform: nil)
        ring.bounds = CGRect(x: 0, y: 0, width: 13, height: 13)
        ring.fillColor = nil
        ring.strokeColor = Overlay.accent.cgColor
        ring.lineWidth = 2
        ring.lineCap = .round
        ring.strokeEnd = 0.7
        ring.opacity = 0
        layer?.addSublayer(ring)

        let c = CGMutablePath()
        c.move(to: CGPoint(x: 1.5, y: 6.5)); c.addLine(to: CGPoint(x: 5, y: 3)); c.addLine(to: CGPoint(x: 11.5, y: 10))
        check.path = c
        check.bounds = CGRect(x: 0, y: 0, width: 13, height: 13)
        check.fillColor = nil
        check.strokeColor = IslandView.green.cgColor
        check.lineWidth = 2.2
        check.lineCap = .round; check.lineJoin = .round
        check.opacity = 0
        layer?.addSublayer(check)

        label.contentsScale = scale
        label.truncationMode = .start
        label.isWrapped = false
        label.alignmentMode = .center
        layer?.addSublayer(label)

        for _ in 0..<4 {
            let b = CALayer()
            b.backgroundColor = NSColor.white.cgColor
            b.cornerRadius = 1.25
            b.bounds = CGRect(x: 0, y: 0, width: 2.5, height: 3)
            layer?.addSublayer(b)
            bars.append(b)
        }
        for l in [mark, ring, check, label] as [CALayer] { l.contentsScale = scale }
        body.contentsScale = scale
    }

    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onClick?() }
    override func rightMouseDown(with event: NSEvent) { onRightClick?() }

    /// The island, or at rest the notch itself (or the middle of the menu bar on a Mac without one).
    func shapeContains(_ p: CGPoint) -> Bool { (isVisibleShape ? shape : restRect).insetBy(dx: -2, dy: -2).contains(p) }
    private var restRect: CGRect {
        let w: CGFloat = g.hasNotch ? g.notchWidth : 52
        let h = g.hasNotch ? g.notchHeight : compactHeight
        return CGRect(x: bounds.midX - w / 2, y: top - h, width: w, height: h)
    }

    // MARK: Shape

    /// Without a notch the island sits inside the menu bar (whose middle is usually empty), so it never covers
    /// the top of a window such as a browser's tabs; it only reaches below the bar while it has something to say.
    private var top: CGFloat { g.hasNotch ? bounds.height : bounds.height - 2 }
    private var compactHeight: CGFloat { g.hasNotch ? g.notchHeight : max(g.menuBar - 5, 18) }

    /// Grows out of the notch: square top that flares into the bezel, rounded bottom corners.
    private func notchPath(_ r: CGRect, radius: CGFloat) -> CGPath {
        let p = CGMutablePath()
        let ear: CGFloat = 7
        let L = r.minX, R = r.maxX, T = r.maxY, B = r.minY
        let rad = min(radius, (T - B) / 2)
        p.move(to: CGPoint(x: L - ear, y: T))
        p.addCurve(to: CGPoint(x: L, y: T - ear), control1: CGPoint(x: L - ear * 0.35, y: T), control2: CGPoint(x: L, y: T - ear * 0.35))
        p.addLine(to: CGPoint(x: L, y: B + rad))
        p.addCurve(to: CGPoint(x: L + rad, y: B), control1: CGPoint(x: L, y: B + rad * 0.45), control2: CGPoint(x: L + rad * 0.45, y: B))
        p.addLine(to: CGPoint(x: R - rad, y: B))
        p.addCurve(to: CGPoint(x: R, y: B + rad), control1: CGPoint(x: R - rad * 0.45, y: B), control2: CGPoint(x: R, y: B + rad * 0.45))
        p.addLine(to: CGPoint(x: R, y: T - ear))
        p.addCurve(to: CGPoint(x: R + ear, y: T), control1: CGPoint(x: R, y: T - ear * 0.35), control2: CGPoint(x: R + ear * 0.35, y: T))
        p.closeSubpath()
        return p
    }

    private func path(_ r: CGRect) -> CGPath {
        if g.hasNotch { return notchPath(r, radius: r.height > g.notchHeight + 4 ? 18 : 10) }
        let rad = min(r.height / 2, r.height > compactHeight + 4 ? 16 : r.height / 2)
        return CGPath(roundedRect: r, cornerWidth: rad, cornerHeight: rad, transform: nil)
    }

    // MARK: State

    func apply(phase: Island.Phase, text: String, detail: String, spokenUpTo: Int, listening: Bool, visible: Bool, animated: Bool) {
        self.phase = phase
        self.listening = listening
        let row = !text.isEmpty
        let attributed = IslandView.line(text, detail: detail, spokenUpTo: spokenUpTo, phase: phase)
        let textW = row ? min(ceil(attributed.size().width) + 4, 440) : 0

        var r: CGRect
        if g.hasNotch {
            let wing: CGFloat = (listening || phase != .idle || row) ? 46 : 26
            var w = g.notchWidth + wing * 2
            var h = g.notchHeight
            if row { w = max(w, textW + 52); h = g.notchHeight + 32 }
            if !visible { w = g.notchWidth; h = g.notchHeight }
            r = CGRect(x: bounds.midX - w / 2, y: top - h, width: w, height: h)
        } else {
            var w: CGFloat = listening || phase != .idle || row ? 96 : 52
            var h = compactHeight
            if row { w = max(w, textW + 52); h = compactHeight + 30 }
            r = CGRect(x: bounds.midX - w / 2, y: top - h, width: w, height: h)
        }
        let newPath = path(r)
        let oldPath = body.presentation()?.path ?? body.path
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body.path = newPath
        let show: Float = visible ? 1 : (g.hasNotch ? 1 : 0)
        body.opacity = show
        body.shadowOpacity = (row && visible) ? 0.35 : 0
        CATransaction.commit()
        if animated, let oldPath, oldPath.boundingBox != newPath.boundingBox {
            let a = CASpringAnimation(keyPath: "path")
            a.fromValue = oldPath; a.toValue = newPath
            a.damping = 20; a.stiffness = 260; a.mass = 1
            a.duration = min(a.settlingDuration, 0.7)
            body.add(a, forKey: "morph")
        }
        shape = r
        isVisibleShape = visible

        // Contents: mark at the left, meter at the right, text in its own row under the notch (or inline).
        let rowY = r.minY + 8
        let iconY = r.maxY - compactHeight / 2
        let iconX = g.hasNotch ? r.minX + 22 : r.minX + 16
        let contentsOn = visible
        CATransaction.begin()
        CATransaction.setAnimationDuration(animated ? 0.22 : 0)
        for l in [mark, ring, check] { l.position = CGPoint(x: iconX, y: iconY) }
        let showMark = contentsOn && phase != .thinking && phase != .done
        mark.opacity = showMark ? 1 : 0
        mark.fillColor = (listening || phase == .hearing || phase == .speaking || phase == .acting ? Overlay.accent : NSColor(white: 1, alpha: phase == .warn ? 1 : 0.85)).cgColor
        if phase == .warn { mark.fillColor = Overlay.warn.cgColor }
        ring.opacity = contentsOn && phase == .thinking ? 1 : 0
        check.opacity = contentsOn && phase == .done ? 1 : 0
        let meterOn = contentsOn && (listening || phase == .hearing)
        let meterX = r.maxX - (g.hasNotch ? 22 : 16) - 16
        for (i, b) in bars.enumerated() {
            b.opacity = meterOn ? 1 : 0
            b.position = CGPoint(x: meterX + CGFloat(i) * 5 + 1.25, y: iconY)
        }
        label.opacity = row && visible ? 1 : 0
        label.string = attributed
        if g.hasNotch {
            label.frame = CGRect(x: r.minX + 18, y: rowY, width: r.width - 36, height: 18)
        } else {
            label.frame = CGRect(x: r.minX + 18, y: rowY, width: r.width - 36, height: 18)
        }
        CATransaction.commit()

        ring.removeAnimation(forKey: "spin")
        if phase == .thinking {
            let s = CABasicAnimation(keyPath: "transform.rotation.z")
            s.fromValue = 0; s.toValue = -Double.pi * 2; s.duration = 0.9; s.repeatCount = .infinity
            ring.add(s, forKey: "spin")
        }
        mark.removeAnimation(forKey: "breathe")
        // Only while the mark is showing: an animation on a hidden layer would show it anyway (a lone purple mark).
        if listening && phase == .listening && showMark {
            let b = CABasicAnimation(keyPath: "opacity")
            b.fromValue = 1; b.toValue = 0.45; b.duration = 1.1; b.autoreverses = true; b.repeatCount = .infinity
            mark.add(b, forKey: "breathe")
        }
        if phase == .done, animated {
            let a = CABasicAnimation(keyPath: "strokeEnd")
            a.fromValue = 0; a.toValue = 1; a.duration = 0.3
            check.add(a, forKey: "draw")
        }
        if !meterOn { level(0) }
    }

    func setCaption(_ text: String, spokenUpTo n: Int) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        label.string = IslandView.line(text, detail: "", spokenUpTo: n, phase: .speaking)
        CATransaction.commit()
    }

    /// Microphone level 0...1: four bars, the middle ones tallest.
    func level(_ v: Double) {
        let weights: [CGFloat] = [0.55, 1, 0.8, 0.45]
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.08)
        for (i, b) in bars.enumerated() {
            let h = 3 + CGFloat(min(max(v, 0), 1)) * 12 * weights[i]
            b.bounds = CGRect(x: 0, y: 0, width: 2.5, height: h)
        }
        CATransaction.commit()
    }

    static func line(_ text: String, detail: String, spokenUpTo n: Int, phase: Island.Phase) -> NSAttributedString {
        let s = NSMutableAttributedString()
        let bright = NSColor(white: 1, alpha: 0.95), dim = NSColor(white: 1, alpha: 0.45)
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.lineBreakMode = .byTruncatingHead
        if phase == .speaking {
            let cut = text.index(text.startIndex, offsetBy: min(max(n, 0), text.count))
            s.append(NSAttributedString(string: String(text[..<cut]), attributes: [.font: font, .foregroundColor: bright]))
            s.append(NSAttributedString(string: String(text[cut...]), attributes: [.font: font, .foregroundColor: dim]))
        } else {
            let color: NSColor = phase == .warn ? Overlay.warn : bright
            s.append(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color]))
            if !detail.isEmpty {
                s.append(NSAttributedString(string: "  " + detail, attributes: [.font: detailFont, .foregroundColor: dim]))
            }
        }
        s.addAttribute(.paragraphStyle, value: para, range: NSRange(location: 0, length: s.length))
        return s
    }
}
