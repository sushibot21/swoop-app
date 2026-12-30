import AppKit
import QuartzCore
import SwoopCore

/// The on-screen companion: a cursor that flies to the target, a ring around it, and a bubble
/// with what it heard, what it is doing and how long it took. Click-through, on every Space,
/// hidden from screen capture by default so it never ends up in the model's screenshots.
final class Overlay {
    enum Style { case act, dry, listen, info, warn, think, done, error, stopped, point }

    static let accent = NSColor(srgbRed: 0.48, green: 0.38, blue: 1.0, alpha: 1)   // #7B61FF
    static let warn = NSColor(srgbRed: 1.0, green: 0.62, blue: 0.2, alpha: 1)

    private var panes: [(screen: NSScreen, window: NSPanel, view: OverlayView)] = []
    private var hideWork: DispatchWorkItem?
    private weak var active: OverlayView?
    private var lastPoint: CGPoint = .zero
    private var lastActAt = Date.distantPast
    private let config: Config
    /// The status island at the top centre. When it is on, status goes there and the cursor only marks places.
    var island: Island?
    private var inkClock: CFTimeInterval = 0
    private var inkFade: DispatchWorkItem?
    private var lastInkAt = Date.distantPast   // main thread
    private let inkLock = NSLock()
    private var _inkShown = false
    /// Any thread: something Swoop drew is on screen.
    var inkShown: Bool { inkLock.withLock { _inkShown } }
    private func setInkShown(_ v: Bool) { inkLock.withLock { _inkShown = v } }

    init(config: Config) { self.config = config }

    var islandOn: Bool { island != nil && config.island }

    static func phase(_ s: Style) -> Island.Phase {
        switch s {
        case .listen: return .hearing
        case .think: return .thinking
        case .done: return .done
        case .warn, .error: return .warn
        case .act, .dry, .point, .info, .stopped: return .acting
        }
    }

    func setup() {
        rebuild()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.rebuild()
        }
    }

    private func rebuild() {
        panes.forEach { $0.window.orderOut(nil) }
        panes = NSScreen.screens.map { screen in
            let w = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            w.isOpaque = false
            w.backgroundColor = .clear
            w.hasShadow = false
            w.ignoresMouseEvents = true
            w.level = .screenSaver
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            w.sharingType = config.overlayInScreenshots ? .readOnly : .none
            let v = OverlayView(frame: NSRect(origin: .zero, size: screen.frame.size), scale: screen.backingScaleFactor)
            v.ink.screenFrame = screen.frame
            v.bubbleEnabled = !islandOn
            w.contentView = v
            w.orderFrontRegardless()
            return (screen, w, v)
        }
    }

    func updateSharing() {
        DispatchQueue.main.async { self.panes.forEach { $0.window.sharingType = self.config.overlayInScreenshots ? .readOnly : .none } }
        island?.updateSharing()
    }

    /// The island was switched on or off.
    func applyIsland() {
        DispatchQueue.main.async {
            self.panes.forEach { $0.view.bubbleEnabled = !self.islandOn }
            self.island?.settle()
        }
    }

    // MARK: Coordinates

    static var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    /// Global top-left (Accessibility) -> Cocoa global bottom-left.
    static func cocoa(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x, y: primaryHeight - p.y) }

    static var mouseTopLeft: CGPoint {
        let m = NSEvent.mouseLocation
        return CGPoint(x: m.x, y: primaryHeight - m.y)
    }

    private func pane(for p: CGPoint) -> (NSScreen, OverlayView)? {
        let c = Overlay.cocoa(p)
        if let hit = panes.first(where: { NSMouseInRect(c, $0.screen.frame, false) }) { return (hit.screen, hit.view) }
        return panes.first.map { ($0.screen, $0.view) }
    }

    private func local(_ p: CGPoint, in screen: NSScreen) -> CGPoint {
        let c = Overlay.cocoa(p)
        return CGPoint(x: c.x - screen.frame.minX, y: c.y - screen.frame.minY)
    }

    private func localRect(_ r: CGRect, in screen: NSScreen) -> CGRect {
        let bl = local(CGPoint(x: r.minX, y: r.maxY), in: screen)
        return CGRect(x: bl.x, y: bl.y, width: r.width, height: r.height)
    }

    // MARK: API (any thread)

    func listening(_ text: String = "Listening") {
        if islandOn { island?.show(text, phase: .hearing, hold: nil); return }
        DispatchQueue.main.async {
            let p = Overlay.mouseTopLeft
            self.show(point: CGPoint(x: p.x + 18, y: p.y + 20), rect: nil, title: text, detail: nil, style: .listen, fly: false)
        }
    }

    func partial(_ text: String) {
        if islandOn { island?.show(text.isEmpty ? "Listening" : text, phase: .hearing, hold: nil); return }
        DispatchQueue.main.async {
            guard let v = self.active else { return }
            v.setBubble(title: text.isEmpty ? "Listening" : text, detail: nil, style: .listen)
        }
    }

    /// Fly to a target and show what is happening there.
    func act(_ title: String, detail: String? = nil, at point: CGPoint, rect: CGRect? = nil, style: Style = .act, hold: Double = 2.2) {
        if islandOn { island?.show(title, detail: detail, phase: Overlay.phase(style), hold: max(hold, 1.6)) }
        DispatchQueue.main.async {
            self.lastActAt = Date()
            self.show(point: point, rect: rect, title: title, detail: detail, style: style, fly: true)
            self.scheduleHide(hold)
        }
    }

    /// Update the bubble where the companion is (or near the pointer).
    func message(_ title: String, detail: String? = nil, style: Style = .info, hold: Double = 2.5) {
        DebugLog.note("show", "\(style) \(title)\(detail.map { " \u{00B7} " + $0 } ?? "")")
        if islandOn { island?.show(title, detail: detail, phase: Overlay.phase(style), hold: hold); return }
        DispatchQueue.main.async {
            let p = self.active == nil ? CGPoint(x: Overlay.mouseTopLeft.x + 14, y: Overlay.mouseTopLeft.y + 18) : self.lastPoint
            self.show(point: p, rect: nil, title: title, detail: detail, style: style, fly: false)
            self.scheduleHide(hold)
        }
    }

    /// Hands-free: what is being heard right now, near the pointer, unless an action was just shown.
    func hearing(_ text: String) {
        if islandOn { island?.show(text, phase: .hearing, hold: 1.8); return }
        DispatchQueue.main.async {
            guard Date().timeIntervalSince(self.lastActAt) > 0.9 else { return }
            let p = Overlay.mouseTopLeft
            self.show(point: CGPoint(x: p.x + 18, y: p.y + 20), rect: nil, title: text, detail: nil, style: .listen, fly: false)
            self.scheduleHide(1.6)
        }
    }

    /// Numbers on tied controls, for "which one?".
    func badges(_ frames: [CGRect]) {
        DispatchQueue.main.async {
            guard let first = frames.first, let (screen, view) = self.pane(for: CGPoint(x: first.midX, y: first.midY)) else { return }
            let pts = frames.map { self.local(CGPoint(x: $0.minX + 2, y: $0.minY + 2), in: screen) }
            view.showBadges(pts)
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) { view.clearBadges() }
        }
    }

    func clearBadges() {
        DispatchQueue.main.async { self.panes.forEach { $0.view.clearBadges() } }
    }

    /// Microphone level while listening, 0...1.
    func level(_ v: Double) {
        island?.level(v)
        DispatchQueue.main.async { self.active?.level(v) }
    }

    func detail(_ text: String) {
        DispatchQueue.main.async { self.active?.setDetail(text) }
    }

    // MARK: Ink

    /// Draw a mark by hand at a control (global top-left rect) or a point (a rect of zero size). The cursor goes there and
    /// traces the pen; marks queue so each finishes before the next starts. Ink stays until the next request, a click, or 3 minutes.
    func ink(_ shape: InkShape, rect r: CGRect, text: String?, color: String?, caption: String?, cursor: Bool = true) {
        DispatchQueue.main.async {
            guard let (screen, view) = self.pane(for: CGPoint(x: r.midX, y: r.midY)) else { return }
            let lr = r.width < 1 && r.height < 1 ? CGRect(origin: self.local(r.origin, in: screen), size: .zero) : self.localRect(r, in: screen)
            let now = CACurrentMediaTime()
            let start = max(now, self.inkClock)
            self.inkClock = start + 1.1   // held for this mark until it starts and knows its real length
            let go = { [weak self] in
                guard let self else { return }
                self.hideWork?.cancel()
                if let a = self.active, a !== view { a.fade(out: true) }
                self.active = view
                self.lastPoint = CGPoint(x: r.midX, y: r.midY)
                self.lastInkAt = Date()
                self.setInkShown(true)
                let t = view.drawInk(shape, rect: lr, text: text, color: color, caption: self.islandOn ? nil : caption, cursor: cursor)
                self.inkClock = CACurrentMediaTime() + t + 0.08
                if let caption, self.islandOn { self.island?.show(caption, phase: .acting, hold: max(2.5, t + 1.8)) }
                self.scheduleHide(t + 2.2)   // the cursor leaves; the ink stays
                self.scheduleInkFade(180)
            }
            if start - now > 0.01 { DispatchQueue.main.asyncAfter(deadline: .now() + (start - now), execute: go) } else { go() }
        }
    }

    func eraseInk() {
        DispatchQueue.main.async {
            self.inkFade?.cancel()
            self.inkClock = 0
            self.panes.forEach { $0.view.ink.erase() }
            self.setInkShown(false)
        }
    }

    /// Erase only if every mark is older than this (a request never wipes what it drew itself).
    func eraseInk(drawnBefore date: Date) {
        DispatchQueue.main.async {
            guard self.hasInk, self.lastInkAt < date else { return }
            self.eraseInk()
        }
    }

    /// Main thread.
    var hasInk: Bool { panes.contains { $0.view.ink.hasInk } }

    private func scheduleInkFade(_ s: Double) {
        inkFade?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.panes.forEach { $0.view.ink.erase() }; self?.setInkShown(false) }
        inkFade = w
        DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: w)
    }

    func hide(after s: Double = 0) {
        if islandOn { island?.settle(after: s) }
        DispatchQueue.main.async { self.scheduleHide(s) }
    }

    // MARK: Main-thread internals

    private func show(point: CGPoint, rect: CGRect?, title: String, detail: String?, style: Style, fly: Bool) {
        hideWork?.cancel()
        guard let (screen, view) = pane(for: point) else { return }
        if let a = active, a !== view { a.fade(out: true) }
        let lp = local(point, in: screen)
        let lr = rect.map { localRect($0, in: screen) }
        view.present(at: lp, ring: lr, title: title, detail: detail, style: style, fly: fly && active === view)
        active = view
        lastPoint = point
    }

    private func scheduleHide(_ s: Double) {
        hideWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.active?.fade(out: true); self?.active = nil }
        hideWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: w)
    }
}

/// Layer-backed drawing for one screen. Bottom-left coordinates (not flipped).
final class OverlayView: NSView {
    private let root = CALayer()
    private let ring = CAShapeLayer()
    private let buddy: Buddy
    private let bubble = CALayer()
    private let titleLayer = CATextLayer()
    private let detailLayer = CATextLayer()
    private let dot = CALayer()
    private let scale: CGFloat
    private var tip = CGPoint.zero
    private var visible = false
    private var landing: DispatchWorkItem?
    private var badgeLayers: [CALayer] = []
    let ink: InkCanvas
    /// Off while the island shows status: the cursor then only marks where things happen.
    var bubbleEnabled = true

    private static let titleFont = NSFont.systemFont(ofSize: 13, weight: .semibold)
    private static let detailFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)

    init(frame: NSRect, scale: CGFloat) {
        self.scale = scale
        self.buddy = Buddy(scale: scale)
        self.ink = InkCanvas(scale: scale)
        super.init(frame: frame)
        wantsLayer = true
        layer = CALayer()
        ink.layer.frame = bounds
        layerUsesCoreImageFilters = true   // answer labels come into focus out of a blur
        layer?.addSublayer(ink.layer)
        layer?.addSublayer(root)
        root.frame = bounds
        root.opacity = 0

        ring.fillColor = Overlay.accent.withAlphaComponent(0.10).cgColor
        ring.strokeColor = Overlay.accent.cgColor
        ring.lineWidth = 2
        ring.opacity = 0
        root.addSublayer(ring)

        root.addSublayer(buddy.rig)

        bubble.backgroundColor = NSColor(white: 0.05, alpha: 0.92).cgColor
        bubble.cornerRadius = 12
        bubble.cornerCurve = .continuous
        bubble.borderColor = NSColor(white: 1, alpha: 0.08).cgColor
        bubble.borderWidth = 1
        bubble.shadowColor = NSColor.black.cgColor
        bubble.shadowOpacity = 0.3
        bubble.shadowRadius = 12
        bubble.shadowOffset = CGSize(width: 0, height: -4)
        root.addSublayer(bubble)

        for t in [titleLayer, detailLayer] {
            t.contentsScale = scale
            t.isWrapped = true
            t.truncationMode = .end
            t.alignmentMode = .left
            bubble.addSublayer(t)
        }
        titleLayer.font = OverlayView.titleFont
        titleLayer.fontSize = 13
        titleLayer.foregroundColor = NSColor.white.cgColor
        detailLayer.font = OverlayView.detailFont
        detailLayer.fontSize = 11
        detailLayer.foregroundColor = NSColor(white: 1, alpha: 0.55).cgColor

        dot.bounds = CGRect(x: 0, y: 0, width: 8, height: 8)
        dot.cornerRadius = 4
        dot.backgroundColor = Overlay.accent.cgColor
        bubble.addSublayer(dot)
    }

    required init?(coder: NSCoder) { fatalError() }

    static func mood(_ s: Overlay.Style) -> Mood {
        switch s {
        case .act: return .working
        case .dry: return .curious
        case .listen: return .listening
        case .info: return .idle
        case .warn: return .worried
        case .think: return .thinking
        case .done: return .happy
        case .error: return .sad
        case .stopped: return .sleepy
        case .point: return .idle
        }
    }

    func level(_ v: Double) { buddy.level(v) }

    func showBadges(_ points: [CGPoint]) {
        clearBadges()
        for (i, p) in points.enumerated() {
            let b = CALayer()
            b.bounds = CGRect(x: 0, y: 0, width: 22, height: 22)
            b.cornerRadius = 11
            b.backgroundColor = Overlay.accent.cgColor
            b.borderColor = NSColor.white.cgColor
            b.borderWidth = 1.5
            b.position = CGPoint(x: p.x + 4, y: p.y - 4)
            b.shadowColor = NSColor.black.cgColor; b.shadowOpacity = 0.3; b.shadowRadius = 4
            let t = CATextLayer()
            t.string = "\(i + 1)"
            t.font = NSFont.systemFont(ofSize: 12, weight: .bold)
            t.fontSize = 12
            t.alignmentMode = .center
            t.foregroundColor = NSColor.white.cgColor
            t.contentsScale = scale
            t.frame = CGRect(x: 0, y: 3, width: 22, height: 16)
            b.addSublayer(t)
            layer?.addSublayer(b)
            badgeLayers.append(b)
            let pop = CABasicAnimation(keyPath: "transform.scale")
            pop.fromValue = 0.4; pop.toValue = 1; pop.duration = 0.16
            b.add(pop, forKey: "pop")
        }
    }

    func clearBadges() {
        badgeLayers.forEach { $0.removeFromSuperlayer() }
        badgeLayers = []
    }

    func present(at p: CGPoint, ring r: CGRect?, title: String, detail: String?, style: Overlay.Style, fly: Bool) {
        landing?.cancel()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let from = (buddy.rig.presentation() ?? buddy.rig).position
        buddy.rig.position = p
        tip = p
        let tint: NSColor = (style == .warn || style == .error) ? Overlay.warn : Overlay.accent
        if let r {
            let rr = r.insetBy(dx: -4, dy: -4)
            ring.path = CGPath(roundedRect: rr, cornerWidth: 8, cornerHeight: 8, transform: nil)
            ring.lineDashPattern = style == .dry ? [5, 4] : nil
            ring.strokeColor = tint.cgColor
            ring.fillColor = tint.withAlphaComponent(0.10).cgColor
            ring.opacity = 1
        } else {
            ring.opacity = 0
        }
        layoutBubble(title: title, detail: detail, style: style)
        root.opacity = 1
        CATransaction.commit()

        let mood = OverlayView.mood(style)
        let distance = hypot(from.x - p.x, from.y - p.y)
        if fly && visible && distance > 2 {
            let spring = CASpringAnimation(keyPath: "position")
            spring.fromValue = NSValue(point: from)
            spring.toValue = NSValue(point: p)
            spring.damping = 22
            spring.stiffness = 300
            spring.mass = 1
            spring.duration = min(0.65, spring.settlingDuration)
            buddy.rig.add(spring, forKey: "fly")
            buddy.set(mood == .idle ? .working : mood)
            buddy.fly(dx: p.x - from.x, dy: p.y - from.y, duration: spring.duration * 0.8)
            let b = CABasicAnimation(keyPath: "position")
            b.fromValue = NSValue(point: CGPoint(x: bubble.position.x - (p.x - from.x), y: bubble.position.y - (p.y - from.y)))
            b.toValue = NSValue(point: bubble.position)
            b.duration = spring.duration * 0.75
            b.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
            bubble.add(b, forKey: "fly")
            // Land: squish + ripple for real actions, then settle into the mood.
            let land = DispatchWorkItem { [weak self] in
                guard let self else { return }
                if style == .act { self.buddy.click(rippleIn: self.root, at: p) }
                self.buddy.set(style == .act ? .idle : mood, gaze: .zero)
            }
            landing = land
            DispatchQueue.main.asyncAfter(deadline: .now() + spring.duration * 0.55, execute: land)
        } else {
            if !visible {
                let pop = CABasicAnimation(keyPath: "transform.scale")
                pop.fromValue = 0.85; pop.toValue = 1; pop.duration = 0.18
                pop.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
                bubble.add(pop, forKey: "pop")
                let appear = CABasicAnimation(keyPath: "opacity")
                appear.fromValue = 0; appear.toValue = 1; appear.duration = 0.15
                buddy.rig.add(appear, forKey: "appear")
            }
            buddy.set(mood)
            if style == .act {
                let land = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.buddy.click(rippleIn: self.root, at: p)
                    self.buddy.set(.idle)
                }
                landing = land
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: land)
            }
        }
        if r != nil {
            let a = CABasicAnimation(keyPath: "opacity")
            a.fromValue = 0; a.toValue = 1; a.duration = 0.15
            ring.add(a, forKey: "in")
        }
        setListening(style == .listen)
        visible = true
    }

    func setBubble(title: String, detail: String?, style: Overlay.Style) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        layoutBubble(title: title, detail: detail, style: style)
        CATransaction.commit()
    }

    func setDetail(_ text: String) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        layoutBubble(title: (titleLayer.string as? String) ?? "", detail: text, style: dot.isHidden ? .info : .listen)
        CATransaction.commit()
    }

    private func layoutBubble(title: String, detail: String?, style: Overlay.Style) {
        let maxW: CGFloat = 340
        let padX: CGFloat = 12, padY: CGFloat = 9
        let dotW: CGFloat = style == .listen ? 16 : 0
        let tSize = (title as NSString).boundingRect(with: CGSize(width: maxW - dotW, height: 60), options: [.usesLineFragmentOrigin],
                                                     attributes: [.font: OverlayView.titleFont]).size
        let d = detail ?? ""
        let dSize = d.isEmpty ? .zero : (d as NSString).boundingRect(with: CGSize(width: maxW, height: 30), options: [.usesLineFragmentOrigin],
                                                                     attributes: [.font: OverlayView.detailFont]).size
        let w = ceil(max(tSize.width + dotW, dSize.width)) + padX * 2
        let h = ceil(min(tSize.height, 52)) + (d.isEmpty ? 0 : ceil(dSize.height) + 2) + padY * 2
        // Beside the character, like a speech bubble; kept on screen.
        var x = tip.x + 44, y = tip.y - 20 - h / 2
        if x + w > bounds.width - 8 { x = tip.x - w - 12 }
        y = max(8, min(y, bounds.height - h - 8))
        bubble.bounds = CGRect(x: 0, y: 0, width: w, height: h)
        bubble.position = CGPoint(x: x + w / 2, y: y + h / 2)
        titleLayer.string = title
        titleLayer.frame = CGRect(x: padX + dotW, y: h - padY - ceil(min(tSize.height, 52)), width: w - padX * 2 - dotW, height: ceil(min(tSize.height, 52)) + 1)
        detailLayer.string = d
        detailLayer.frame = CGRect(x: padX, y: padY - 1, width: w - padX * 2, height: ceil(dSize.height) + 1)
        detailLayer.isHidden = d.isEmpty
        dot.position = CGPoint(x: padX + 4, y: h - padY - 8)
        dot.isHidden = style != .listen
        bubble.isHidden = !bubbleEnabled || title.isEmpty
    }

    /// Draw one mark, with the companion travelling to the pen's start and then following the pen. Returns its length.
    func drawInk(_ shape: InkShape, rect r: CGRect, text: String?, color: String?, caption: String?, cursor: Bool = true) -> Double {
        // Swoop's own replies come without the companion: it would sit on the words.
        guard cursor else { return ink.mark(shape, rect: r, text: text, color: color, delay: 0).duration }
        let from = (buddy.rig.presentation() ?? buddy.rig).position
        let lead: Double = visible && hypot(from.x - r.midX, from.y - r.midY) > 4 ? 0.42 : 0.08
        let (route, d) = ink.mark(shape, rect: r, text: text, color: color, delay: lead)
        guard let start = route.first, let end = route.last else { return lead + d }
        present(at: start, ring: nil, title: caption ?? "", detail: nil, style: .point, fly: true)
        landing?.cancel()
        if route.count > 1 {
            let k = CAKeyframeAnimation(keyPath: "position")
            k.path = InkPaths.polyline(route)
            k.calculationMode = .paced
            k.beginTime = CACurrentMediaTime() + lead
            k.duration = d
            k.fillMode = .forwards
            k.isRemovedOnCompletion = false
            buddy.rig.add(k, forKey: "trace")
            buddy.set(.working)
        }
        let done = DispatchWorkItem { [weak self] in
            guard let self else { return }
            CATransaction.begin(); CATransaction.setDisableActions(true)
            self.buddy.rig.position = end
            self.tip = end
            CATransaction.commit()
            self.buddy.rig.removeAnimation(forKey: "trace")
            self.buddy.set(.happy)
        }
        landing = done
        DispatchQueue.main.asyncAfter(deadline: .now() + lead + d, execute: done)
        return lead + d
    }

    private func setListening(_ on: Bool) {
        dot.removeAnimation(forKey: "pulse")
        guard on else { return }
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = 1; a.toValue = 0.25; a.duration = 0.55
        a.autoreverses = true; a.repeatCount = .infinity
        dot.add(a, forKey: "pulse")
    }

    func fade(out: Bool) {
        guard visible else { return }
        visible = false
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = root.presentation()?.opacity ?? 1
        a.toValue = 0
        a.duration = 0.25
        CATransaction.begin(); CATransaction.setDisableActions(true)
        root.opacity = 0
        CATransaction.commit()
        root.add(a, forKey: "fade")
        setListening(false)
    }
}
