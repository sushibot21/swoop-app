import AppKit
import QuartzCore

/// Swoop's character: a plump pick-shaped pointer with a face that changes with what it is doing.
/// Built in a 34x34 design space (y down, tip at 2,2), converted to Core Animation's y-up space.
enum Mood: String, CaseIterable {
    case idle, listening, thinking, working, happy, curious, worried, sad, sleepy
}

/// Body with a gradient fill, gloss and outline, drawn with Core Graphics (crisp, and renders offscreen).
final class BodyLayer: CALayer {
    var top: CGColor = Buddy.violetTop
    var bottom: CGColor = Buddy.violetBottom

    override init() { super.init() }
    override init(layer: Any) {
        if let l = layer as? BodyLayer { top = l.top; bottom = l.bottom }
        super.init(layer: layer)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(in ctx: CGContext) {
        let body = Buddy.bodyPath
        ctx.saveGState()
        ctx.addPath(body)
        ctx.clip()
        let space = CGColorSpaceCreateDeviceRGB()
        if let g = CGGradient(colorsSpace: space, colors: [top, bottom] as CFArray, locations: [0, 1]) {
            ctx.drawLinearGradient(g, start: Buddy.d(2, 2), end: Buddy.d(28, 30), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
        // Gloss near the tip.
        ctx.setFillColor(NSColor(white: 1, alpha: 0.16).cgColor)
        ctx.addPath(Buddy.flip(CGPath(ellipseIn: CGRect(x: 6.2, y: 6.8, width: 7.5, height: 3.6), transform: nil),
                               rotate: -0.62, around: CGPoint(x: 10, y: 8.6)))
        ctx.fillPath()
        ctx.restoreGState()
        ctx.addPath(body)
        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(1.4)
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }
}

final class Buddy {
    static let size: CGFloat = 34
    static let violetTop = NSColor(srgbRed: 0.66, green: 0.58, blue: 1.0, alpha: 1).cgColor
    static let violetBottom = NSColor(srgbRed: 0.39, green: 0.27, blue: 0.95, alpha: 1).cgColor
    static let ink = NSColor(srgbRed: 0.10, green: 0.07, blue: 0.22, alpha: 1).cgColor

    /// Design (y down) -> layer (y up).
    static func d(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: size - y) }
    static func flip(_ p: CGPath, rotate: CGFloat = 0, around c: CGPoint = .zero) -> CGPath {
        var t = CGAffineTransform(translationX: c.x, y: c.y).rotated(by: rotate).translatedBy(x: -c.x, y: -c.y)
            .concatenating(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: size))
        return p.copy(using: &t) ?? p
    }

    /// A rounded pick: tip at top-left, soft lobes at the other two corners.
    static let bodyPath: CGPath = {
        let tip = CGPoint(x: 2, y: 2), a = CGPoint(x: 31, y: 13.5), b = CGPoint(x: 13.5, y: 31)
        let p = CGMutablePath()
        p.move(to: CGPoint(x: (tip.x + a.x) / 2, y: (tip.y + a.y) / 2))
        p.addArc(tangent1End: a, tangent2End: b, radius: 7.2)
        p.addArc(tangent1End: b, tangent2End: tip, radius: 7.2)
        p.addArc(tangent1End: tip, tangent2End: a, radius: 2.6)
        p.closeSubpath()
        return flip(p)
    }()

    // Face anchor points (design space).
    static let eyeL = CGPoint(x: 13.9, y: 15.8), eyeR = CGPoint(x: 19.3, y: 15.8)
    static let mouthC = CGPoint(x: 16.6, y: 20.2)
    static let faceC = CGPoint(x: 16.6, y: 16.8)

    struct Face {
        var w: CGFloat = 2.9, h: CGFloat = 4.2
        var top: CGFloat = 1, bottom: CGFloat = 1, lid: CGFloat = 0
        var tilt: CGFloat = 0              // + outer corners down (sad), - inner down (focused)
        var rightNarrow: CGFloat = 0       // curious squint on one eye
        var pupils: Float = 1
        var gaze = CGPoint.zero            // -1...1, design directions
        var mouth: CGFloat = 0.55          // + smile, - frown
        var mouthW: CGFloat = 3.6
        var mouthO: Float = 0
        var brows: Float = 0
        var browLift: CGFloat = 0
        var browTilt: CGFloat = 0          // + inner ends up (worried)
        var leftBrowOnly = false
        var blush: Float = 0
        var colors: (CGColor, CGColor) = (Buddy.violetTop, Buddy.violetBottom)

        static func preset(_ m: Mood) -> Face {
            var f = Face()
            switch m {
            case .idle: break
            case .listening:
                f.w = 3.2; f.h = 4.6; f.gaze = CGPoint(x: 0, y: -0.4); f.mouthO = 1; f.mouth = 0
            case .thinking:
                f.h = 3.8; f.gaze = CGPoint(x: 0.9, y: -0.9); f.mouth = 0; f.mouthW = 2.6
            case .working:
                f.top = 0.45; f.lid = 0.14; f.mouth = 0.1; f.mouthW = 2.8
            case .happy:
                f.w = 3.1; f.top = 1.1; f.bottom = -0.55; f.mouth = 1.0; f.mouthW = 4.2
            case .curious:
                f.rightNarrow = 0.5; f.gaze = CGPoint(x: 0.7, y: 0); f.mouth = 0.2; f.mouthW = 2.8
            case .worried:
                f.tilt = 0.18; f.mouth = -0.45; f.mouthW = 3.0
                f.colors = (NSColor(srgbRed: 1.0, green: 0.76, blue: 0.40, alpha: 1).cgColor, NSColor(srgbRed: 0.98, green: 0.55, blue: 0.22, alpha: 1).cgColor)
            case .sad:
                f.h = 3.6; f.top = 0.85; f.tilt = 0.28; f.gaze = CGPoint(x: 0, y: 0.6); f.mouth = -0.75; f.mouthW = 3.0
                f.colors = (NSColor(srgbRed: 0.66, green: 0.64, blue: 0.78, alpha: 1).cgColor, NSColor(srgbRed: 0.42, green: 0.40, blue: 0.58, alpha: 1).cgColor)
            case .sleepy:
                f.top = 0.12; f.bottom = 0.16; f.mouth = 0.1; f.mouthW = 2.2
                f.colors = (NSColor(srgbRed: 0.62, green: 0.57, blue: 0.82, alpha: 1).cgColor, NSColor(srgbRed: 0.38, green: 0.33, blue: 0.64, alpha: 1).cgColor)
            }
            return f
        }
    }

    let rig = CALayer()          // positioned at the tip; flight stretch
    private let puppet = CALayer() // breathing, shake, click squish
    private let body = BodyLayer()
    private let shadow = CAShapeLayer()
    private let eyes = [CAShapeLayer(), CAShapeLayer()]
    private let pupils = [CAShapeLayer(), CAShapeLayer()]
    private let glints = [CAShapeLayer(), CAShapeLayer()]
    private let brows = [CAShapeLayer(), CAShapeLayer()]
    private let blush = [CAShapeLayer(), CAShapeLayer()]
    private let mouth = CAShapeLayer()
    private let mouthO = CAShapeLayer()
    private let rings = [CAShapeLayer(), CAShapeLayer()]
    private let dots = CAReplicatorLayer()
    private let sparkles = (0..<5).map { _ in CAShapeLayer() }
    private(set) var mood: Mood = .idle
    private var face = Face()
    private var blinkTimer: Timer?
    private var blinking = false

    init(scale: CGFloat) {
        rig.bounds = CGRect(x: 0, y: 0, width: Buddy.size, height: Buddy.size)
        rig.anchorPoint = CGPoint(x: 2 / Buddy.size, y: (Buddy.size - 2) / Buddy.size)   // the tip is the hotspot
        rig.transform = CATransform3DMakeScale(0.96, 0.96, 1)

        puppet.frame = rig.bounds
        puppet.anchorPoint = CGPoint(x: Buddy.faceC.x / Buddy.size, y: (Buddy.size - Buddy.faceC.y) / Buddy.size)
        puppet.position = Buddy.d(Buddy.faceC.x, Buddy.faceC.y)
        rig.addSublayer(puppet)

        for (i, r) in rings.enumerated() {
            r.path = Buddy.flip(CGPath(ellipseIn: CGRect(x: Buddy.faceC.x - 13, y: Buddy.faceC.y - 13, width: 26, height: 26), transform: nil))
            r.fillColor = nil
            r.strokeColor = Overlay.accent.cgColor
            r.lineWidth = i == 0 ? 1.6 : 1.2
            r.frame = rig.bounds
            r.anchorPoint = puppet.anchorPoint
            r.position = puppet.position
            r.opacity = 0
            puppet.addSublayer(r)
        }

        shadow.path = Buddy.bodyPath
        shadow.fillColor = Buddy.violetBottom
        shadow.shadowColor = NSColor(srgbRed: 0.25, green: 0.12, blue: 0.85, alpha: 1).cgColor
        shadow.shadowOpacity = 0.32
        shadow.shadowRadius = 5
        shadow.shadowOffset = CGSize(width: 0, height: -2)
        puppet.addSublayer(shadow)

        body.frame = rig.bounds
        body.contentsScale = scale * 1.2
        body.setNeedsDisplay()
        puppet.addSublayer(body)

        for b in blush {
            b.fillColor = NSColor(srgbRed: 1.0, green: 0.55, blue: 0.75, alpha: 0.55).cgColor
            b.opacity = 0
            puppet.addSublayer(b)
        }
        blush[0].path = Buddy.flip(CGPath(ellipseIn: CGRect(x: 9.4, y: 18.4, width: 3.0, height: 1.7), transform: nil))
        blush[1].path = Buddy.flip(CGPath(ellipseIn: CGRect(x: 21.0, y: 18.4, width: 3.0, height: 1.7), transform: nil))

        for e in eyes { e.fillColor = NSColor.white.cgColor; puppet.addSublayer(e) }
        for p in pupils { p.fillColor = Buddy.ink; puppet.addSublayer(p) }
        for g in glints { g.fillColor = NSColor.white.cgColor; puppet.addSublayer(g) }
        for b in brows {
            b.fillColor = nil; b.strokeColor = Buddy.ink; b.lineWidth = 1.2; b.lineCap = .round
            puppet.addSublayer(b)
        }
        mouth.fillColor = nil; mouth.strokeColor = NSColor.white.cgColor; mouth.lineWidth = 1.2; mouth.lineCap = .round
        puppet.addSublayer(mouth)
        mouthO.fillColor = NSColor.white.cgColor
        mouthO.path = Buddy.flip(CGPath(ellipseIn: CGRect(x: Buddy.mouthC.x - 0.95, y: Buddy.mouthC.y - 0.9, width: 1.9, height: 2.2), transform: nil))
        mouthO.opacity = 0
        puppet.addSublayer(mouthO)

        // Thinking dots, up and to the right.
        let dot = CALayer()
        dot.bounds = CGRect(x: 0, y: 0, width: 2.4, height: 2.4)
        dot.cornerRadius = 1.2
        dot.backgroundColor = NSColor.white.cgColor
        dot.borderColor = Overlay.accent.cgColor
        dot.borderWidth = 0.6
        dot.position = Buddy.d(29, 3)
        dots.addSublayer(dot)
        dots.instanceCount = 3
        dots.instanceTransform = CATransform3DMakeTranslation(4.4, 1.6, 0)
        dots.instanceDelay = 0.16
        dots.frame = rig.bounds
        dots.opacity = 0
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 0.2; pulse.toValue = 1; pulse.duration = 0.42
        pulse.autoreverses = true; pulse.repeatCount = .infinity
        dot.add(pulse, forKey: "pulse")
        rig.addSublayer(dots)

        let starPts: [CGPoint] = [CGPoint(x: 33, y: 6), CGPoint(x: 36, y: 22), CGPoint(x: 5, y: 33), CGPoint(x: 24, y: 35), CGPoint(x: 15, y: -2)]
        for (i, s) in sparkles.enumerated() {
            let c = starPts[i]
            let r: CGFloat = i % 2 == 0 ? 2.6 : 1.9
            let p = CGMutablePath()
            p.move(to: CGPoint(x: c.x, y: c.y - r))
            p.addQuadCurve(to: CGPoint(x: c.x + r, y: c.y), control: c)
            p.addQuadCurve(to: CGPoint(x: c.x, y: c.y + r), control: c)
            p.addQuadCurve(to: CGPoint(x: c.x - r, y: c.y), control: c)
            p.addQuadCurve(to: CGPoint(x: c.x, y: c.y - r), control: c)
            s.path = Buddy.flip(p)
            s.fillColor = NSColor(srgbRed: 1.0, green: 0.85, blue: 0.4, alpha: 1).cgColor
            s.frame = rig.bounds
            s.opacity = 0
            rig.addSublayer(s)
        }

        apply(Face.preset(.idle), duration: 0)
        breathe()
    }

    // MARK: Face geometry

    private static func eyePath(_ c: CGPoint, _ f: Face, right: Bool) -> CGPath {
        let narrow = right ? f.rightNarrow : 0
        let w = f.w, h = f.h * (1 - narrow * 0.5)
        let top = f.top * (1 - narrow * 0.4), lid = f.lid + narrow * 0.12
        let c = CGPoint(x: c.x + f.gaze.x * 0.9, y: c.y + f.gaze.y * 0.7)
        let l = CGPoint(x: c.x - w / 2, y: c.y), r = CGPoint(x: c.x + w / 2, y: c.y)
        let ty = c.y - 0.667 * h * top + lid * h
        let by = c.y + 0.667 * h * f.bottom
        let p = CGMutablePath()
        p.move(to: l)
        p.addCurve(to: r, control1: CGPoint(x: l.x + w * 0.04, y: ty), control2: CGPoint(x: r.x - w * 0.04, y: ty))
        p.addCurve(to: l, control1: CGPoint(x: r.x - w * 0.04, y: by), control2: CGPoint(x: l.x + w * 0.04, y: by))
        p.closeSubpath()
        let angle = right ? f.tilt : -f.tilt
        return flip(p, rotate: angle, around: c)
    }

    private static func pupil(_ c: CGPoint, _ f: Face, right: Bool) -> (CGPath, CGPath, Float) {
        let narrow = right ? f.rightNarrow : 0
        let h = f.h * (1 - narrow * 0.5)
        let topApex = c.y - 0.5 * h * f.top * (1 - narrow * 0.4) + 0.75 * (f.lid + narrow * 0.12) * h
        let bottomApex = c.y + 0.5 * h * f.bottom
        let half = (bottomApex - topApex) / 2
        let r = max(0, min(1.45, half - 0.55))
        let mid = (topApex + bottomApex) / 2
        let pc = CGPoint(x: c.x + f.gaze.x * f.w * 0.2, y: mid + f.gaze.y * max(0, half - r - 0.3))
        let pupil = flip(CGPath(ellipseIn: CGRect(x: pc.x - r, y: pc.y - r, width: 2 * r, height: 2 * r), transform: nil))
        let gr = r * 0.38
        let glint = flip(CGPath(ellipseIn: CGRect(x: pc.x + r * 0.15, y: pc.y - r * 0.6, width: 2 * gr, height: 2 * gr), transform: nil))
        let visible: Float = (r < 0.6 || bottomApex - topApex < 1.8) ? 0 : f.pupils
        return (pupil, glint, visible)
    }

    private static func browPath(_ c: CGPoint, _ f: Face, right: Bool) -> CGPath {
        let y = c.y - f.h * 0.5 - 1.5 - f.browLift
        let half: CGFloat = 1.9
        let innerUp = f.browTilt * 1.1
        let inner = CGPoint(x: right ? c.x - half : c.x + half, y: y - innerUp)
        let outer = CGPoint(x: right ? c.x + half : c.x - half, y: y + innerUp * 0.4)
        let p = CGMutablePath()
        p.move(to: outer)
        p.addQuadCurve(to: inner, control: CGPoint(x: (outer.x + inner.x) / 2, y: min(outer.y, inner.y) - 0.5))
        return flip(p)
    }

    private static func mouthPath(_ f: Face) -> CGPath {
        let c = mouthC
        let p = CGMutablePath()
        p.move(to: CGPoint(x: c.x - f.mouthW / 2, y: c.y))
        p.addQuadCurve(to: CGPoint(x: c.x + f.mouthW / 2, y: c.y), control: CGPoint(x: c.x, y: c.y + f.mouth * 2.2))
        return flip(p)
    }

    // MARK: State

    func set(_ m: Mood, gaze: CGPoint? = nil) {
        let changed = m != mood
        mood = m
        var f = Face.preset(m)
        if let gaze { f.gaze = gaze }
        apply(f, duration: changed ? 0.2 : 0.12)
        dots.opacity = m == .thinking ? 1 : 0
        if m == .listening { rings[0].opacity = 0.35; rings[1].opacity = 0 } else { rings.forEach { $0.opacity = 0 } }
        if changed && m == .happy { celebrate() }
        if changed && m == .sad { shake() }
        scheduleBlink()
    }

    /// Draw the body now (offscreen rendering does not trigger display by itself).
    func prepareForRender() { body.setNeedsDisplay(); body.displayIfNeeded() }

    func look(_ g: CGPoint) {
        var f = face
        f.gaze = g
        apply(f, duration: 0.12)
    }

    /// Microphone level 0...1 while listening.
    func level(_ v: Double) {
        guard mood == .listening else { return }
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.08)
        rings[0].transform = CATransform3DMakeScale(0.95 + CGFloat(v) * 0.35, 0.95 + CGFloat(v) * 0.35, 1)
        rings[1].transform = CATransform3DMakeScale(1.22 + CGFloat(v) * 0.9, 1.22 + CGFloat(v) * 0.9, 1)
        CATransaction.commit()
    }

    private func apply(_ f: Face, duration: Double) {
        face = f
        CATransaction.begin()
        CATransaction.setAnimationDuration(duration)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.3, 0.9, 0.3, 1))
        if duration == 0 { CATransaction.setDisableActions(true) }
        for (i, c) in [Buddy.eyeL, Buddy.eyeR].enumerated() {
            let right = i == 1
            eyes[i].path = Buddy.eyePath(c, f, right: right)
            let (p, g, vis) = Buddy.pupil(c, f, right: right)
            pupils[i].path = p
            glints[i].path = g
            pupils[i].opacity = vis * 0   // minimal: white eyes only
            glints[i].opacity = vis * 0
            brows[i].path = Buddy.browPath(c, f, right: right)
            brows[i].opacity = 0
            blush[i].opacity = 0
        }
        mouth.path = Buddy.mouthPath(f)
        mouth.opacity = 1 - f.mouthO
        mouthO.opacity = f.mouthO
        if body.top != f.colors.0 {
            body.top = f.colors.0
            body.bottom = f.colors.1
            body.setNeedsDisplay()
            shadow.fillColor = f.colors.1
        }
        CATransaction.commit()
    }

    // MARK: Motion

    private func breathe() {
        let a = CABasicAnimation(keyPath: "transform.scale")
        a.fromValue = 1; a.toValue = 1.018; a.duration = 1.6
        a.autoreverses = true; a.repeatCount = .infinity
        a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        body.add(a, forKey: "breath")
    }

    private func scheduleBlink() {
        blinkTimer?.invalidate()
        guard [.idle, .listening, .working, .curious, .worried, .thinking].contains(mood) else { return }
        blinkTimer = Timer.scheduledTimer(withTimeInterval: Double.random(in: 2.4...5.0), repeats: false) { [weak self] _ in self?.blink() }
    }

    private func blink() {
        guard !blinking else { return }
        blinking = true
        let saved = face
        var closed = face
        closed.top = 0.1; closed.bottom = 0.14; closed.lid = 0
        apply(closed, duration: 0.07)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.11) { [weak self] in
            guard let self else { return }
            if self.face.top == closed.top { self.apply(saved, duration: 0.09) }
            self.blinking = false
            self.scheduleBlink()
        }
    }

    /// Stretch toward the target while flying, eyes looking where it is going.
    func fly(dx: CGFloat, dy: CGFloat, duration: Double) {
        let dist = hypot(dx, dy)
        guard dist > 4 else { return }
        look(CGPoint(x: dx / dist, y: -dy / dist))
        let angle = atan2(dy, dx)
        let s = min(1.0, dist / 400)
        func stretch(_ k: CGFloat) -> CATransform3D {
            var t = CATransform3DMakeScale(0.96, 0.96, 1)
            t = CATransform3DRotate(t, angle, 0, 0, 1)
            t = CATransform3DScale(t, 1 + 0.08 * k, 1 - 0.05 * k, 1)
            return CATransform3DRotate(t, -angle, 0, 0, 1)
        }
        let a = CAKeyframeAnimation(keyPath: "transform")
        a.values = [stretch(0), stretch(s), stretch(-0.35 * s), stretch(0)].map { NSValue(caTransform3D: $0) }
        a.keyTimes = [0, 0.3, 0.75, 1]
        a.duration = duration
        a.timingFunctions = [CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .easeInEaseOut), CAMediaTimingFunction(name: .easeOut)]
        rig.add(a, forKey: "stretch")
    }

    /// Press feedback: a quick squish and a ripple at the tip.
    func click(rippleIn root: CALayer, at p: CGPoint) {
        let sq = CAKeyframeAnimation(keyPath: "transform.scale")
        sq.values = [1, 0.92, 1.02, 1]
        sq.keyTimes = [0, 0.25, 0.6, 1]
        sq.duration = 0.28
        puppet.add(sq, forKey: "squish")
        let ring = CAShapeLayer()
        ring.path = CGPath(ellipseIn: CGRect(x: -10, y: -10, width: 20, height: 20), transform: nil)
        ring.fillColor = nil
        ring.strokeColor = Overlay.accent.cgColor
        ring.lineWidth = 2
        ring.position = p
        ring.opacity = 0
        root.insertSublayer(ring, below: rig)
        let grow = CABasicAnimation(keyPath: "transform.scale")
        grow.fromValue = 0.3; grow.toValue = 1.8
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.8; fade.toValue = 0
        let g = CAAnimationGroup()
        g.animations = [grow, fade]
        g.duration = 0.45
        g.timingFunction = CAMediaTimingFunction(name: .easeOut)
        CATransaction.begin()
        CATransaction.setCompletionBlock { ring.removeFromSuperlayer() }
        ring.add(g, forKey: "ripple")
        CATransaction.commit()
    }

    private func celebrate() {
        for (i, s) in sparkles.enumerated() where false {
            let pop = CAKeyframeAnimation(keyPath: "opacity")
            pop.values = [0, 1, 1, 0]
            pop.keyTimes = [0, 0.2, 0.6, 1]
            let sc = CAKeyframeAnimation(keyPath: "transform.scale")
            sc.values = [0.2, 1.2, 1, 0.6]
            let g = CAAnimationGroup()
            g.animations = [pop, sc]
            g.duration = 0.7
            g.beginTime = CACurrentMediaTime() + Double(i) * 0.05
            s.add(g, forKey: "pop")
        }
        let hop = CAKeyframeAnimation(keyPath: "transform.translation.y")
        hop.values = [0, 2.0, 0, 0.6, 0]
        hop.duration = 0.45
        puppet.add(hop, forKey: "hop")
    }

    private func shake() {
        let a = CAKeyframeAnimation(keyPath: "transform.rotation.z")
        a.values = [0, -0.09, 0.07, -0.04, 0]
        a.duration = 0.5
        puppet.add(a, forKey: "shake")
    }
}
