import AppKit
import SwoopCore

/// Swoop's app icon, drawn in code. Every style shares the same finish: a rounded square with a soft, light rim
/// just inside its edge, and one frosted mark whose white edge blurs inward into its colour.
/// `Swoop --icon-options <png>` renders all styles side by side; `--app-icon <dir> [style]` writes the icns.
enum IconArt {
    enum Style: String, CaseIterable {
        case blossom, clover, trefoil, twist, seal, bean, moon, eclipse, leaf
        var name: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
    }

    /// What sits in the middle of the shape.
    enum Inner: String, CaseIterable {
        case pointer, eyes, dot, voice, hole, s, option
        var name: String { self == .s ? "S" : rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
    }

    /// "clover" or "clover:eyes".
    static func parse(_ text: String) -> (Style, Inner)? {
        let parts = text.split(separator: ":").map(String.init)
        guard let style = parts.first.flatMap(Style.init(rawValue:)) else { return nil }
        let inner = parts.count > 1 ? Inner(rawValue: parts[1]) ?? .pointer : .pointer
        return (style, inner)
    }

    private static let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
    private static func c(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }

    // Swoop's purples.
    private static let ink = c(0.12, 0.08, 0.22)
    private static let lilacLight = c(0.95, 0.92, 1.0), lilac = c(0.76, 0.66, 0.99), violet = c(0.55, 0.41, 0.95), deepViolet = c(0.40, 0.27, 0.86)

    static func draw(_ style: Style, inner: Inner = .pointer, px: Int, pose: FacePose = FacePose()) -> CGImage? {
        let S = CGFloat(px), k = S / 1024
        guard let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: srgb,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        let mid = CGPoint(x: S / 2, y: S / 2)
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * k, y: y * k) }
        let box = CGRect(x: mid.x - 280 * k, y: mid.y - 280 * k, width: 560 * k, height: 560 * k)
        let glow = c(0.62, 0.48, 0.98, 0.5)
        // Lobes around a circle, like the blossom; `lean` tips each lobe the same way, as if turning.
        func petals(_ n: Double, depth: Double, sharp: Double, rotation: Double, lean: Double = 0, radius: CGFloat = 258) -> CGPath {
            polar(mid, radius * k) { a in
                let a2 = a + lean * sin(n * (a - rotation))
                let lobe = pow(max(0, (1 + cos(n * (a2 - rotation))) / 2), sharp)
                return 1 - depth + depth * lobe
            }
        }
        func lit(_ shape: CGPath) {
            // Hole: the middle is cut out, so the tile shows through like a bead.
            let hole = CGPath(ellipseIn: CGRect(x: mid.x - 84 * k, y: mid.y - 84 * k, width: 168 * k, height: 168 * k), transform: nil)
            frosted(ctx, inner == .hole ? shape.subtracting(hole) : shape, k, light: p(545, 455), radius: 330 * k,
                    colors: [deepViolet, violet, lilac], halo: glow)
        }
        func inkPointer(_ r: CGRect) {
            let m = CGPoint(x: r.midX, y: r.midY)
            func q(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: m.x + x * k, y: m.y + y * k) }
            ctx.saveGState()
            ctx.setFillColor(ink); ctx.setStrokeColor(ink); ctx.setLineCap(.round); ctx.setLineJoin(.round)
            switch inner {
            case .pointer:
                let mark = ChipView.pointer(in: r)
                ctx.addPath(mark); ctx.fillPath()
                ctx.addPath(mark); ctx.setLineWidth(3.2 * r.width / 46); ctx.strokePath()
            case .eyes:
                for dx in [-62.0, 62.0] as [CGFloat] {
                    let e = CGRect(x: m.x + (dx - 26) * k, y: m.y - 36 * k, width: 52 * k, height: 82 * k)
                    ctx.addEllipse(in: e); ctx.setFillColor(ink); ctx.fillPath()
                    ctx.addEllipse(in: CGRect(x: e.midX - 1 * k, y: e.maxY - 30 * k, width: 16 * k, height: 16 * k))
                    ctx.setFillColor(CGColor(gray: 1, alpha: 0.85)); ctx.fillPath()
                }
            case .dot:
                ctx.addEllipse(in: CGRect(x: m.x - 68 * k, y: m.y - 68 * k, width: 136 * k, height: 136 * k)); ctx.fillPath()
            case .voice:
                for (dx, h) in [(-74.0, 118.0), (0.0, 212.0), (74.0, 152.0)] as [(CGFloat, CGFloat)] {
                    let bar = CGRect(x: m.x + (dx - 23) * k, y: m.y - h / 2 * k, width: 46 * k, height: h * k)
                    ctx.addPath(CGPath(roundedRect: bar, cornerWidth: 23 * k, cornerHeight: 23 * k, transform: nil)); ctx.fillPath()
                }
            case .hole:
                break
            case .s:
                let s = CGMutablePath()
                s.addArc(center: q(0, 52), radius: 58 * k, startAngle: 0.3, endAngle: 1.5 * .pi, clockwise: false)
                s.addArc(center: q(0, -64), radius: 58 * k, startAngle: .pi / 2, endAngle: -.pi + 0.3, clockwise: true)
                ctx.addPath(s); ctx.setLineWidth(46 * k); ctx.strokePath()
            case .option:
                let o = CGMutablePath()
                o.move(to: q(-104, 64)); o.addLine(to: q(-34, 64)); o.addLine(to: q(34, -64)); o.addLine(to: q(104, -64))
                o.move(to: q(34, 64)); o.addLine(to: q(104, 64))
                ctx.addPath(o); ctx.setLineWidth(40 * k); ctx.strokePath()
            }
            ctx.restoreGState()
        }
        let plum = (c(0.2, 0.14, 0.38), c(0.07, 0.05, 0.15))
        switch style {
        case .blossom:
            tile(ctx, k, top: plum.0, bottom: plum.1)
            lit(ChipView.blossomPath(in: box, rotation: 0.22, time: 0, energy: 0.6, swell: 0))
            inkPointer(box)
        case .clover:
            tile(ctx, k, top: plum.0, bottom: plum.1)
            lit(petals(4, depth: 0.3, sharp: 0.5, rotation: .pi / 4, radius: 272))
            inkPointer(box)
        case .trefoil:
            tile(ctx, k, top: plum.0, bottom: plum.1)
            lit(petals(3, depth: 0.26, sharp: 0.6, rotation: 3 * .pi / 4, radius: 282))
            inkPointer(box)
        case .twist:
            tile(ctx, k, top: plum.0, bottom: plum.1)
            if inner == .eyes {
                // The character itself, awake: the same outline and eyes the chip and the Dock animate.
                face(ctx, center: mid, radius: 266 * k, pose: pose, k: k, glass: true)
            } else {
                lit(petals(5, depth: 0.2, sharp: 0.55, rotation: 0.3, lean: 0.16, radius: 266))
                inkPointer(box)
            }
        case .seal:
            tile(ctx, k, top: plum.0, bottom: plum.1)
            lit(petals(12, depth: 0.07, sharp: 1, rotation: 0, radius: 262))
            inkPointer(box)
        case .bean:
            tile(ctx, k, top: plum.0, bottom: plum.1)
            let bean = polar(mid, 290 * k) { a in
                let t = a - 0.55
                let ell = 1 / ((cos(t) / 1.1) * (cos(t) / 1.1) + (sin(t) / 0.84) * (sin(t) / 0.84)).squareRoot()
                return ell - 0.22 * pow(max(0, sin(t)), 5)
            }
            lit(centered(bean, at: mid))
            inkPointer(box)
        case .moon:
            tile(ctx, k, top: c(0.16, 0.11, 0.32), bottom: c(0.05, 0.04, 0.12))
            let o = p(482, 482)
            let full = CGPath(ellipseIn: CGRect(x: o.x - 300 * k, y: o.y - 300 * k, width: 600 * k, height: 600 * k), transform: nil)
            let cutC = CGPoint(x: o.x + 120 * k, y: o.y + 92 * k)
            let cut = CGPath(ellipseIn: CGRect(x: cutC.x - 248 * k, y: cutC.y - 248 * k, width: 496 * k, height: 496 * k), transform: nil)
            frosted(ctx, full.subtracting(cut), k, light: CGPoint(x: o.x - 160 * k, y: o.y - 160 * k), radius: 420 * k,
                    colors: [deepViolet, violet, lilac], halo: glow)
            let ptr = softPointer(at: CGPoint(x: cutC.x - 30 * k, y: cutC.y - 20 * k), scale: 15 * k, round: 34 * k)
            frosted(ctx, ptr, k, light: CGPoint(x: ptr.boundingBoxOfPath.midX, y: ptr.boundingBoxOfPath.midY), radius: 160 * k,
                    colors: [lilac, lilacLight], halo: c(0.75, 0.65, 1, 0.7))
        case .eclipse:
            tile(ctx, k, top: c(0.12, 0.08, 0.24), bottom: c(0.03, 0.02, 0.08))
            let disk = CGPath(ellipseIn: CGRect(x: mid.x - 232 * k, y: mid.y - 232 * k, width: 464 * k, height: 464 * k), transform: nil)
            let corona = CGGradient(colorsSpace: srgb, colors: [c(0.85, 0.78, 1, 0.95), c(0.62, 0.48, 0.98, 0.45), c(0.55, 0.41, 0.95, 0)] as CFArray,
                                    locations: [0, 0.35, 1])!
            ctx.drawRadialGradient(corona, startCenter: p(498, 526), startRadius: 228 * k, endCenter: mid, endRadius: 410 * k, options: [])
            ctx.saveGState(); ctx.setShadow(offset: .zero, blur: 30 * k, color: c(1, 1, 1, 0.9))
            ctx.addPath(disk); ctx.setFillColor(c(0.06, 0.04, 0.12)); ctx.fillPath(); ctx.restoreGState()
            ctx.addPath(disk); ctx.setStrokeColor(c(0.95, 0.92, 1, 0.9)); ctx.setLineWidth(5 * k); ctx.strokePath()
            let ptr = softPointer(at: CGPoint(x: mid.x + 8 * k, y: mid.y - 4 * k), scale: 15 * k, round: 34 * k)
            frosted(ctx, ptr, k, light: CGPoint(x: ptr.boundingBoxOfPath.midX, y: ptr.boundingBoxOfPath.midY), radius: 160 * k,
                    colors: [lilac, lilacLight], halo: c(0.75, 0.65, 1, 0.5))
        case .leaf:
            tile(ctx, k, top: plum.0, bottom: plum.1)
            let a = CGPath(ellipseIn: CGRect(x: mid.x + 200 * k - 390 * k, y: mid.y - 390 * k, width: 780 * k, height: 780 * k), transform: nil)
            let b = CGPath(ellipseIn: CGRect(x: mid.x - 200 * k - 390 * k, y: mid.y - 390 * k, width: 780 * k, height: 780 * k), transform: nil)
            var r = CGAffineTransform(translationX: mid.x, y: mid.y).rotated(by: .pi / 4).translatedBy(x: -mid.x, y: -mid.y)
            let leaf = a.intersection(b).copy(using: &r)!
            lit(leaf)
            inkPointer(box)
        }
        return ctx.makeImage()
    }

    /// The macOS icon shape: a rounded square on the 824 pt grid, with the usual soft drop shadow,
    /// a top-to-bottom gradient and a light rim that blurs inward from the edge, brightest along the top.
    private static func tile(_ ctx: CGContext, _ k: CGFloat, top: CGColor, bottom: CGColor, rim: CGFloat = 0.7) {
        let r = CGRect(x: 100 * k, y: 100 * k, width: 824 * k, height: 824 * k)
        let shape = CGPath(roundedRect: r, cornerWidth: 186 * k, cornerHeight: 186 * k, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -10 * k), blur: 24 * k, color: CGColor(gray: 0, alpha: 0.32))
        ctx.addPath(shape); ctx.setFillColor(bottom); ctx.fillPath()
        ctx.restoreGState()
        ctx.saveGState()
        ctx.addPath(shape); ctx.clip()
        let g = CGGradient(colorsSpace: srgb, colors: [top, bottom] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(g, start: CGPoint(x: r.midX, y: r.maxY), end: CGPoint(x: r.midX, y: r.minY), options: [])
        innerGlow(ctx, shape, blur: 30 * k, offset: -8 * k, alpha: rim)
        innerGlow(ctx, shape, blur: 8 * k, offset: -2 * k, alpha: rim * 0.6)
        ctx.addPath(shape); ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.16)); ctx.setLineWidth(5 * k); ctx.strokePath()
        ctx.restoreGState()
    }

    /// A frosted mark: lit gradient, a white edge that blurs inward, a thin pale rim, and an optional coloured halo.
    private static func frosted(_ ctx: CGContext, _ path: CGPath, _ k: CGFloat, light: CGPoint, radius: CGFloat, colors: [CGColor],
                                halo: CGColor?, evenOdd: Bool = false, edge: CGFloat = 1, rim: CGColor? = nil) {
        if let halo {
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -6 * k), blur: 70 * k, color: halo)
            ctx.addPath(path); ctx.setFillColor(colors.last!); ctx.fillPath(using: evenOdd ? .evenOdd : .winding)
            ctx.restoreGState()
        }
        ctx.saveGState()
        ctx.addPath(path); ctx.clip(using: evenOdd ? .evenOdd : .winding)
        let g = CGGradient(colorsSpace: srgb, colors: colors as CFArray, locations: nil)!
        ctx.drawRadialGradient(g, startCenter: light, startRadius: 0, endCenter: light, endRadius: radius, options: [.drawsAfterEndLocation])
        // Strong near the edge, fading inward: the white, blurry border.
        innerGlow(ctx, path, blur: 80 * k, offset: 0, alpha: 0.9 * edge, evenOdd: evenOdd)
        innerGlow(ctx, path, blur: 34 * k, offset: 0, alpha: edge, evenOdd: evenOdd)
        innerGlow(ctx, path, blur: 10 * k, offset: 0, alpha: edge, evenOdd: evenOdd)
        ctx.restoreGState()
        ctx.addPath(path); ctx.setStrokeColor(rim ?? c(0.86, 0.8, 1.0, 0.7)); ctx.setLineWidth(4 * k); ctx.strokePath()
    }

    /// White light cast inward from a shape's edge (call while clipped to the shape).
    private static func innerGlow(_ ctx: CGContext, _ path: CGPath, blur: CGFloat, offset: CGFloat, alpha: CGFloat, evenOdd: Bool = false,
                                  color: CGColor? = nil) {
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: offset), blur: blur, color: (color ?? CGColor(gray: 1, alpha: 1)).copy(alpha: alpha) ?? CGColor(gray: 1, alpha: alpha))
        let outside = CGMutablePath()
        outside.addRect(CGRect(x: -4096, y: -4096, width: 12288, height: 12288))
        outside.addPath(path)
        ctx.addPath(outside); ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        // Even-odd fills everything outside the shape (and, for a ring, its hole): only the shadow lands inside.
        ctx.fillPath(using: .evenOdd)
        _ = evenOdd
        ctx.restoreGState()
    }


    /// The board: every style large with its name, then each at Dock size on a light and a dark strip.
    static func optionsSheet(_ out: String, items: [(Style, Inner)] = Style.allCases.map { ($0, .pointer) }) {
        let styles = items
        let cols = styles.count > 9 ? 6 : styles.count > 6 ? 5 : 3, rows = (styles.count + cols - 1) / cols
        let cell: CGFloat = 420, pad: CGFloat = 40
        let W = CGFloat(cols) * cell + pad * 2, stripH: CGFloat = 120
        let H = CGFloat(rows) * (cell + 50) + pad * 2 + stripH * 2 + 30
        guard let ctx = CGContext(data: nil, width: Int(W), height: Int(H), bitsPerComponent: 8, bytesPerRow: 0, space: srgb,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        ctx.setFillColor(c(0.955, 0.95, 0.965)); ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        let label: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 22, weight: .semibold), .foregroundColor: NSColor(white: 0.15, alpha: 1)]
        for (i, s) in styles.enumerated() {
            let col = CGFloat(i % cols), row = CGFloat(i / cols)
            let x = pad + col * cell, top = H - pad - row * (cell + 50)
            if let img = draw(s.0, inner: s.1, px: 1024) { ctx.draw(img, in: CGRect(x: x + 20, y: top - cell + 20, width: cell - 40, height: cell - 40)) }
            let t = NSAttributedString(string: s.1 == .pointer ? "\(i + 1)  \(s.0.name)" : "\(i + 1)  \(s.0.name) \u{00B7} \(s.1.name)", attributes: label)
            t.draw(at: CGPoint(x: x + (cell - t.size().width) / 2, y: top - cell - 14))
        }
        for (j, dark) in [false, true].enumerated() {
            let y = CGFloat(1 - j) * stripH + 10
            ctx.setFillColor(dark ? c(0.14, 0.14, 0.16) : c(0.86, 0.86, 0.88))
            ctx.fill(CGRect(x: pad, y: y, width: W - pad * 2, height: stripH - 10))
            for (i, s) in styles.enumerated() {
                let x = pad + 40 + CGFloat(i) * ((W - pad * 2 - 80) / CGFloat(styles.count))
                if let img = draw(s.0, inner: s.1, px: 128) { ctx.draw(img, in: CGRect(x: x + 40, y: y + (stripH - 10 - 64) / 2, width: 64, height: 64)) }
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        if let img = ctx.makeImage() {
            try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
        }
    }
}

extension IconArt {
    /// Moves a path so the middle of its bounds sits on `point`.
    fileprivate static func centered(_ path: CGPath, at point: CGPoint) -> CGPath {
        let b = path.boundingBoxOfPath
        var t = CGAffineTransform(translationX: point.x - b.midX, y: point.y - b.midY)
        return path.copy(using: &t) ?? path
    }
}

extension IconArt {
    /// Swoop's pointer (the same outline as `ChipView.pointer`) at `center`, its corners rounded by `round`.
    fileprivate static func softPointer(at center: CGPoint, scale s: CGFloat, round: CGFloat, angle: CGFloat = 0) -> CGPath {
        let ca = cos(angle), sa = sin(angle)
        let pts = [(-6.0, 7.0), (7.0, 1.0), (0.5, -0.5), (-2.0, -8.0)].map { (x: CGFloat, y: CGFloat) in
            CGPoint(x: center.x + (x * ca - y * sa) * s, y: center.y + (x * sa + y * ca) * s) }
        let poly = CGMutablePath(); poly.addLines(between: pts); poly.closeSubpath()
        return poly.union(poly.copy(strokingWithWidth: round, lineCap: .round, lineJoin: .round, miterLimit: 10))
    }
}


extension IconArt {
    /// A closed shape traced around `center`: radius `R` times `f(angle)`.
    fileprivate static func polar(_ center: CGPoint, _ R: CGFloat, steps: Int = 480, _ f: (Double) -> Double) -> CGPath {
        let path = CGMutablePath()
        for i in 0...steps {
            let a = Double(i) / Double(steps) * 2 * .pi
            let r = R * CGFloat(f(a))
            let pt = CGPoint(x: center.x + r * CGFloat(cos(a)), y: center.y + r * CGFloat(sin(a)))
            i == 0 ? path.move(to: pt) : path.addLine(to: pt)
        }
        path.closeSubpath()
        return path
    }
}

// MARK: The character

extension IconArt {
    /// The Twist's outline, eyes and glints for `pose`, centred on `center` with body radius `radius` (y up).
    static func facePaths(center: CGPoint, radius: CGFloat, pose: FacePose, eyeScale: CGFloat = 1) -> (body: CGPath, eyes: CGPath, glints: CGPath) {
        func pt(_ p: (Double, Double)) -> CGPoint { CGPoint(x: center.x + CGFloat(p.0) * radius, y: center.y + CGFloat(p.1) * radius) }
        let body = CGMutablePath()
        body.addLines(between: FaceShape.body(pose).map(pt)); body.closeSubpath()
        let eyes = CGMutablePath()
        for e in FaceShape.eyes(pose) {
            // Bigger eyes for tiny sizes (the menu bar): scaled about each eye's own middle.
            let pts = e.map(pt)
            let mx = pts.map(\.x).reduce(0, +) / CGFloat(pts.count), my = pts.map(\.y).reduce(0, +) / CGFloat(pts.count)
            eyes.addLines(between: pts.map { CGPoint(x: mx + ($0.x - mx) * eyeScale, y: my + ($0.y - my) * eyeScale) })
            eyes.closeSubpath()
        }
        let glints = CGMutablePath()
        for g in FaceShape.glints(pose) {
            let c = pt((g.x, g.y)), r = CGFloat(g.r) * radius
            glints.addEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
        }
        return (body, eyes, glints)
    }

    /// The character drawn in the icon's finish: frosted body with the white blurry edge, dark eyes, white glints.
    static func face(_ ctx: CGContext, center: CGPoint, radius: CGFloat, pose: FacePose, k: CGFloat, glow: CGFloat = 1, glass: Bool = false) {
        let f = facePaths(center: center, radius: radius, pose: pose)
        if glass {
            // A glass piece sits above the tile: a soft contact shadow under it first.
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -20 * k), blur: 38 * k, color: c(0.03, 0.01, 0.1, 0.7))
            ctx.addPath(f.body); ctx.setFillColor(c(0.3, 0.2, 0.6)); ctx.fillPath()
            ctx.restoreGState()
        }
        let lightAt = CGPoint(x: center.x + 0.12 * radius, y: center.y - 0.2 * radius + CGFloat(pose.lift) * radius)
        let dimmed = CGFloat(pose.dim)
        frosted(ctx, f.body, k, light: lightAt, radius: radius * 1.24,
                colors: [mixed(deepViolet, c(0.26, 0.18, 0.5), dimmed * 0.5), mixed(violet, c(0.42, 0.33, 0.7), dimmed * 0.5),
                         mixed(lilac, c(0.62, 0.56, 0.82), dimmed * 0.5)],
                halo: c(0.62, 0.48, 0.98, 0.5 * (1 - 0.6 * dimmed) * glow),
                // On a light background the white edge would melt into it: softer, with a violet rim.
                edge: glass ? 0.45 : (glow < 1 ? 0.5 : 1), rim: glow < 1 ? c(0.5, 0.36, 0.92, 0.55) : nil)
        if glass { glassDepth(ctx, f.body, k: k); glassLight(ctx, f.body, k: k) }
        ctx.addPath(f.eyes); ctx.setFillColor(ink); ctx.fillPath()
        ctx.addPath(f.glints); ctx.setFillColor(CGColor(gray: 1, alpha: 0.88)); ctx.fillPath()
        if pose.zz > 0.02 { zees(ctx, center: center, radius: radius, pose: pose) }
    }

    /// Two small "z"s drifting up and right while it sleeps.
    static func zees(_ ctx: CGContext, center: CGPoint, radius: CGFloat, pose: FacePose) {
        for i in 0..<2 {
            let ph = (pose.zzPhase + Double(i) * 0.5).truncatingRemainder(dividingBy: 1)
            let a = CGFloat(sin(ph * .pi) * pose.zz)
            guard a > 0.02 else { continue }
            let size = radius * (0.15 + 0.1 * CGFloat(ph))
            let x = center.x + radius * (0.85 + 0.75 * CGFloat(ph)), y = center.y + radius * (0.05 + 0.45 * CGFloat(ph))
            let z = CGMutablePath()
            z.move(to: CGPoint(x: x, y: y + size)); z.addLine(to: CGPoint(x: x + size, y: y + size))
            z.addLine(to: CGPoint(x: x, y: y)); z.addLine(to: CGPoint(x: x + size, y: y))
            ctx.saveGState()
            ctx.addPath(z); ctx.setStrokeColor(c(0.86, 0.8, 1, a * 0.9)); ctx.setLineWidth(max(1, radius * 0.06))
            ctx.setLineCap(.round); ctx.setLineJoin(.round); ctx.strokePath()
            ctx.restoreGState()
        }
    }

    private static func mixed(_ a: CGColor, _ b: CGColor, _ t: CGFloat) -> CGColor {
        let x = a.components ?? [0, 0, 0, 1], y = b.components ?? [0, 0, 0, 1]
        return c(x[0] + (y[0] - x[0]) * t, x[1] + (y[1] - x[1]) * t, x[2] + (y[2] - x[2]) * t, x[3])
    }

    /// A filmstrip of the character's moods, simulated with the real `Face` at 60 fps: one row per scene,
    /// a frame every `every` seconds. Checks the motion frame by frame without a screen recording.
    static func faceSheet(_ out: String) {
        struct Scene { let name: String; let seconds: Double; let every: Double; let drive: (Face, Double) -> (Bool, Double, Bool) }
        let scenes: [Scene] = [
            Scene(name: "Awake", seconds: 4.2, every: 0.35) { _, _ in (false, 0, false) },
            Scene(name: "Listening", seconds: 3.0, every: 0.25) { _, t in (true, 0.5 + 0.4 * sin(t * 9), false) },
            Scene(name: "Thinking", seconds: 3.0, every: 0.25) { _, _ in (false, 0, true) },
            Scene(name: "Happy", seconds: 1.8, every: 0.15) { f, t in if t == 0 { f.cheer() }; return (false, 0, false) },
            Scene(name: "Falling asleep", seconds: 3.6, every: 0.3) { _, _ in (false, 0, false) },
            Scene(name: "Waking", seconds: 1.2, every: 0.1) { _, _ in (true, 0.6, false) },
        ]
        let cols = 12, cell: CGFloat = 150, labelW: CGFloat = 170, pad: CGFloat = 30
        let W = labelW + CGFloat(cols) * cell + pad * 2, H = CGFloat(scenes.count) * cell + pad * 2
        guard let ctx = CGContext(data: nil, width: Int(W), height: Int(H), bitsPerComponent: 8, bytesPerRow: 0, space: srgb,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        ctx.setFillColor(c(0.955, 0.95, 0.965)); ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        let label: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 18, weight: .semibold), .foregroundColor: NSColor(white: 0.15, alpha: 1)]
        for (row, s) in scenes.enumerated() {
            let f = Face(seed: 7)
            if s.name == "Falling asleep" { f.sleepAfter = 1.0 }
            if s.name == "Waking" { f.sleepAfter = 0.5; for _ in 0..<300 { f.step(1.0 / 60) } }
            let y = H - pad - CGFloat(row + 1) * cell
            NSAttributedString(string: s.name, attributes: label).draw(at: CGPoint(x: pad, y: y + cell / 2 - 10))
            var t = 0.0, next = 0.0, col = 0
            while col < cols && t <= s.seconds + 1e-6 {
                let (speaking, level, working) = s.drive(f, t)
                let pose = f.step(1.0 / 60, speaking: speaking, level: level, working: working)
                if t >= next - 1e-6 {
                    let r = CGRect(x: pad + labelW + CGFloat(col) * cell + 6, y: y + 6, width: cell - 12, height: cell - 12)
                    ctx.addPath(CGPath(roundedRect: r, cornerWidth: 26, cornerHeight: 26, transform: nil))
                    ctx.setFillColor(c(0.12, 0.08, 0.24)); ctx.fillPath()
                    face(ctx, center: CGPoint(x: r.midX, y: r.midY - 4), radius: 42, pose: pose, k: 42 / 266)
                    col += 1; next += s.every
                }
                t += 1.0 / 60
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        if let img = ctx.makeImage() {
            try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
        }
    }
}

extension IconArt {
    /// The menu bar glyph: the Twist's silhouette with its eyes cut out (a template image, so macOS tints it for light
    /// and dark menu bars). Awake: open eyes; off: shut "‿" eyes.
    static func menuBarImage(awake: Bool) -> NSImage {
        let img = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            var pose = FacePose()
            pose.open = awake ? 1 : 0
            let f = facePaths(center: CGPoint(x: rect.midX, y: rect.midY), radius: 8.4, pose: pose, eyeScale: 1.45)
            let cut = CGMutablePath()
            cut.addPath(f.body); cut.addPath(f.eyes)
            ctx.addPath(cut); ctx.setFillColor(.black); ctx.fillPath(using: .evenOdd)
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = "Swoop"
        return img
    }
}

extension IconArt {
    /// Light on glass, over an already lit body: a crisp bright band just inside the edge (the thickness of the glass),
    /// a reflection with a clean lower edge across the upper left, and a specular rim that is bright where the light
    /// hits (top left) and catches again on the far edge (bottom right).
    static func glassLight(_ ctx: CGContext, _ body: CGPath, k: CGFloat) {
        let b = body.boundingBoxOfPath
        ctx.saveGState()
        ctx.addPath(body); ctx.clip()
        // The glass's thickness: a thin, crisp white band right inside the edge.
        innerGlow(ctx, body, blur: 7 * k, offset: 0, alpha: 0.95)
        // The reflection: a tilted oval cut by the body, bright at its top and fading to its clean lower edge.
        ctx.saveGState()
        let oval = CGMutablePath()
        var t = CGAffineTransform(translationX: b.minX + b.width * 0.34, y: b.minY + b.height * 0.8).rotated(by: 0.5)
        oval.addEllipse(in: CGRect(x: -b.width * 0.42, y: -b.height * 0.2, width: b.width * 0.84, height: b.height * 0.4), transform: t)
        ctx.addPath(oval); ctx.clip()
        let gloss = CGGradient(colorsSpace: srgb, colors: [c(1, 1, 1, 0.5), c(1, 1, 1, 0.16), c(1, 1, 1, 0.04)] as CFArray, locations: [0, 0.6, 1])!
        ctx.drawLinearGradient(gloss, start: CGPoint(x: b.minX + b.width * 0.2, y: b.maxY), end: CGPoint(x: b.minX + b.width * 0.5, y: b.minY + b.height * 0.5), options: [])
        _ = t; t = .identity
        ctx.restoreGState()
        // The specular rim: the outline as a band, lit along a diagonal.
        ctx.saveGState()
        ctx.addPath(body)
        ctx.setLineWidth(22 * k)
        ctx.setLineJoin(.round)
        ctx.replacePathWithStrokedPath()
        ctx.clip()
        let rim = CGGradient(colorsSpace: srgb, colors: [c(1, 1, 1, 1), c(1, 1, 1, 0.55), c(1, 1, 1, 0), c(1, 1, 1, 0.12), c(1, 1, 1, 0.75)] as CFArray,
                             locations: [0, 0.25, 0.5, 0.75, 1])!
        ctx.drawLinearGradient(rim, start: CGPoint(x: b.minX, y: b.maxY), end: CGPoint(x: b.maxX, y: b.minY), options: [])
        ctx.restoreGState()
        ctx.restoreGState()
    }
}

extension IconArt {
    /// Depth in a thick piece of glass: a dark band inside the rim all round (the edge seen through the glass), and the
    /// bottom inside falling into shadow, so the piece looks solid, lit from above.
    static func glassDepth(_ ctx: CGContext, _ body: CGPath, k: CGFloat) {
        ctx.saveGState()
        ctx.addPath(body); ctx.clip()
        // The band of shadow just inside the edge.
        innerGlow(ctx, body, blur: 46 * k, offset: 0, alpha: 0.55, color: c(0.16, 0.07, 0.42))
        // Light falling off toward the bottom: shadow comes in through the lower edge.
        innerGlow(ctx, body, blur: 70 * k, offset: 46 * k, alpha: 0.6, color: c(0.12, 0.04, 0.34))
        ctx.restoreGState()
    }
}
