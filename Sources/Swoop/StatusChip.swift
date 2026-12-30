import AppKit
import QuartzCore
import CoreImage
import SwoopCore

/// Swoop's status while it is listening or working: a living blossom with a pill under it and a stop button, plus a
/// one-line caption of the step under way. The pill says "Listening", then your words as you say them, then "Working".
/// Click the blossom to stop listening (or start again while it works). The pill and caption stand out from the page
/// behind them: white with black text on a dark page, black with white text on a light one.
/// It sits just under the notch; drag it to the top left or top right corner if it covers something, and it stays
/// there. Hidden whenever Swoop is idle.
///
/// Motion (studied frame by frame from Skydive, implemented from scratch here):
/// - the blossom breathes and turns slowly; it lights from slate to cyan as you speak and while it works
///   (fast attack, slow release, so it brightens on a word and dims gently in pauses);
/// - it comes down out of the notch on a critically damped spring (response 0.38 s, no bounce), growing a little out of a
///   soft blur, the pill 50 ms behind; it leaves back up into the notch the same way, a little quicker;
/// - a new word in the pill crossfades while the pill's width springs to fit;
/// - Reduce Motion: no turning or breathing, plain fades.
final class StatusChip {
    enum State: Equatable { case hidden, listening, hearing(String), working(String) }

    private let config: Config
    private var panel: NSPanel?
    private var view: ChipView?
    private(set) var state: State = .hidden
    var onStop: (() -> Void)?
    var onToggle: (() -> Void)?
    private var toneAsked = 0.0
    private var toneWork: Task<Void, Never>?

    static let size = NSSize(width: 340, height: 122)

    /// Posted (any thread is fine: observed on main) when you thank or praise Swoop: the character is happy.
    static let cheer = Notification.Name("SwoopCheer")

    init(config: Config) { self.config = config }

    /// Main thread.
    func set(_ s: State) {
        guard s != state else { return }
        let was = state
        state = s
        if s == .hidden {
            view?.leave { [weak self] in
                guard let self, self.state == .hidden else { return }
                self.panel?.orderOut(nil)
            }
            return
        }
        if panel == nil { build() }
        guard let p = panel, let v = view else { return }
        if was == .hidden {
            p.setFrame(frame(for: config.chipAnchor), display: false)
            p.orderFrontRegardless()
            v.enter(s)
            sampleTone(force: true)
        } else {
            v.apply(s, animated: true)
        }
    }

    /// Mic level 0...1 while listening: the blossom brightens with your voice.
    func level(_ v: Double) { view?.level(v) }

    /// The character in the chip (nil until it has been shown).
    var face: Face? { view?.face }
    /// For --chip-stop-test: the panel and the stop button's middle in window coordinates.
    var testPanel: NSPanel? { panel }
    var testStopPoint: NSPoint? { view?.stopCenter }

    /// The step under way, under the pill (nil hides it).
    func caption(_ text: String?) {
        if text != nil { sampleTone(force: false) }
        view?.caption(text)
    }

    /// Looks at the page behind the chip (Swoop's own windows left out) and sets the pill's tone to stand out from it.
    /// When it appears, when the front app changes, and with captions at most every 1.5 s: a one-off capture each time.
    func sampleTone(force: Bool) {
        guard let p = panel, state != .hidden else { return }
        let now = CACurrentMediaTime()
        if !force && now - toneAsked < 1.5 { return }
        toneAsked = now
        // What sits behind the pill and the caption: the lower part of the chip.
        let r = CGRect(x: p.frame.midX - 130, y: p.frame.minY + 10, width: 260, height: 70)
        let global = Backdrop.topLeft(r)
        toneWork?.cancel()
        toneWork = Task { [weak self] in
            guard let light = await Backdrop.isLight(global), !Task.isCancelled else { return }
            DispatchQueue.main.async { self?.view?.setTone(light: light) }
        }
    }

    func updateSharing() { panel?.sharingType = config.overlayInScreenshots ? .readOnly : .none }

    var anchoredCentre: Bool { config.chipAnchor == "center" }

    private func frame(for anchor: String) -> NSRect {
        guard let screen = NSScreen.screens.first else { return .zero }
        let menuBar = max(screen.frame.maxY - screen.visibleFrame.maxY, 24)
        let y = screen.frame.maxY - menuBar - StatusChip.size.height - 2
        let x: CGFloat
        switch anchor {
        case "left": x = screen.frame.minX + 4
        case "right": x = screen.frame.maxX - StatusChip.size.width - 4
        default: x = screen.frame.midX - StatusChip.size.width / 2
        }
        return NSRect(x: x, y: y, width: StatusChip.size.width, height: StatusChip.size.height)
    }

    private func build() {
        let p = NSPanel(contentRect: frame(for: config.chipAnchor), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.sharingType = config.overlayInScreenshots ? .readOnly : .none
        let v = ChipView(frame: NSRect(origin: .zero, size: StatusChip.size))
        v.onStop = { [weak self] in self?.onStop?() }
        v.onToggle = { [weak self] in self?.onToggle?() }
        v.onDrop = { [weak self] in self?.snap() }
        // Clicks pass through everywhere except the blossom and the pill.
        v.onHover = { [weak p] inside in if p?.ignoresMouseEvents == inside { p?.ignoresMouseEvents = !inside } }
        p.contentView = v
        panel = p
        view = v
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, let p = self.panel else { return }
            p.setFrame(self.frame(for: self.config.chipAnchor), display: true)
        }
        // A different app in front usually means a different page behind the chip.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { self?.sampleTone(force: true) }
        }
    }

    /// After a drag: the nearest of top left, top centre, top right.
    private func snap() {
        guard let p = panel, let screen = NSScreen.screens.first else { return }
        let x = p.frame.midX - screen.frame.minX, w = screen.frame.width
        let anchor = x < w / 3 ? "left" : (x > w * 2 / 3 ? "right" : "center")
        config.chipAnchor = anchor
        config.save()
        NSAnimationContext.runAnimationGroup({ c in
            c.duration = 0.32
            c.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
            p.animator().setFrame(frame(for: anchor), display: true)
        }, completionHandler: { [weak self] in self?.sampleTone(force: true) })
    }
}

/// The blossom, the pill, its stop button and the caption. Bottom-left coordinates.
final class ChipView: NSView {
    var onStop: (() -> Void)?
    var onToggle: (() -> Void)?
    var onDrop: (() -> Void)?
    var onHover: ((Bool) -> Void)?

    // Geometry (points, view coordinates).
    private let R: CGFloat = 26                      // blossom radius (Skydive's is about 55 pt across)
    private var orbCenter: CGPoint { CGPoint(x: bounds.midX, y: bounds.maxY - 2 - R) }
    private let pillHeight: CGFloat = 26

    // Layers.
    private let orbGroup = CALayer()                 // glow + blossom + rim + mark: scaled and blurred as one
    private let glow = CAShapeLayer()
    private let blossom = CALayer()                  // masked by the petal shape
    private let petals = CAShapeLayer()
    private let base = CAGradientLayer()
    private let core = CAGradientLayer()
    private let rim = CAShapeLayer()
    private let mark = CAShapeLayer()
    private let pillGroup = CALayer()
    private let pill = CALayer()
    private let label = CATextLayer()
    private let outgoing = CATextLayer()             // the word leaving during a swap
    private let sheen = CAGradientLayer()            // a soft highlight, upper left, like light on glass
    private let stopRing = CALayer()
    private let stopSquare = CALayer()
    private let captionBox = CALayer()               // the caption's rounded box
    private let captionLayer = CATextLayer()
    private let edge = CAShapeLayer()                // the white, blurry inner edge of the body
    private let glint = CAShapeLayer()               // the eyes' small white glints
    private let zees = [CAShapeLayer(), CAShapeLayer()]   // "z"s while it sleeps

    // The character: moods and a spring-driven pose (SwoopCore.Face), drawn every frame.
    private(set) lazy var face = Face(reduceMotion: reduceMotion)
    private(set) var pose = FacePose()
    var onMood: ((SwoopCore.Mood) -> Void)?
    private var lastMood: SwoopCore.Mood = .awake
    private var lastMouse = NSPoint.zero
    private var mouseMovedAt = 0.0

    // Motion state.
    private var ticker: Timer?
    private var last = CACurrentMediaTime()
    private var t: Double = 0
    private var rotation: Double = 0
    private var energy: Double = 0
    private var mic: Double = 0
    private var lightness: Double = 0                // 0: the blossom's colours for a dark page, 1: for a light one
    private var captionGen = 0
    private var working = false
    private var tickCount = 0
    private var captionHide: DispatchWorkItem?
    private var dragStart: NSPoint?
    private var dragged = false
    private var pressingStop = false
    private var pressingOrb = false
    private var pressedAt = 0.0
    private var hearing = false
    private let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    /// The page behind the chip is light (sampled from the screen; until then, the Mac's appearance).
    private var pageLight: Bool?
    private var dark: Bool { !(pageLight ?? Backdrop.appearanceLight) }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerUsesCoreImageFilters = true
        let s = NSScreen.main?.backingScaleFactor ?? 2
        guard let root = layer else { return }

        // Blossom group, centred on the orb so it scales from its middle.
        orbGroup.frame = CGRect(x: orbCenter.x - R * 2, y: orbCenter.y - R * 2, width: R * 4, height: R * 4)
        let local = CGRect(x: R, y: R, width: R * 2, height: R * 2)     // the blossom's box inside the group
        glow.frame = orbGroup.bounds
        glow.shadowOffset = .zero
        glow.shadowRadius = 6
        glow.shadowOpacity = 1
        orbGroup.addSublayer(glow)

        // The body fills the whole group, so a hop or a tilt never runs past its gradient.
        blossom.frame = orbGroup.bounds
        base.frame = blossom.bounds
        base.type = .radial
        base.startPoint = CGPoint(x: 0.5, y: 0.5)
        base.endPoint = CGPoint(x: 0.75, y: 0.75)
        blossom.addSublayer(base)
        core.frame = CGRect(x: 0, y: 0, width: R * 1.5, height: R * 1.5)
        core.type = .radial
        core.startPoint = CGPoint(x: 0.5, y: 0.5)
        core.endPoint = CGPoint(x: 1, y: 1)
        core.colors = [CGColor(gray: 1, alpha: 0.85), CGColor(gray: 1, alpha: 0)]
        blossom.addSublayer(core)
        sheen.frame = local
        sheen.type = .radial
        sheen.startPoint = CGPoint(x: 0.3, y: 0.78)
        sheen.endPoint = CGPoint(x: 0.95, y: 0.1)
        sheen.colors = [CGColor(gray: 1, alpha: 0.12), CGColor(gray: 1, alpha: 0)]
        blossom.addSublayer(sheen)
        // A white line along the outline, blurred and kept inside the body by the mask: the soft white edge.
        edge.frame = blossom.bounds
        edge.fillColor = nil
        edge.strokeColor = CGColor(gray: 1, alpha: 0.9)
        edge.lineWidth = 7
        edge.filters = [CIFilter(name: "CIGaussianBlur", parameters: [kCIInputRadiusKey: 3.2])].compactMap { $0 }
        blossom.addSublayer(edge)
        petals.frame = blossom.bounds
        blossom.mask = petals
        orbGroup.addSublayer(blossom)

        rim.frame = orbGroup.bounds
        rim.fillColor = nil
        rim.lineWidth = 1.2
        orbGroup.addSublayer(rim)

        // The eyes (where the pointer mark used to be) and their glints.
        mark.frame = orbGroup.bounds
        mark.lineWidth = 0
        orbGroup.addSublayer(mark)
        glint.frame = orbGroup.bounds
        glint.fillColor = CGColor(gray: 1, alpha: 0.9)
        orbGroup.addSublayer(glint)
        for z in zees {
            z.frame = orbGroup.bounds
            z.fillColor = nil
            z.lineWidth = 1.3; z.lineCap = .round; z.lineJoin = .round
            z.strokeColor = CGColor(srgbRed: 0.86, green: 0.8, blue: 1, alpha: 1)
            z.opacity = 0
            orbGroup.addSublayer(z)
        }
        [glow, blossom, rim, mark, base, core, petals, sheen, edge, glint].forEach { $0.contentsScale = s }
        zees.forEach { $0.contentsScale = s }
        NotificationCenter.default.addObserver(forName: StatusChip.cheer, object: nil, queue: .main) { [weak self] _ in
            self?.face.cheer()
        }

        // Pill behind the blossom, its top tucked under the lower petals.
        pillGroup.frame = bounds
        pill.cornerRadius = pillHeight / 2
        pill.cornerCurve = .continuous
        pill.masksToBounds = true          // words never spill past the pill while its width springs
        pill.borderWidth = 0.5
        pillGroup.addSublayer(pill)
        label.contentsScale = s
        label.font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
        label.fontSize = 12.5
        label.alignmentMode = .left
        label.truncationMode = .end
        pill.addSublayer(label)
        outgoing.contentsScale = s
        outgoing.font = label.font; outgoing.fontSize = 12.5
        outgoing.alignmentMode = .left
        outgoing.opacity = 0
        pill.addSublayer(outgoing)
        stopRing.bounds = CGRect(x: 0, y: 0, width: 18, height: 18)
        stopRing.cornerRadius = 9
        pill.addSublayer(stopRing)
        stopSquare.bounds = CGRect(x: 0, y: 0, width: 6.5, height: 6.5)
        stopSquare.cornerRadius = 1.6
        stopSquare.position = CGPoint(x: 9, y: 9)
        stopRing.addSublayer(stopSquare)
        root.addSublayer(pillGroup)
        root.addSublayer(orbGroup)

        // The caption: one line in its own rounded box under the pill.
        captionBox.cornerRadius = 11
        captionBox.cornerCurve = .continuous
        captionBox.borderWidth = 0.5
        captionBox.opacity = 0
        captionLayer.contentsScale = s
        captionLayer.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        captionLayer.fontSize = 12
        captionLayer.alignmentMode = .center
        captionLayer.truncationMode = .end
        captionBox.addSublayer(captionLayer)
        root.addSublayer(captionBox)
        layoutCaption("")

        layoutPill(text: "Listening", animated: false)
        applyColors()
        drawFrame()
        toolTip = "Click the blossom to stop listening. The round button stops everything. Drag the pill to a top corner if it covers something."
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    // MARK: States

    func enter(_ s: StatusChip.State) {
        lightness = dark ? 0 : 1
        apply(s, animated: false)
        startTicker()
        let now = CACurrentMediaTime()
        if reduceMotion {
            fade(orbGroup, from: 0, to: 1, duration: 0.2, at: now)
            fade(pillGroup, from: 0, to: 1, duration: 0.2, at: now)
            return
        }
        // Out of the notch, the way Apple moves things: down a few points, growing a little, out of a soft blur, on a
        // critically damped spring (no bounce). The pill follows 50 ms later on the same spring.
        let out = ChipView.notchward(10, scale: 0.86)
        orbGroup.add(ChipView.spring("transform", from: NSValue(caTransform3D: out), to: NSValue(caTransform3D: CATransform3DIdentity),
                                     response: 0.38, at: now), forKey: "enter")
        fade(orbGroup, from: 0, to: 1, duration: 0.2, at: now)
        blur(orbGroup, from: 6, to: 0, duration: 0.26, at: now)

        pillGroup.add(ChipView.spring("transform", from: NSValue(caTransform3D: ChipView.notchward(8, scale: 0.96)),
                                      to: NSValue(caTransform3D: CATransform3DIdentity), response: 0.38, at: now + 0.05), forKey: "enter")
        fade(pillGroup, from: 0, to: 1, duration: 0.2, at: now + 0.05)
        blur(pillGroup, from: 4, to: 0, duration: 0.22, at: now + 0.05)
    }

    func leave(_ done: @escaping () -> Void) {
        caption(nil)
        hearing = false
        let now = CACurrentMediaTime()
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            self?.stopTicker()
            done()
        }
        if reduceMotion {
            fade(orbGroup, from: 1, to: 0, duration: 0.2, at: now, keep: true)
            fade(pillGroup, from: 1, to: 0, duration: 0.2, at: now, keep: true)
        } else {
            // Back the way it came, into the notch, a little quicker: the pill tucks up under the blossom first, then
            // the blossom rises and goes. Each starts from where it is on screen, so a quick on-off never jumps.
            let pillNow = pillGroup.presentation()?.transform ?? CATransform3DIdentity
            let orbNow = orbGroup.presentation()?.transform ?? CATransform3DIdentity
            pillGroup.add(ChipView.spring("transform", from: NSValue(caTransform3D: pillNow), to: NSValue(caTransform3D: ChipView.notchward(8, scale: 0.96)),
                                          response: 0.26, at: now, keep: true), forKey: "leave")
            fade(pillGroup, from: pillGroup.presentation()?.opacity ?? 1, to: 0, duration: 0.14, at: now, keep: true)
            orbGroup.add(ChipView.spring("transform", from: NSValue(caTransform3D: orbNow), to: NSValue(caTransform3D: ChipView.notchward(10, scale: 0.86)),
                                         response: 0.28, at: now + 0.04, keep: true), forKey: "leave")
            fade(orbGroup, from: orbGroup.presentation()?.opacity ?? 1, to: 0, duration: 0.18, at: now + 0.06, keep: true)
            blur(orbGroup, from: 0, to: 6, duration: 0.2, at: now + 0.04, keep: true)
        }
        CATransaction.commit()
    }

    /// Toward the notch above: `dy` points up and scaled about the layer's middle.
    static func notchward(_ dy: CGFloat, scale k: CGFloat) -> CATransform3D {
        CATransform3DConcat(CATransform3DMakeScale(k, k, 1), CATransform3DMakeTranslation(0, dy, 0))
    }

    /// A spring in Apple's terms: `response` seconds and a damping ratio (1 = critically damped, no overshoot).
    static func spring(_ key: String, from: Any, to: Any, response: Double, damping ratio: Double = 1, at: CFTimeInterval, keep: Bool = false) -> CASpringAnimation {
        let a = CASpringAnimation(keyPath: key)
        a.fromValue = from; a.toValue = to
        a.mass = 1
        a.stiffness = pow(2 * .pi / response, 2)
        a.damping = 4 * .pi * ratio / response
        a.duration = a.settlingDuration
        a.beginTime = at
        a.fillMode = keep ? .both : .backwards
        a.isRemovedOnCompletion = !keep
        return a
    }

    func apply(_ s: StatusChip.State, animated: Bool) {
        // A fresh entrance clears what the last exit left behind.
        if !animated {
            for l in [orbGroup, pillGroup, label, outgoing] { l.removeAllAnimations(); l.filters = nil }
            orbGroup.opacity = 1; pillGroup.opacity = 1; label.opacity = 1; outgoing.opacity = 0
        }
        switch s {
        case .hidden: return
        case .listening:
            working = false; hearing = false; caption(nil)
            layoutPill(text: "Listening", animated: animated)
        case .hearing(let words):
            // Your words as you say them: the pill grows with them, no fade per word (only into the first one).
            working = false; caption(nil)
            let first = !hearing
            hearing = true
            layoutPill(text: ChipView.tail(words, font: ChipView.labelFont, maxWidth: 256), animated: animated, swap: first)
        case .working(let t):
            working = true; hearing = false
            layoutPill(text: t, animated: animated)
        }
    }

    static let labelFont = NSFont.systemFont(ofSize: 12.5, weight: .semibold)

    /// The end of what you are saying, as much as fits: "…YouTube and search for Dude Perfect".
    static func tail(_ words: String, font: NSFont, maxWidth: CGFloat) -> String {
        let t = words.trimmingCharacters(in: .whitespacesAndNewlines)
        func width(_ s: String) -> CGFloat { (s as NSString).size(withAttributes: [.font: font]).width }
        if width(t) <= maxWidth { return t }
        var parts = t.split(separator: " ").map(String.init)
        while parts.count > 1 && width("\u{2026}" + parts.joined(separator: " ")) > maxWidth { parts.removeFirst() }
        var out = "\u{2026}" + parts.joined(separator: " ")
        while width(out) > maxWidth && out.count > 2 { out.remove(at: out.index(after: out.startIndex)) }
        return out
    }

    /// The page behind turned out light (true) or dark: the pill, caption and blossom ease to match.
    func setTone(light: Bool, immediately: Bool = false) {
        if immediately { lightness = light ? 1 : 0 }
        guard pageLight != light else { if immediately { drawFrame() }; return }
        pageLight = light
        if immediately { applyColors(); drawFrame(); return }
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.3)
        applyColors(animated: true)
        CATransaction.commit()
    }

    func level(_ v: Double) { mic = min(max(v, 0), 1) }

    func caption(_ text: String?) {
        captionHide?.cancel()
        captionGen += 1
        let gen = captionGen
        let t = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.18)
        if t.isEmpty {
            captionBox.opacity = 0
        } else {
            let shown = t.count > 52 ? String(t.prefix(51)) + "\u{2026}" : t
            if (captionLayer.string as? String) != shown {
                if captionBox.opacity > 0.01, captionLayer.string != nil {
                    // One line at a time: the old one fades out, then the new one fades in.
                    captionBox.opacity = 0
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                        guard let self, self.captionGen == gen else { return }
                        CATransaction.begin(); CATransaction.setDisableActions(true)
                        self.layoutCaption(shown)
                        CATransaction.commit()
                        CATransaction.begin(); CATransaction.setAnimationDuration(0.2)
                        self.captionBox.opacity = 1
                        CATransaction.commit()
                    }
                    CATransaction.commit()
                    let w = DispatchWorkItem { [weak self] in self?.caption(nil) }
                    captionHide = w
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3.6, execute: w)
                    return
                }
                CATransaction.begin(); CATransaction.setDisableActions(true)
                layoutCaption(shown)
                CATransaction.commit()
            }
            captionBox.opacity = 1
            // A caption is about now: it goes when nothing new comes for a few seconds.
            let w = DispatchWorkItem { [weak self] in self?.caption(nil) }
            captionHide = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.5, execute: w)
        }
        CATransaction.commit()
    }

    /// The caption's box fits its words, centred under the pill.
    private func layoutCaption(_ text: String) {
        let font = NSFont.systemFont(ofSize: 12, weight: .medium)
        let tw = min(ceil((text as NSString).size(withAttributes: [.font: font]).width), bounds.width - 44)
        let w = tw + 22, h: CGFloat = 22
        let pillBottom = orbCenter.y - R - pillHeight + 8
        captionBox.frame = CGRect(x: (bounds.midX - w / 2).rounded(), y: pillBottom - 6 - h, width: w, height: h)
        captionLayer.frame = CGRect(x: 11, y: (h - 16) / 2 + 0.5, width: tw, height: 16)
        captionLayer.string = text
    }

    // MARK: Pill

    private func layoutPill(text: String, animated: Bool, swap: Bool = true) {
        let font = ChipView.labelFont
        let tw = ceil((text as NSString).size(withAttributes: [.font: font]).width)
        let w = 12 + tw + 8 + 18 + 4
        let target = CGRect(x: bounds.midX - w / 2, y: orbCenter.y - R - pillHeight + 8, width: w, height: pillHeight)
        let changed = (label.string as? String) != text
        if animated && !reduceMotion {
            let from = pill.presentation()?.frame ?? pill.frame
            spring(pill, "bounds", from: NSValue(rect: CGRect(origin: .zero, size: from.size)), to: NSValue(rect: CGRect(origin: .zero, size: target.size)))
            spring(pill, "position", from: NSValue(point: CGPoint(x: from.midX, y: from.midY)), to: NSValue(point: CGPoint(x: target.midX, y: target.midY)))
            spring(stopRing, "position", from: NSValue(point: stopRing.presentation()?.position ?? stopRing.position), to: NSValue(point: CGPoint(x: w - 4 - 9, y: pillHeight / 2)))
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pill.frame = target
        stopRing.position = CGPoint(x: w - 4 - 9, y: pillHeight / 2)
        label.frame = CGRect(x: 12, y: (pillHeight - 16) / 2 + 0.5, width: tw + 2, height: 16)
        CATransaction.commit()
        if changed {
            let old = label.string as? String
            CATransaction.begin(); CATransaction.setDisableActions(true)
            label.string = text
            CATransaction.commit()
            if animated, swap, let old, !reduceMotion {
                let now = CACurrentMediaTime()
                CATransaction.begin(); CATransaction.setDisableActions(true)
                outgoing.string = old
                outgoing.foregroundColor = label.foregroundColor
                outgoing.frame = CGRect(x: 12, y: label.frame.minY, width: 200, height: 16)
                CATransaction.commit()
                // Out first: up 6 pt into a blur in 110 ms. Then in: from 6 pt below, out of a blur, in 200 ms.
                // One after the other, so the two words never overlap.
                CATransaction.begin()
                CATransaction.setCompletionBlock { [weak self] in self?.label.filters = nil; self?.outgoing.filters = nil }
                for (l, fromY, toY, fromO, toO, delay) in [(outgoing, 0.0, 6.0, Float(1), Float(0), 0.0), (label, -6.0, 0.0, Float(0), Float(1), 0.1)] {
                    let move = CABasicAnimation(keyPath: "transform.translation.y")
                    move.fromValue = fromY; move.toValue = toY
                    let fade = CABasicAnimation(keyPath: "opacity")
                    fade.fromValue = fromO; fade.toValue = toO
                    let g = CAAnimationGroup()
                    g.animations = [move, fade]
                    g.duration = toO > fromO ? 0.2 : 0.11
                    g.beginTime = now + delay
                    g.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
                    g.fillMode = .both
                    g.isRemovedOnCompletion = true
                    l.add(g, forKey: "swap")
                    blur(l, from: toO > fromO ? 3 : 0, to: toO > fromO ? 0 : 3, duration: g.duration, at: now + delay)
                }
                CATransaction.commit()
                outgoing.opacity = 0
            }
        }
    }

    /// The pill and the caption stand out from the page behind them: on a dark page a white pill with black words and a
    /// black stop button; on a light page a black pill with white words and a white stop button.
    private func applyColors(animated: Bool = false) {
        CATransaction.begin()
        if !animated { CATransaction.setDisableActions(true) }
        if dark {
            pill.backgroundColor = CGColor(gray: 0.98, alpha: 0.96)
            pill.borderColor = CGColor(gray: 0, alpha: 0.08)
            label.foregroundColor = CGColor(gray: 0.04, alpha: 1)
            stopRing.backgroundColor = CGColor(gray: 0.06, alpha: 1)
            stopSquare.backgroundColor = CGColor(gray: 1, alpha: 1)
            rim.strokeColor = CGColor(srgbRed: 0.86, green: 0.8, blue: 1, alpha: 0.7)
        } else {
            pill.backgroundColor = CGColor(gray: 0.04, alpha: 0.9)
            pill.borderColor = CGColor(gray: 1, alpha: 0.1)
            label.foregroundColor = CGColor(gray: 1, alpha: 1)
            stopRing.backgroundColor = CGColor(gray: 1, alpha: 1)
            stopSquare.backgroundColor = CGColor(gray: 0, alpha: 1)
            rim.strokeColor = CGColor(srgbRed: 0.86, green: 0.8, blue: 1, alpha: 0.8)
        }
        captionBox.backgroundColor = pill.backgroundColor
        captionBox.borderColor = pill.borderColor
        captionLayer.foregroundColor = label.foregroundColor
        outgoing.foregroundColor = label.foregroundColor
        mark.fillColor = CGColor(srgbRed: 0.14, green: 0.09, blue: 0.24, alpha: 0.92)
        mark.strokeColor = mark.fillColor
        CATransaction.commit()
    }

    // MARK: The living blossom

    private func startTicker() {
        guard ticker == nil else { return }
        last = CACurrentMediaTime()
        let tk = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(tk, forMode: .common)
        ticker = tk
    }

    private func stopTicker() { ticker?.invalidate(); ticker = nil }

    private func tick() {
        let now = CACurrentMediaTime()
        let dt = min(now - last, 0.05)
        last = now
        t += dt
        // Brightness: speech lifts it fast, pauses let it settle slowly; work keeps it lit.
        let target = max(working ? 0.85 : 0.12, min(1, mic * 1.6))
        let k = target > energy ? 1 - exp(-dt / 0.07) : 1 - exp(-dt / 0.55)
        energy += (target - energy) * k
        lightness += ((dark ? 0 : 1) - lightness) * (1 - exp(-dt / 0.12))
        if !reduceMotion { rotation += (working ? 0.45 : 0.1 + mic * 0.3) * dt }
        // The character: it looks at your pointer when you move it, listens while you talk, thinks while it works.
        let m = NSEvent.mouseLocation
        if hypot(m.x - lastMouse.x, m.y - lastMouse.y) > 2 { lastMouse = m; mouseMovedAt = now }
        var toward: (x: Double, y: Double)?
        if now - mouseMovedAt < 1.6, let w = window {
            let c = w.convertPoint(toScreen: convert(orbCenter, to: nil))
            let dx = m.x - c.x, dy = m.y - c.y, d = max(1, hypot(dx, dy)), reach = min(1, d / 260)
            toward = (Double(dx / d * reach), Double(dy / d * reach))
        }
        pose = face.step(dt, speaking: hearing || mic > 0.18, level: mic, working: working, pointer: toward)
        if face.mood != lastMood { lastMood = face.mood; onMood?(face.mood) }
        drawFrame()
        tickCount += 1
        if tickCount % 4 == 0, let w = window {
            // Only the blossom and the pill take clicks.
            let m = w.convertPoint(fromScreen: NSEvent.mouseLocation)
            let p = convert(m, from: nil)
            onHover?(hitRect.contains(p) || onOrb(p))
        }
    }

    /// The pill takes the mouse (to drag the chip, or press stop), and so does the blossom's middle (a click turns
    /// listening off, or on). The petal tips and everything around let clicks through to what is under them.
    private var hitRect: CGRect { pill.frame.insetBy(dx: -2, dy: -2) }

    private func onOrb(_ p: CGPoint) -> Bool { hypot(p.x - orbCenter.x, p.y - orbCenter.y) <= R * 0.78 }

    var stopCenter: NSPoint { NSPoint(x: stopRect.midX, y: stopRect.midY) }

    /// The stop button, in view coordinates.
    private var stopRect: CGRect {
        CGRect(x: pill.frame.minX + stopRing.frame.minX, y: pill.frame.minY + stopRing.frame.minY,
               width: stopRing.frame.width, height: stopRing.frame.height).insetBy(dx: -5, dy: -5)
    }

    private func drawFrame() {
        // Asleep, the light goes down.
        let e = energy * (1 - 0.75 * pose.dim)
        let center = CGPoint(x: R * 2, y: R * 2)
        let f = IconArt.facePaths(center: center, radius: R * 0.95, pose: pose)
        // The app icon's colours: deep violet in the middle, lilac toward the edge, a soft white edge (the `edge`
        // layer); brighter while you talk and while it works, a little dimmer over a light page, lower asleep.
        let L = lightness, sleepy = 0.3 * pose.dim
        func tone(_ c: (Double, Double, Double)) -> (Double, Double, Double) {
            let up = 0.06 * L
            return (min(1, c.0 + up) * (1 - sleepy), min(1, c.1 + up) * (1 - sleepy), min(1, c.2 + up) * (1 - sleepy * 0.6))
        }
        let idleIn = tone((0.40, 0.27, 0.86)), idleMid = tone((0.55, 0.41, 0.95)), idleOut = tone((0.76, 0.66, 0.99))
        let litIn = tone((0.52, 0.38, 0.98)), litMid = tone((0.66, 0.54, 1.0)), litOut = tone((0.87, 0.8, 1.0))
        func mix(_ a: (Double, Double, Double), _ b: (Double, Double, Double), alpha: Double) -> CGColor {
            CGColor(srgbRed: a.0 + (b.0 - a.0) * e, green: a.1 + (b.1 - a.1) * e, blue: a.2 + (b.2 - a.2) * e, alpha: alpha)
        }
        // The bright core drifts around inside, slower at rest; it follows the body when it hops.
        let orbit = reduceMotion ? 0 : t * (0.5 + e * 0.9)
        let lift = CGFloat(pose.lift) * R * 0.95
        let cx = R * 2 + cos(orbit) * R * 0.32, cy = R * 1.85 + sin(orbit * 1.3) * R * 0.28 + lift

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        petals.path = f.body
        rim.path = f.body
        edge.path = f.body
        edge.opacity = Float(0.95 - 0.4 * pose.dim)
        glow.path = f.body
        glow.fillColor = mix(idleOut, litOut, alpha: 0.9)
        glow.shadowColor = mix(idleIn, litIn, alpha: 1)
        glow.opacity = Float(0.04 + 0.26 * e)   // light comes from inside: only a faint glow around
        base.colors = [mix(idleIn, litIn, alpha: 1), mix(idleMid, litMid, alpha: 1), mix(idleOut, litOut, alpha: 1)]
        base.locations = [0, 0.6, 1]
        core.position = CGPoint(x: cx, y: cy)
        core.opacity = Float((0.06 + 0.16 * e) * (1 - 0.6 * pose.dim))
        mark.path = f.eyes
        glint.path = f.glints
        // Two small "z"s drift up and to the right while it sleeps.
        for (i, z) in zees.enumerated() {
            let ph = (pose.zzPhase + Double(i) * 0.5).truncatingRemainder(dividingBy: 1)
            let a = sin(ph * .pi) * pose.zz
            z.opacity = Float(a * 0.9)
            guard a > 0.02 else { continue }
            let size = R * (0.26 + 0.14 * CGFloat(ph))
            let x = center.x + R * (0.85 + 0.75 * CGFloat(ph)), y = center.y + R * (0.05 + 0.45 * CGFloat(ph))
            let p = CGMutablePath()
            p.move(to: CGPoint(x: x, y: y + size)); p.addLine(to: CGPoint(x: x + size, y: y + size))
            p.addLine(to: CGPoint(x: x, y: y)); p.addLine(to: CGPoint(x: x + size, y: y))
            z.path = p
        }
        CATransaction.commit()
    }

    /// Seven soft petals around `r`, turning with `rotation`, each breathing a little on its own.
    static func blossomPath(in r: CGRect, rotation: Double, time: Double, energy: Double, swell: Double) -> CGPath {
        let c = CGPoint(x: r.midX, y: r.midY)
        let Rr = min(r.width, r.height) / 2 * (0.92 + swell)
        // Rounded lobes with pinched gaps (a raised cosine, flattened at the top), each petal a little different.
        let depth = 0.17 + 0.02 * sin(time * 1.25) + 0.02 * energy
        let p = CGMutablePath()
        let n = 168
        for i in 0...n {
            let a = Double(i) / Double(n) * 2 * .pi
            let lobe = pow(max(0, (1 + cos(7 * (a - rotation))) / 2), 0.42)
            let own = 1 + 0.06 * sin(3 * a + time * 0.9) + 0.04 * sin(2 * a - time * 1.3)
            let wobble = 0.012 * sin(2 * a + time * 1.7)
            let rad = Rr * (1 - depth + depth * lobe * own + wobble)
            let pt = CGPoint(x: c.x + rad * cos(a), y: c.y + rad * sin(a))
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        p.closeSubpath()
        return p
    }

    /// Swoop's pointer mark, centred in `r`.
    static func pointer(in r: CGRect) -> CGPath {
        let c = CGPoint(x: r.midX, y: r.midY)
        let k = r.width / 46
        let m = CGMutablePath()
        m.move(to: CGPoint(x: c.x - 6 * k, y: c.y + 7 * k))
        m.addLine(to: CGPoint(x: c.x + 7 * k, y: c.y + 1 * k))
        m.addLine(to: CGPoint(x: c.x + 0.5 * k, y: c.y - 0.5 * k))
        m.addLine(to: CGPoint(x: c.x - 2 * k, y: c.y - 8 * k))
        m.closeSubpath()
        return m
    }

    /// Kept for --island-sheet and older callers.
    static func blossom(in r: CGRect) -> CGPath { blossomPath(in: r, rotation: 0, time: 0, energy: 0, swell: 0) }

    // MARK: Animation helpers

    private func fade(_ l: CALayer, from: Float, to: Float, duration: Double, at: CFTimeInterval, keep: Bool = false) {
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = from; a.toValue = to; a.duration = duration; a.beginTime = at
        a.timingFunction = CAMediaTimingFunction(name: to > from ? .easeOut : .easeIn)
        a.fillMode = keep ? .both : .backwards
        a.isRemovedOnCompletion = !keep
        l.add(a, forKey: "fade")
    }

    private func blur(_ l: CALayer, from: Double, to: Double, duration: Double, at: CFTimeInterval, keep: Bool = false) {
        guard let f = CIFilter(name: "CIGaussianBlur") else { return }
        f.name = "blur"
        f.setValue(keep ? to : 0, forKey: kCIInputRadiusKey)
        l.filters = [f]
        let a = CABasicAnimation(keyPath: "filters.blur.inputRadius")
        a.fromValue = from; a.toValue = to; a.duration = duration; a.beginTime = at
        a.timingFunction = CAMediaTimingFunction(name: .easeOut)
        a.fillMode = keep ? .both : .backwards
        a.isRemovedOnCompletion = !keep
        l.add(a, forKey: "blur")
    }

    private func spring(_ l: CALayer, _ key: String, from: Any, to: Any) {
        let a = CASpringAnimation(keyPath: key)
        a.fromValue = from; a.toValue = to
        a.mass = 1; a.stiffness = pow(2 * .pi / 0.34, 2); a.damping = 4 * .pi / 0.34   // response 0.34 s, no overshoot
        a.duration = a.settlingDuration
        l.add(a, forKey: key)
    }

    // MARK: Mouse

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with e: NSEvent) {
        dragStart = e.locationInWindow
        dragged = false
        let p = convert(e.locationInWindow, from: nil)
        pressingStop = stopRect.contains(p)
        pressingOrb = !pressingStop && onOrb(p)
        DebugLog.note("chip", "press at \(Int(p.x)),\(Int(p.y)) stop \(pressingStop) orb \(pressingOrb) stopRect \(stopRect.integral)")
        pressedAt = CACurrentMediaTime()
        CATransaction.begin(); CATransaction.setAnimationDuration(0.12)
        if pressingStop { stopRing.transform = CATransform3DMakeScale(0.86, 0.86, 1) }
        if pressingOrb { orbGroup.transform = CATransform3DMakeScale(0.9, 0.9, 1) }
        CATransaction.commit()
    }

    override func mouseDragged(with e: NSEvent) {
        // A press on the stop button is a press, never the start of a drag (a little trackpad wobble must not cancel it).
        if pressingStop { return }
        guard let start = dragStart, let w = window else { return }
        let p = e.locationInWindow
        let dx = p.x - start.x, dy = p.y - start.y
        if !dragged, hypot(dx, dy) < 3 { return }
        dragged = true
        w.setFrameOrigin(NSPoint(x: w.frame.minX + dx, y: w.frame.minY + dy))
    }

    override func mouseUp(with e: NSEvent) {
        defer { dragStart = nil; pressingStop = false; pressingOrb = false }
        CATransaction.begin(); CATransaction.setAnimationDuration(0.2)
        stopRing.transform = CATransform3DIdentity
        if pressingOrb { orbGroup.transform = CATransform3DIdentity }
        CATransaction.commit()
        if dragged { onDrop?(); return }
        let p = convert(e.locationInWindow, from: nil)
        DebugLog.note("chip", "release at \(Int(p.x)),\(Int(p.y)) dragged \(dragged) stop \(pressingStop && stopRect.contains(p))")
        if pressingStop, stopRect.contains(p) { onStop?(); return }
        // A deliberate click on the blossom (not a drag, not a long press) turns listening off, or on.
        if pressingOrb, onOrb(p), CACurrentMediaTime() - pressedAt < 0.7 { onToggle?() }
    }
}
