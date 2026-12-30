import AppKit
import SwoopCore
import Vision

/// Swoop's eyes, on demand. One screenshot of the front window with the controls numbered by their #IDs (so a small
/// local vision model can answer with an id instead of guessing pixels), and on canvas apps a labelled pixel grid
/// (so it can say where a shape is). The picture goes to the local Gemma model; it never leaves the Mac.
enum Eyes {
    struct Look {
        let shot: Capture.Shot
        let marked: [Int]          // element ids drawn on the picture
        let grid: Bool
        let words: [Element]       // text read off the picture (on-device OCR), ids from 100000, frames in screen points
    }

    static let ocrBase = 100_000

    /// Lines that read as one phrase: a heading wrapped onto two lines ("Component" over "behaviours"). Extra
    /// candidates for "where is", ids from 200000.
    static func phrases(_ words: [Element]) -> [Element] {
        var out: [Element] = []
        let sorted = words.sorted { $0.frame.minY < $1.frame.minY }
        for (i, a) in sorted.enumerated() {
            for b in sorted[(i + 1)...].prefix(6) {
                let gap = b.frame.minY - a.frame.maxY
                guard gap >= -2, gap <= a.frame.height * 0.8, abs(b.frame.minX - a.frame.minX) < max(8, a.frame.height * 0.6),
                      abs(b.frame.height - a.frame.height) < a.frame.height * 0.35 else { continue }
                out.append(Element(id: 200_000 + out.count, role: "AXStaticText", subrole: "OCR", label: a.label + " " + b.label,
                                   value: "", placeholder: "", frame: a.frame.union(b.frame), enabled: true))
                break
            }
        }
        return out
    }

    /// Text in the picture with where it is, read on this Mac (Apple Vision, no model). Finds words Accessibility
    /// cannot see: on a canvas, in images, in video frames.
    static func readText(_ image: CGImage, frame: CGRect, words: Bool = false) -> [Element] {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        // UI labels are not sentences; words on a whiteboard are, and correction helps small text there.
        req.usesLanguageCorrection = words
        let h = VNImageRequestHandler(cgImage: image, options: [:])
        try? h.perform([req])
        var out: [Element] = []
        for (i, o) in (req.results ?? []).enumerated() {
            guard let c = o.topCandidates(1).first, c.confidence >= 0.3 else { continue }
            let t = c.string.trimmingCharacters(in: .whitespaces)
            guard !t.isEmpty else { continue }
            let b = o.boundingBox   // 0...1, origin bottom-left
            let r = CGRect(x: frame.minX + b.minX * frame.width, y: frame.minY + (1 - b.maxY) * frame.height,
                           width: b.width * frame.width, height: b.height * frame.height)
            out.append(Element(id: ocrBase + i, role: "AXStaticText", subrole: "OCR", label: t, value: "", placeholder: "",
                               frame: r, enabled: true))
        }
        return out
    }

    static let markColor = CGColor(srgbRed: 1, green: 0.16, blue: 0.78, alpha: 1)

    static func look(pid: pid_t, elements els: [Element], request: String, grid: Bool, window: CGRect? = nil, maxEdge: CGFloat = 1280) async -> Look? {
        // One capture, sharp enough to read small canvas text; the model gets a smaller copy.
        guard let (full, frame) = await Capture.windowImage(pid: pid, maxEdge: 2560, near: window) else { return nil }
        let words = readText(full, frame: frame).filter { w in
            // Skip what Accessibility already has (same words in the same place).
            !els.contains { $0.frame.intersects(w.frame) && Norm.text($0.label).contains(Norm.text(w.label)) }
        }
        let k = min(1, maxEdge / CGFloat(max(full.width, full.height)))
        let W = (CGFloat(full.width) * k).rounded(), H = (CGFloat(full.height) * k).rounded()
        let image = full
        guard let ctx = CGContext(data: nil, width: Int(W), height: Int(H), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: W, height: H))
        // Picture pixels, top-left origin, for a global top-left rect.
        func px(_ r: CGRect) -> CGRect {
            CGRect(x: (r.minX - frame.minX) * W / frame.width, y: (r.minY - frame.minY) * H / frame.height,
                   width: r.width * W / frame.width, height: r.height * H / frame.height)
        }
        // CoreGraphics draws bottom-up.
        func flip(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: H - r.maxY, width: r.width, height: r.height) }

        // No grid: Gemma gives positions on a 0-1000 scale across and down the picture (its own habit, measured within
        // ~30 px on a Figma canvas) and ignores pixel labels. `grid` now only means "positions are allowed".
        let drawGrid = false
        if drawGrid { Eyes.drawGrid(ctx, W: W, H: H) }
        // Numbers on the controls, and on canvas words (which have no control) when there is a canvas.
        // On a canvas only its words get numbers: app panels report rows far wider than they look and would cover it.
        let picks = grid ? Array(words.prefix(100)) : marks(els, window: frame, request: request)
        let font = NSFont.boldSystemFont(ofSize: 10)
        for e in picks {
            let r = px(e.frame).intersection(CGRect(x: 0, y: 0, width: W, height: H))
            guard r.width > 4, r.height > 4 else { continue }
            ctx.setStrokeColor(markColor)
            ctx.setLineWidth(1.5)
            ctx.stroke(flip(r).insetBy(dx: 0.75, dy: 0.75))
            tag("\(e.id)", at: CGPoint(x: r.minX, y: r.minY), ctx: ctx, H: H, font: font, fill: markColor)
        }
        guard let out = ctx.makeImage() else { return nil }
        let rep = NSBitmapImageRep(cgImage: out)
        guard let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.72]) else { return nil }
        // The last look, for diagnosing a wrong answer (local only, overwritten each time).
        let logs = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Swoop")
        try? jpeg.write(to: logs.appendingPathComponent("last-look.jpg"))
        return Look(shot: Capture.Shot(jpeg: jpeg, pixelSize: CGSize(width: W, height: H), frame: frame), marked: picks.map(\.id), grid: grid || drawGrid,
                    words: words)
    }

    /// Which controls get a number: things you can click and pictures, the ones that share words with the request
    /// first, then the largest; at most 120, and none hidden under a bigger mark that covers almost the same place.
    static func marks(_ els: [Element], window: CGRect, request: String) -> [Element] {
        let words = Set(Norm.text(request).split(separator: " ").map(String.init).filter { $0.count >= 3 })
        let pool = els.filter { e in
            (e.kind.actionable || e.kind == .image) && e.frame.width >= 12 && e.frame.height >= 10 && window.intersects(e.frame)
                && e.frame.width < window.width * 0.95
        }
        func score(_ e: Element) -> Double {
            var s = log(Double(max(e.frame.width * e.frame.height, 1)))
            for t in e.labelTokens where words.contains(t) { s += 6 }
            if e.kind == .image { s += 1 }
            return s
        }
        var chosen: [Element] = []
        for e in pool.sorted(by: { score($0) > score($1) }) {
            if chosen.count >= 120 { break }
            let overlaps = chosen.contains { c in
                let i = c.frame.intersection(e.frame)
                return !i.isNull && i.width * i.height > 0.85 * min(c.frame.width * c.frame.height, e.frame.width * e.frame.height)
            }
            if !overlaps { chosen.append(e) }
        }
        return chosen
    }

    /// Faint lines every 100 picture pixels, numbered along the top and the left, so positions can be read off.
    static func drawGrid(_ ctx: CGContext, W: CGFloat, H: CGFloat) {
        let line = CGColor(srgbRed: 0.2, green: 0.8, blue: 1, alpha: 0.35)
        ctx.setStrokeColor(line)
        ctx.setLineWidth(1)
        let font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        let label = CGColor(srgbRed: 0.05, green: 0.35, blue: 0.55, alpha: 0.9)
        var x: CGFloat = 100
        while x < W {
            ctx.move(to: CGPoint(x: x, y: 0)); ctx.addLine(to: CGPoint(x: x, y: H)); ctx.strokePath()
            tag("\(Int(x))", at: CGPoint(x: x + 2, y: 2), ctx: ctx, H: H, font: font, fill: label)
            x += 100
        }
        var y: CGFloat = 100
        while y < H {
            ctx.move(to: CGPoint(x: 0, y: H - y)); ctx.addLine(to: CGPoint(x: W, y: H - y)); ctx.strokePath()
            tag("\(Int(y))", at: CGPoint(x: 2, y: y + 2), ctx: ctx, H: H, font: font, fill: label)
            y += 100
        }
    }

    /// A small filled tag with white text whose top-left corner is at `p` (picture pixels, top-left origin).
    static func tag(_ text: String, at p: CGPoint, ctx: CGContext, H: CGFloat, font: NSFont, fill: CGColor) {
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
        let s = NSAttributedString(string: text, attributes: attrs)
        let size = s.size()
        let box = CGRect(x: p.x, y: H - p.y - size.height - 2, width: size.width + 6, height: size.height + 2)
        ctx.setFillColor(fill)
        ctx.fill(box)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        s.draw(at: CGPoint(x: box.minX + 3, y: box.minY + 1))
        NSGraphicsContext.restoreGraphicsState()
    }
}
