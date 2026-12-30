import AppKit
import QuartzCore
import SwoopCore

/// Marks drawn on, like a pen showing you something on your screen: ellipses, underlines, arrows, rounded boxes,
/// a marker swipe, words and small cards. Clean geometry (no wobble); the pen motion is in the drawing, not the shape. Paths are in a screen pane's own bottom-left points.
enum InkPaths {
    /// Small deterministic jitter, so the same mark looks the same twice but never machine-perfect.
    struct Jitter {
        var s: UInt64
        mutating func next() -> CGFloat {
            s = s &* 6364136223846793005 &+ 1442695040888963407
            return CGFloat((s >> 33) & 0xFFFFFF) / CGFloat(0xFFFFFF)   // 0...1
        }
        mutating func signed(_ a: CGFloat) -> CGFloat { (next() * 2 - 1) * a }
    }

    static func seed(_ r: CGRect) -> UInt64 { UInt64(abs(Int(r.midX * 31 + r.midY * 17 + r.width))) &+ 0x9E37 }

    /// Catmull-Rom through the points, as one smooth stroke.
    static func smooth(_ p: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard p.count > 1 else { return path }
        path.move(to: p[0])
        for i in 0..<(p.count - 1) {
            let p0 = p[max(i - 1, 0)], p1 = p[i], p2 = p[i + 1], p3 = p[min(i + 2, p.count - 1)]
            let c1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6)
            let c2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
            path.addCurve(to: p2, control1: c1, control2: c2)
        }
        return path
    }

    /// A clean ellipse around the control, drawn clockwise from its upper left and closing exactly where it began.
    static func loop(around r: CGRect) -> (CGPath, [CGPoint]) {
        let pad = min(max(min(r.width, r.height) * 0.28, 9), 18)
        let rx = max(r.width / 2 + pad, 20), ry = max(r.height / 2 + pad * 0.8, 15)
        let c = CGPoint(x: r.midX, y: r.midY)
        let start = CGFloat.pi * 0.75
        let path = CGMutablePath()
        path.addArc(center: .zero, radius: 1, startAngle: start, endAngle: start - 2 * .pi, clockwise: true,
                    transform: CGAffineTransform(translationX: c.x, y: c.y).scaledBy(x: rx, y: ry))
        let pts = (0...48).map { i -> CGPoint in
            let a = start - CGFloat(i) / 48 * 2 * .pi
            return CGPoint(x: c.x + rx * cos(a), y: c.y + ry * sin(a))
        }
        return (path, pts)
    }

    /// A straight line just under the control.
    static func underline(_ r: CGRect) -> (CGPath, [CGPoint]) {
        let y = r.minY - 4
        let a = CGPoint(x: r.minX - 2, y: y), b = CGPoint(x: r.maxX + 2, y: y)
        let path = CGMutablePath()
        path.move(to: a); path.addLine(to: b)
        return (path, [a, b])
    }

    /// An exact rounded rectangle around the control, drawn clockwise from its top left and closed where it began.
    static func box(_ r: CGRect) -> (CGPath, [CGPoint]) {
        let b = r.insetBy(dx: -6, dy: -5).integral
        let rad = min(b.height / 2, 10)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: b.minX + rad, y: b.maxY))
        path.addArc(tangent1End: CGPoint(x: b.maxX, y: b.maxY), tangent2End: CGPoint(x: b.maxX, y: b.minY), radius: rad)
        path.addArc(tangent1End: CGPoint(x: b.maxX, y: b.minY), tangent2End: CGPoint(x: b.minX, y: b.minY), radius: rad)
        path.addArc(tangent1End: CGPoint(x: b.minX, y: b.minY), tangent2End: CGPoint(x: b.minX, y: b.maxY), radius: rad)
        path.addArc(tangent1End: CGPoint(x: b.minX, y: b.maxY), tangent2End: CGPoint(x: b.maxX, y: b.maxY), radius: rad)
        path.closeSubpath()
        let pts = [CGPoint(x: b.minX + rad, y: b.maxY), CGPoint(x: b.maxX - rad, y: b.maxY), CGPoint(x: b.maxX, y: b.minY + rad),
                   CGPoint(x: b.minX + rad, y: b.minY), CGPoint(x: b.minX, y: b.maxY - rad), CGPoint(x: b.minX + rad, y: b.maxY)]
        return (path, pts)
    }

    /// A curved arrow coming in from open space toward the control. Returns shaft, head and where the tail is.
    static func arrow(to r: CGRect, within bounds: CGRect) -> (shaft: CGPath, head: CGPath, tail: CGPoint, pts: [CGPoint]) {
        let c = CGPoint(x: r.midX, y: r.midY)
        let length: CGFloat = 118
        // Prefer coming from the upper left; pick the first direction that keeps the tail on screen.
        let dirs: [CGVector] = [CGVector(dx: -0.8, dy: 0.6), CGVector(dx: 0.8, dy: 0.6), CGVector(dx: -0.8, dy: -0.6), CGVector(dx: 0.8, dy: -0.6)]
        let safe = bounds.insetBy(dx: 60, dy: 50)
        func tip(_ d: CGVector) -> CGPoint {
            let tx = abs(d.dx) < 0.001 ? .greatestFiniteMagnitude : (r.width / 2) / abs(d.dx)
            let ty = abs(d.dy) < 0.001 ? .greatestFiniteMagnitude : (r.height / 2) / abs(d.dy)
            let t = min(tx, ty) + 7
            return CGPoint(x: c.x + d.dx * t, y: c.y + d.dy * t)
        }
        var d = dirs[0]
        for cand in dirs {
            let tp = tip(cand)
            if safe.contains(CGPoint(x: tp.x + cand.dx * length, y: tp.y + cand.dy * length)) { d = cand; break }
        }
        let end = tip(d)
        let tail = CGPoint(x: end.x + d.dx * length, y: end.y + d.dy * length)
        let mid = CGPoint(x: (tail.x + end.x) / 2, y: (tail.y + end.y) / 2)
        let perp = CGVector(dx: -d.dy, dy: d.dx)
        let ctrl = CGPoint(x: mid.x + perp.dx * length * 0.22, y: mid.y + perp.dy * length * 0.22)
        var pts: [CGPoint] = []
        for i in 0...16 {
            let t = CGFloat(i) / 16, u = 1 - t
            pts.append(CGPoint(x: u * u * tail.x + 2 * u * t * ctrl.x + t * t * end.x, y: u * u * tail.y + 2 * u * t * ctrl.y + t * t * end.y))
        }
        let shaft = smooth(pts)
        // Head: two short strokes back along the tangent at the tip.
        var tx = end.x - ctrl.x, ty = end.y - ctrl.y
        let len = max(hypot(tx, ty), 0.001); tx /= len; ty /= len
        func back(_ angle: CGFloat) -> CGPoint {
            let ca = cos(angle), sa = sin(angle)
            return CGPoint(x: end.x - (tx * ca - ty * sa) * 15, y: end.y - (tx * sa + ty * ca) * 15)
        }
        let head = CGMutablePath()
        head.move(to: back(0.5)); head.addLine(to: end); head.addLine(to: back(-0.5))
        return (shaft, head, tail, pts)
    }

    /// The pen's path across written text: left to right with a small up-and-down wave.
    static func writing(across f: CGRect, chars: Int) -> [CGPoint] {
        let n = max(chars * 2, 6)
        return (0...n).map { i in
            let t = CGFloat(i) / CGFloat(n)
            return CGPoint(x: f.minX + 4 + (f.width - 8) * t, y: f.midY - 3 + 5 * sin(t * CGFloat(chars) * .pi))
        }
    }

    static func polyline(_ p: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let f = p.first else { return path }
        path.move(to: f)
        p.dropFirst().forEach { path.addLine(to: $0) }
        return path
    }
}

/// Everything Swoop has drawn on one screen. Lives under the companion cursor and outlasts its bubble.
final class InkCanvas {
    let layer = CALayer()
    private(set) var marks: [CALayer] = []
    private let scale: CGFloat
    var hasInk: Bool { !marks.isEmpty }
    /// This canvas's screen, in Cocoa coordinates: lets a mark look at the page behind it.
    var screenFrame: CGRect = .zero
    private var lastLight: Bool?
    /// Fixed page tone instead of sampling the screen (offscreen sheets).
    var forcedLight: Bool?

    /// Words Swoop writes sit on a box that stands out from the page: a white box with black text on a dark page,
    /// a black box with white text on a light one. `apply` paints with the best guess at once, then again if the
    /// page behind `f` (sampled from the screen, Swoop's own windows left out) turns out the other way.
    private func tone(around f: CGRect, _ apply: @escaping (Bool) -> Void) {
        if let f = forcedLight { apply(f); return }
        let guess = lastLight ?? Backdrop.appearanceLight
        apply(guess)
        let local = f.insetBy(dx: -36, dy: -22)
        let global = Backdrop.topLeft(local.offsetBy(dx: screenFrame.minX, dy: screenFrame.minY))
        Task { [weak self] in
            guard let light = await Backdrop.isLight(global) else { return }
            DispatchQueue.main.async {
                self?.lastLight = light
                guard light != guess else { return }
                CATransaction.begin(); CATransaction.setDisableActions(true)
                apply(light)
                CATransaction.commit()
            }
        }
    }

    /// Box and text colours for a page: light page, black box; dark page, white box.
    static func boxColors(light: Bool) -> (box: CGColor, text: NSColor, edge: CGColor) {
        light ? (NSColor(white: 0.04, alpha: 0.9).cgColor, .white, NSColor(white: 1, alpha: 0.08).cgColor)
              : (NSColor(white: 0.98, alpha: 0.96).cgColor, NSColor(white: 0.04, alpha: 1), NSColor(white: 0, alpha: 0.08).cgColor)
    }

    static let defaultInk = NSColor(srgbRed: 0.62, green: 0.48, blue: 0.98, alpha: 1)   // Swoop's light purple, like the status blossom

    static func color(_ name: String?) -> NSColor {
        switch name ?? "" {
        case "red": return NSColor(srgbRed: 1.0, green: 0.27, blue: 0.23, alpha: 1)
        case "orange": return NSColor(srgbRed: 1.0, green: 0.58, blue: 0.0, alpha: 1)
        case "yellow": return NSColor(srgbRed: 1.0, green: 0.8, blue: 0.0, alpha: 1)
        case "green": return NSColor(srgbRed: 0.2, green: 0.78, blue: 0.35, alpha: 1)
        case "blue": return NSColor(srgbRed: 0.04, green: 0.52, blue: 1.0, alpha: 1)
        case "pink": return NSColor(srgbRed: 1.0, green: 0.3, blue: 0.6, alpha: 1)
        case "white": return .white
        case "black": return NSColor(white: 0.08, alpha: 1)
        default: return defaultInk
        }
    }

    /// The handwriting face: the first one this Mac has.
    static let hand: NSFont = {
        // Clean, not scrawled: the rounded system face.
        let base = NSFont.systemFont(ofSize: 24, weight: .semibold)
        if let d = base.fontDescriptor.withDesign(.rounded), let f = NSFont(descriptor: d, size: 24) { return f }
        return base
    }()

    init(scale: CGFloat) {
        self.scale = scale
        layer.masksToBounds = false
    }

    private static let pen = CAMediaTimingFunction(controlPoints: 0.35, 0.05, 0.25, 1)

    private func container() -> CALayer {
        let c = CALayer()
        c.frame = layer.bounds
        c.shadowColor = NSColor.black.cgColor
        c.shadowOpacity = 0.18
        c.shadowRadius = 1.5
        c.shadowOffset = CGSize(width: 0, height: -0.5)
        layer.addSublayer(c)
        marks.append(c)
        return c
    }

    private func draw(_ path: CGPath, in c: CALayer, color: NSColor, width: CGFloat, delay: Double, duration: Double,
                      halo: Bool = true, cap: CAShapeLayerLineCap = .round, pauses: [(at: Double, hold: Double)] = []) {
        var layers: [CAShapeLayer] = []
        if halo {
            let h = CAShapeLayer()
            h.path = path; h.fillColor = nil
            h.strokeColor = NSColor(white: 1, alpha: 0.78).cgColor
            h.lineWidth = width + 3.5; h.lineCap = cap; h.lineJoin = .round
            layers.append(h)
        }
        let s = CAShapeLayer()
        s.path = path; s.fillColor = nil
        s.strokeColor = color.cgColor
        s.lineWidth = width; s.lineCap = cap; s.lineJoin = .round
        layers.append(s)
        for l in layers {
            l.contentsScale = scale
            c.addSublayer(l)
            if pauses.isEmpty {
                let a = CABasicAnimation(keyPath: "strokeEnd")
                a.fromValue = 0; a.toValue = 1
                a.beginTime = CACurrentMediaTime() + delay
                a.duration = duration
                a.timingFunction = InkCanvas.pen
                a.fillMode = .backwards
                l.add(a, forKey: "pen")
            } else {
                // A pen that stops for a moment at a corner, then carries on (how Skydive's marks are drawn).
                let total = duration + pauses.reduce(0) { $0 + $1.hold }
                var values: [Double] = [0], times: [Double] = [0], fns: [CAMediaTimingFunction] = []
                var clock = 0.0, done = 0.0
                for p in pauses.sorted(by: { $0.at < $1.at }) where p.at > done && p.at < 1 {
                    clock += (p.at - done) * duration
                    values.append(p.at); times.append(clock / total); fns.append(InkCanvas.pen)
                    clock += p.hold
                    values.append(p.at); times.append(clock / total); fns.append(CAMediaTimingFunction(name: .linear))
                    done = p.at
                }
                values.append(1); times.append(1); fns.append(InkCanvas.pen)
                let a = CAKeyframeAnimation(keyPath: "strokeEnd")
                a.values = values; a.keyTimes = times.map { NSNumber(value: $0) }; a.timingFunctions = fns
                a.beginTime = CACurrentMediaTime() + delay
                a.duration = total
                a.fillMode = .backwards
                l.add(a, forKey: "pen")
            }
        }
    }

    /// How far along a hand-drawn box (started at its top left) the top-right and bottom-right corners are.
    static func boxCorners(_ r: CGRect) -> (Double, Double) {
        let w = Double(r.width + 12), h = Double(r.height + 10)
        let per = 2 * (w + h) + 16
        return (w / per, (w + h) / per)
    }

    /// Stroke time for a path of this many points of length: quick, but slow enough to watch.
    static func duration(_ pts: [CGPoint], pace: CGFloat = 900) -> Double {
        var len: CGFloat = 0
        for i in 1..<max(pts.count, 1) { len += hypot(pts[i].x - pts[i - 1].x, pts[i].y - pts[i - 1].y) }
        return Double(min(max(len / pace, 0.28), 0.95))
    }

    /// One mark. Returns the pen's route (for the cursor to follow) and how long the pen takes.
    @discardableResult
    func mark(_ shape: InkShape, rect r: CGRect, text: String?, color name: String?, delay: Double) -> (route: [CGPoint], duration: Double) {
        let color = InkCanvas.color(name)
        let c = container()
        switch shape {
        case .circle:
            let (p, pts) = InkPaths.loop(around: r)
            let d = InkCanvas.duration(pts)
            draw(p, in: c, color: color, width: 2.6, delay: delay, duration: d, halo: false)
            return (pts, d)
        case .underline:
            let (p, pts) = InkPaths.underline(r)
            let d = InkCanvas.duration(pts, pace: 700)
            draw(p, in: c, color: color, width: 2.6, delay: delay, duration: d, halo: false)
            return (pts, d)
        case .box:
            let (p, pts) = InkPaths.box(r)
            let d = InkCanvas.duration(pts, pace: 1000)
            let marks = InkCanvas.boxCorners(r)
            draw(p, in: c, color: color, width: 2.6, delay: delay, duration: d, halo: false, pauses: [(marks.0, 0.09), (marks.1, 0.05)])
            return (pts, d + 0.14)
        case .label:
            // An answer: the source boxed, and the answer in a large dark pill just under it (or at the point).
            var route: [CGPoint] = [], total = 0.0
            if r.width >= 2 || r.height >= 2 {
                let (p, pts) = InkPaths.box(r)
                let d = InkCanvas.duration(pts, pace: 1000)
                let marks = InkCanvas.boxCorners(r)
                draw(p, in: c, color: color, width: 2.6, delay: delay, duration: d, halo: false, pauses: [(marks.0, 0.09), (marks.1, 0.05)])
                total = d + 0.14
                route = pts
            }
            let f = pill(text ?? "", under: r, in: c, delay: delay + total + 0.04)
            route.append(CGPoint(x: f.minX + 8, y: f.midY))
            return (route, total + 0.2)
        case .highlight:
            let y = r.midY
            let pts = [CGPoint(x: r.minX - 4, y: y), CGPoint(x: r.maxX + 4, y: y + 1)]
            let path = InkPaths.polyline(pts)
            let marker = (name == nil ? NSColor(srgbRed: 1, green: 0.86, blue: 0.1, alpha: 1) : color).withAlphaComponent(0.36)
            let d = Double(min(max(r.width / 700, 0.25), 0.7))
            draw(path, in: c, color: marker, width: min(max(r.height + 6, 14), 44), delay: delay, duration: d, halo: false, cap: .butt)
            c.shadowOpacity = 0
            return (pts, d)
        case .arrow:
            let a = InkPaths.arrow(to: r, within: layer.bounds)
            let d = InkCanvas.duration(a.pts, pace: 800)
            draw(a.shaft, in: c, color: color, width: 2.6, delay: delay, duration: d, halo: false)
            draw(a.head, in: c, color: color, width: 2.6, delay: delay + d, duration: 0.14, halo: false)
            var route = a.pts
            var total = d + 0.14
            if let t = text, !t.isEmpty {
                // The label sits at the tail, away from the tip.
                let towardLeft = a.tail.x < r.midX
                let (f, wd) = handwrite(t, in: c, anchor: a.tail, leftOf: towardLeft, color: color, delay: delay + total + 0.05)
                route += InkPaths.writing(across: f, chars: t.count)
                total += 0.05 + wd
            }
            return (route, total)
        case .write:
            let t = text ?? ""
            // At a point: start writing there. Beside a control: to its right, or to its left when there is no room.
            let anchor: CGPoint, left: Bool
            if r.width < 2 && r.height < 2 {
                anchor = CGPoint(x: r.minX, y: r.minY); left = false
            } else {
                let roomRight = layer.bounds.maxX - r.maxX > CGFloat(t.count) * 14 + 30
                anchor = CGPoint(x: roomRight ? r.maxX + 8 : r.minX - 8, y: r.midY); left = !roomRight
            }
            let (f, d) = handwrite(t, in: c, anchor: anchor, leftOf: left, color: color, delay: delay)
            return (InkPaths.writing(across: f, chars: t.count), d)
        case .note:
            let f = card(text ?? "", beside: r, in: c, delay: delay)
            return ([CGPoint(x: f.minX, y: f.maxY)], 0.2)
        }
    }

    /// Handwritten words on a rounded box, appearing left to right as if being written. The box is white with black
    /// words on a dark page and black with white words on a light one. `leftOf` true puts the text to the left of
    /// the anchor (it ends there), false to the right, nil centred on it.
    private func handwrite(_ text: String, in c: CALayer, anchor: CGPoint, leftOf: Bool?, color: NSColor, delay: Double) -> (CGRect, Double) {
        let font = InkCanvas.hand
        let size = (text as NSString).size(withAttributes: [.font: font])
        let w = ceil(size.width) + 4, h = ceil(size.height) + 2
        let padX: CGFloat = 14, padY: CGFloat = 5
        var x: CGFloat
        switch leftOf {
        case .some(true): x = anchor.x - w - 6 - padX
        case .some(false): x = anchor.x + 6 + padX
        case .none: x = anchor.x - w / 2
        }
        var y = anchor.y - h / 2
        let b = layer.bounds.insetBy(dx: 8 + padX, dy: 8 + padY)
        x = min(max(x, b.minX), b.maxX - w); y = min(max(y, b.minY), b.maxY - h)
        let frame = CGRect(x: x, y: y, width: w, height: h)

        // The box first, springing in out of a blur; the words then write across it.
        let box = CALayer()
        box.frame = frame.insetBy(dx: -padX, dy: -padY)
        box.cornerRadius = box.frame.height / 2
        box.cornerCurve = .continuous
        box.borderWidth = 0.5
        box.shadowColor = NSColor.black.cgColor
        box.shadowOpacity = 0.22; box.shadowRadius = 7; box.shadowOffset = CGSize(width: 0, height: -2)
        c.addSublayer(box)
        let t = CATextLayer()
        t.frame = frame
        t.contentsScale = scale
        t.alignmentMode = .left
        c.addSublayer(t)
        tone(around: box.frame) { light in
            let k = InkCanvas.boxColors(light: light)
            box.backgroundColor = k.box; box.borderColor = k.edge
            t.string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: k.text])
        }
        let start = CACurrentMediaTime() + delay
        let pop = CASpringAnimation(keyPath: "transform.scale")
        pop.fromValue = 0.9; pop.toValue = 1; pop.stiffness = 300; pop.damping = 22
        pop.beginTime = start; pop.duration = pop.settlingDuration; pop.fillMode = .backwards
        let show = CABasicAnimation(keyPath: "opacity")
        show.fromValue = 0; show.toValue = 1; show.beginTime = start; show.duration = 0.16; show.fillMode = .backwards
        box.add(pop, forKey: "pop"); box.add(show, forKey: "fade")
        let lead = 0.1

        let mask = CAGradientLayer()
        mask.startPoint = CGPoint(x: 0, y: 0.5); mask.endPoint = CGPoint(x: 1, y: 0.5)
        mask.colors = [NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
        mask.locations = [0, 0.8, 1]
        mask.anchorPoint = CGPoint(x: 0, y: 0.5)
        mask.bounds = CGRect(x: 0, y: 0, width: w + 24, height: h + 12)
        mask.position = CGPoint(x: -4, y: h / 2)
        t.mask = mask
        let d = min(max(Double(text.count) * 0.06, 0.4), 2.6)
        let a = CABasicAnimation(keyPath: "bounds.size.width")
        a.fromValue = 0; a.toValue = w + 24
        a.beginTime = start + lead
        a.duration = d
        a.timingFunction = CAMediaTimingFunction(name: .linear)
        a.fillMode = .backwards
        mask.add(a, forKey: "write")
        return (frame, d + lead)
    }

    /// An answer in a large pill under the control (Skydive's answer label), fully rounded: a white pill with black
    /// text on a dark page, a black pill with white text on a light one.
    private func pill(_ text: String, under r: CGRect, in c: CALayer, delay: Double) -> CGRect {
        let font = NSFont.systemFont(ofSize: 21, weight: .medium)
        let maxW: CGFloat = 520, padX: CGFloat = 18, padY: CGFloat = 9
        let bound = (text as NSString).boundingRect(with: CGSize(width: maxW, height: 400), options: [.usesLineFragmentOrigin],
                                                    attributes: [.font: font]).size
        let w = ceil(bound.width) + padX * 2, h = ceil(bound.height) + padY * 2
        let b = layer.bounds.insetBy(dx: 10, dy: 10)
        let point = r.width < 2 && r.height < 2
        var f = CGRect(x: r.minX + (point ? -w / 2 : 0), y: r.minY - h - 14, width: w, height: h)
        if f.minY < b.minY { f.origin.y = r.maxY + 14 }   // no room below: above it
        f.origin.x = min(max(f.origin.x, b.minX), b.maxX - w)
        f.origin.y = min(max(f.origin.y, b.minY), b.maxY - h)
        let p = CALayer()
        p.frame = f
        p.cornerRadius = min(h / 2, 24)
        p.cornerCurve = .continuous
        p.borderWidth = 0.5
        p.shadowColor = NSColor.black.cgColor
        p.shadowOpacity = 0.25; p.shadowRadius = 8; p.shadowOffset = CGSize(width: 0, height: -2)
        let t = CATextLayer()
        t.isWrapped = true
        t.contentsScale = scale
        t.frame = CGRect(x: padX, y: padY - 1, width: w - padX * 2, height: ceil(bound.height) + 2)
        p.addSublayer(t)
        c.addSublayer(p)
        tone(around: f) { light in
            let k = InkCanvas.boxColors(light: light)
            p.backgroundColor = k.box; p.borderColor = k.edge
            t.string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: k.text])
        }
        let start = CACurrentMediaTime() + delay
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0; fade.toValue = 1; fade.beginTime = start; fade.duration = 0.18; fade.fillMode = .backwards
        let rise = CASpringAnimation(keyPath: "transform")
        rise.fromValue = NSValue(caTransform3D: CATransform3DConcat(CATransform3DMakeScale(0.94, 0.94, 1), CATransform3DMakeTranslation(0, 8, 0)))
        rise.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        rise.stiffness = 300; rise.damping = 22; rise.duration = rise.settlingDuration
        rise.beginTime = start; rise.fillMode = .backwards
        p.add(fade, forKey: "fade"); p.add(rise, forKey: "rise")
        // Into focus: a soft blur clears as it arrives (removed afterwards so the text is crisp).
        if let blur = CIFilter(name: "CIGaussianBlur") {
            blur.name = "blur"
            blur.setValue(0, forKey: kCIInputRadiusKey)
            t.filters = [blur]
            let b = CABasicAnimation(keyPath: "filters.blur.inputRadius")
            b.fromValue = 5; b.toValue = 0; b.beginTime = start; b.duration = 0.26; b.fillMode = .backwards
            b.timingFunction = CAMediaTimingFunction(name: .easeOut)
            t.add(b, forKey: "blur")
            DispatchQueue.main.asyncAfter(deadline: .now() + delay + 0.3) { t.filters = nil }
        }
        return f
    }

    /// A small card with one sentence, beside the control (white on a dark page, black on a light one).
    private func card(_ text: String, beside r: CGRect, in c: CALayer, delay: Double) -> CGRect {
        let font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        let maxW: CGFloat = 250, pad: CGFloat = 12
        let bound = (text as NSString).boundingRect(with: CGSize(width: maxW, height: 200), options: [.usesLineFragmentOrigin],
                                                    attributes: [.font: font]).size
        let w = ceil(bound.width) + pad * 2, h = ceil(bound.height) + pad * 1.6
        let b = layer.bounds.insetBy(dx: 10, dy: 10)
        var f = CGRect(x: r.maxX + 14, y: r.maxY - h, width: w, height: h)
        if f.maxX > b.maxX { f.origin.x = r.minX - w - 14 }
        if f.minX < b.minX { f.origin = CGPoint(x: min(max(r.minX, b.minX), b.maxX - w), y: r.minY - h - 12) }
        f.origin.y = min(max(f.origin.y, b.minY), b.maxY - h)

        let p = CALayer()
        p.frame = f
        p.cornerRadius = 12
        p.cornerCurve = .continuous
        p.borderWidth = 0.5
        p.shadowColor = NSColor.black.cgColor
        p.shadowOpacity = 0.3; p.shadowRadius = 10; p.shadowOffset = CGSize(width: 0, height: -3)
        let t = CATextLayer()
        t.string = text
        t.font = font; t.fontSize = 13
        t.isWrapped = true
        t.contentsScale = scale
        t.frame = CGRect(x: pad, y: pad * 0.6, width: w - pad * 2, height: ceil(bound.height) + 2)
        p.addSublayer(t)
        c.addSublayer(p)
        tone(around: f) { light in
            let k = InkCanvas.boxColors(light: light)
            p.backgroundColor = k.box; p.borderColor = k.edge
            t.foregroundColor = k.text.cgColor
        }
        c.shadowOpacity = 0
        let pop = CASpringAnimation(keyPath: "transform.scale")
        pop.fromValue = 0.88; pop.toValue = 1; pop.damping = 16; pop.stiffness = 260
        pop.beginTime = CACurrentMediaTime() + delay; pop.duration = pop.settlingDuration; pop.fillMode = .backwards
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0; fade.toValue = 1; fade.beginTime = pop.beginTime; fade.duration = 0.16; fade.fillMode = .backwards
        p.add(pop, forKey: "pop"); p.add(fade, forKey: "fade")
        return f
    }

    func erase(animated: Bool = true) {
        let old = marks
        marks = []
        guard !old.isEmpty else { return }
        if !animated { old.forEach { $0.removeFromSuperlayer() }; return }
        CATransaction.begin()
        CATransaction.setCompletionBlock { old.forEach { $0.removeFromSuperlayer() } }
        for m in old {
            let a = CABasicAnimation(keyPath: "opacity")
            a.fromValue = m.presentation()?.opacity ?? 1; a.toValue = 0; a.duration = 0.28
            m.opacity = 0
            m.add(a, forKey: "out")
        }
        CATransaction.commit()
    }
}
