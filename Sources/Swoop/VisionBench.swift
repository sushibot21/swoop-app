import AppKit
import SwoopCore

/// `--vision-bench`: the same made-up app screen (numbered marks, like Swoop's looks) and the same questions to Groq's
/// vision models and the local Gemma models. Scores right answers and times each. No real screen is sent anywhere.
enum VisionBench {
    struct Item { let id: Int; let rect: CGRect; let draw: (CGContext, CGRect) -> Void }

    static let questions: [(String, String)] = [
        ("Which number is the red button?", "44"),
        ("Which number is the bar chart?", "85"),
        ("Which number is the picture of the sun?", "71"),
        ("Which number is the switch that is turned on?", "102"),
        ("Which number is the dark card with the moon?", "149"),
        ("Which number is the blue button at the bottom right?", "136"),
        ("What total amount is shown on the screen? Answer with the amount only.", "$4.2M"),
        ("Which number is the video thumbnail with a play symbol?", "63"),
    ]

    static let system = """
    You look at a screenshot of a Mac app. Most things on it have a small red tag with a number at their top left corner.
    Answer with the number only (for example 27). When the question asks for a value, answer with the value only.
    """

    /// The made-up screen, 1280 × 800, with marks drawn the way Swoop draws them.
    static func image() -> Data? {
        let W: CGFloat = 1280, H: CGFloat = 800
        guard let ctx = CGContext(data: nil, width: Int(W), height: Int(H), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // Top-left rects, flipped for CoreGraphics.
        func f(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: H - r.maxY, width: r.width, height: r.height) }
        func fill(_ r: CGRect, _ c: NSColor, radius: CGFloat = 8) {
            ctx.setFillColor(c.cgColor)
            ctx.addPath(CGPath(roundedRect: f(r), cornerWidth: radius, cornerHeight: radius, transform: nil))
            ctx.fillPath()
        }
        func text(_ s: String, _ p: CGPoint, size: CGFloat = 15, color: NSColor = NSColor(white: 0.15, alpha: 1), bold: Bool = false) {
            let font = bold ? NSFont.boldSystemFont(ofSize: size) : NSFont.systemFont(ofSize: size)
            let a = NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color])
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            a.draw(at: CGPoint(x: p.x, y: H - p.y - a.size().height))
            NSGraphicsContext.restoreGraphicsState()
        }
        fill(CGRect(x: 0, y: 0, width: W, height: H), NSColor(white: 0.97, alpha: 1), radius: 0)
        fill(CGRect(x: 0, y: 0, width: W, height: 64), NSColor(white: 0.93, alpha: 1), radius: 0)

        var items: [Item] = []
        func item(_ id: Int, _ r: CGRect, _ d: @escaping (CGContext, CGRect) -> Void) { items.append(Item(id: id, rect: r, draw: d)) }
        item(12, CGRect(x: 24, y: 14, width: 320, height: 36)) { _, r in fill(r, .white); text("Search", CGPoint(x: r.minX + 14, y: r.minY + 9), color: .gray) }
        item(27, CGRect(x: 900, y: 14, width: 100, height: 36)) { _, r in fill(r, NSColor(white: 0.86, alpha: 1)); text("Share", CGPoint(x: r.minX + 28, y: r.minY + 9)) }
        item(31, CGRect(x: 1012, y: 14, width: 110, height: 36)) { _, r in fill(r, NSColor(srgbRed: 0.15, green: 0.42, blue: 0.98, alpha: 1)); text("Export", CGPoint(x: r.minX + 30, y: r.minY + 9), color: .white) }
        item(44, CGRect(x: 1134, y: 14, width: 110, height: 36)) { _, r in fill(r, NSColor(srgbRed: 0.92, green: 0.2, blue: 0.2, alpha: 1)); text("Remove", CGPoint(x: r.minX + 26, y: r.minY + 9), color: .white) }
        item(58, CGRect(x: 40, y: 96, width: 360, height: 40)) { _, r in text("Quarterly report", CGPoint(x: r.minX, y: r.minY + 4), size: 28, bold: true) }
        item(63, CGRect(x: 40, y: 170, width: 260, height: 160)) { c, r in
            fill(r, NSColor(srgbRed: 0.1, green: 0.55, blue: 0.3, alpha: 1))
            let m = CGPoint(x: r.midX, y: r.midY)
            c.setFillColor(NSColor.white.cgColor)
            c.move(to: CGPoint(x: m.x - 18, y: H - (m.y - 24))); c.addLine(to: CGPoint(x: m.x - 18, y: H - (m.y + 24))); c.addLine(to: CGPoint(x: m.x + 26, y: H - m.y)); c.closePath(); c.fillPath()
        }
        item(71, CGRect(x: 330, y: 170, width: 260, height: 160)) { c, r in
            fill(r, NSColor(srgbRed: 0.45, green: 0.7, blue: 0.95, alpha: 1))
            c.setFillColor(NSColor(srgbRed: 1, green: 0.75, blue: 0.1, alpha: 1).cgColor)
            c.fillEllipse(in: f(CGRect(x: r.midX - 34, y: r.midY - 34, width: 68, height: 68)))
        }
        item(85, CGRect(x: 620, y: 170, width: 300, height: 160)) { c, r in
            fill(r, .white)
            for (i, h) in [60.0, 110.0, 85.0, 135.0].enumerated() {
                c.setFillColor(NSColor(srgbRed: 0.55, green: 0.4, blue: 0.95, alpha: 1).cgColor)
                c.fill(f(CGRect(x: r.minX + 30 + CGFloat(i) * 64, y: r.maxY - 10 - CGFloat(h), width: 40, height: CGFloat(h))))
            }
        }
        item(90, CGRect(x: 950, y: 170, width: 290, height: 160)) { _, r in
            fill(r, .white); text("Total", CGPoint(x: r.minX + 20, y: r.minY + 30), color: .gray); text("$4.2M", CGPoint(x: r.minX + 20, y: r.minY + 62), size: 40, bold: true)
        }
        item(102, CGRect(x: 40, y: 370, width: 70, height: 38)) { c, r in
            fill(r, NSColor(srgbRed: 0.2, green: 0.78, blue: 0.35, alpha: 1), radius: 19)
            c.setFillColor(NSColor.white.cgColor); c.fillEllipse(in: f(CGRect(x: r.maxX - 34, y: r.minY + 4, width: 30, height: 30)))
        }
        item(110, CGRect(x: 130, y: 370, width: 70, height: 38)) { c, r in
            fill(r, NSColor(white: 0.82, alpha: 1), radius: 19)
            c.setFillColor(NSColor.white.cgColor); c.fillEllipse(in: f(CGRect(x: r.minX + 4, y: r.minY + 4, width: 30, height: 30)))
        }
        item(117, CGRect(x: 240, y: 360, width: 58, height: 58)) { c, r in
            c.setFillColor(NSColor(srgbRed: 0.95, green: 0.5, blue: 0.3, alpha: 1).cgColor); c.fillEllipse(in: f(r))
            text("AK", CGPoint(x: r.minX + 14, y: r.minY + 17), size: 18, color: .white, bold: true)
        }
        item(149, CGRect(x: 950, y: 360, width: 290, height: 160)) { c, r in
            fill(r, NSColor(white: 0.08, alpha: 1))
            c.setFillColor(NSColor(srgbRed: 0.95, green: 0.92, blue: 0.7, alpha: 1).cgColor)
            c.fillEllipse(in: f(CGRect(x: r.midX - 30, y: r.midY - 30, width: 60, height: 60)))
            c.setFillColor(NSColor(white: 0.08, alpha: 1).cgColor)
            c.fillEllipse(in: f(CGRect(x: r.midX - 14, y: r.midY - 40, width: 60, height: 60)))
        }
        item(123, CGRect(x: 40, y: 700, width: 900, height: 44)) { _, r in fill(r, .white); text("Add a comment\u{2026}", CGPoint(x: r.minX + 16, y: r.minY + 12), color: .gray) }
        item(136, CGRect(x: 1110, y: 700, width: 130, height: 44)) { _, r in fill(r, NSColor(srgbRed: 0.15, green: 0.42, blue: 0.98, alpha: 1)); text("Send", CGPoint(x: r.minX + 44, y: r.minY + 12), color: .white) }

        for it in items { it.draw(ctx, it.rect) }
        // Swoop's marks: an outline and a number tag at the top left.
        let mark = CGColor(srgbRed: 0.93, green: 0.13, blue: 0.33, alpha: 1)
        for it in items {
            ctx.setStrokeColor(mark); ctx.setLineWidth(1.5)
            ctx.stroke(f(it.rect).insetBy(dx: 0.75, dy: 0.75))
            Eyes.tag("\(it.id)", at: CGPoint(x: it.rect.minX, y: it.rect.minY), ctx: ctx, H: H, font: NSFont.boldSystemFont(ofSize: 10), fill: mark)
        }
        guard let img = ctx.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: img).representation(using: .jpeg, properties: [.compressionFactor: 0.72])
    }

    static func ask(_ model: String, _ question: String, _ jpeg: Data) async -> (answer: String, ms: Double, error: String?) {
        let t0 = Date()
        var req: URLRequest
        var body: [String: Any]
        let b64 = jpeg.base64EncodedString()
        if model.hasPrefix("groq:") || model.hasPrefix("nvidia:") {
            let nv = model.hasPrefix("nvidia:")
            guard let key = nv ? Keychain.nvidiaKey : Keychain.groqKey else { return ("", 0, nv ? "no NVIDIA key" : "no Groq key") }
            req = URLRequest(url: URL(string: (nv ? Planner.nvidiaBase : Planner.groqBase) + "/chat/completions")!)
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            body = ["model": String(model.dropFirst(nv ? 7 : 5)), "temperature": 0, "max_tokens": nv ? 200 : 30, "stream": false,
                    "messages": [["role": "system", "content": system],
                                 ["role": "user", "content": [["type": "text", "text": question],
                                                              ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + b64]]]]]]
        } else {
            req = URLRequest(url: URL(string: Planner.ollamaBase + "/api/chat")!)
            body = ["model": model, "stream": false, "keep_alive": "5m", "options": ["temperature": 0, "num_ctx": 8192],
                    "messages": [["role": "system", "content": system], ["role": "user", "content": question, "images": [b64]]]]
        }
        // NVIDIA's reasoning models: answer straight away (as Swoop's own NVIDIA turns do).
        if model.hasPrefix("nvidia:") { body["chat_template_kwargs"] = ["enable_thinking": false, "thinking": false] }
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 120
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let ms = Date().timeIntervalSince(t0) * 1000
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            if code != 200 {
                let msg = ((obj?["error"] as? [String: Any])?["message"] as? String) ?? (obj?["error"] as? String) ?? "HTTP \(code)"
                return ("", ms, String(msg.prefix(90)))
            }
            let content = ((obj?["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any])?["content"] as? String
                ?? (obj?["message"] as? [String: Any])?["content"] as? String ?? ""
            var a = content
            if let r = a.range(of: "</think>") { a = String(a[r.upperBound...]) }
            return (a.trimmingCharacters(in: .whitespacesAndNewlines), ms, nil)
        } catch {
            return ("", Date().timeIntervalSince(t0) * 1000, error.localizedDescription)
        }
    }

    static func right(_ answer: String, _ want: String) -> Bool {
        if want.hasPrefix("$") { return answer.replacingOccurrences(of: " ", with: "").lowercased().contains(want.lowercased()) }
        let nums = answer.components(separatedBy: CharacterSet.decimalDigits.inverted).filter { !$0.isEmpty }
        return nums.first == want
    }

    static func run() async {
        guard let jpeg = image() else { print("no image"); return }
        let logs = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Swoop")
        try? jpeg.write(to: logs.appendingPathComponent("vision-bench.jpg"))
        var models: [String] = []
        let args = CommandLine.arguments
        let onlyGroq = args.contains("groq"), onlyNvidia = args.contains("nvidia")
        // Every model this Groq account has, tried once with the picture: the ones that take images stay in the bench.
        var groqTried: [String] = []
        if !onlyNvidia, let key = Keychain.groqKey {
            var r = URLRequest(url: URL(string: Planner.groqBase + "/models")!)
            r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            if let (data, _) = try? await URLSession.shared.data(for: r),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let list = obj["data"] as? [[String: Any]] {
                let ids = list.compactMap { $0["id"] as? String }.filter { id in
                    let l = id.lowercased()
                    return !["whisper", "tts", "guard", "playai", "orpheus", "compound", "distil"].contains { l.contains($0) }
                }.sorted()
                for id in ids {
                    let probe = await ask("groq:" + id, questions[0].0, jpeg)
                    groqTried.append(id + (probe.error == nil ? " (takes images)" : ": " + String((probe.error ?? "").prefix(50))))
                    if probe.error == nil { models.append("groq:" + id) }
                    try? await Task.sleep(nanoseconds: 300_000_000)
                }
            }
        }
        var installed = Set<String>()
        if let (data, _) = try? await URLSession.shared.data(from: URL(string: Planner.ollamaBase + "/api/tags")!),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let ms = obj["models"] as? [[String: Any]] {
            installed = Set(ms.compactMap { $0["name"] as? String })
        }
        // NVIDIA's hosted catalogue: the models whose names say they see (vision, VL, multimodal, Llama 4, Gemma 3...).
        var nvidiaTried: [String] = []
        if !onlyGroq, let key = Keychain.nvidiaKey {
            var r = URLRequest(url: URL(string: Planner.nvidiaBase + "/models")!)
            r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            if let (data, _) = try? await URLSession.shared.data(for: r),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let list = obj["data"] as? [[String: Any]] {
                let seeing = ["vision", "-vl", "vl-", "multimodal", "llama-4", "gemma-3", "gemma3", "paligemma", "pixtral", "kosmos", "neva", "vila", "cosmos", "qwen2.5-vl", "qwen3-vl", "qwen3.5", "phi-4-multimodal", "nemotron-nano-vl", "omni"]
                let ids = list.compactMap { $0["id"] as? String }.filter { id in let l = id.lowercased(); return seeing.contains { l.contains($0) } && !l.contains("embed") && !l.contains("rerank") }.sorted()
                nvidiaTried.append("(\(list.count) models in the catalogue; image-capable by name: \(ids.count))")
                let maybe = list.compactMap { $0["id"] as? String }.filter { id in let l = id.lowercased(); return !ids.contains(id) && (l.contains("vis") || l.contains("image") || l.contains("vlm") || l.contains("llava") || l.contains("fuyu") || l.contains("deplot")) }
                if !maybe.isEmpty { nvidiaTried.append("(other names that may see: \(maybe.prefix(12).joined(separator: ", ")))") }
                for id in ids.prefix(16) {
                    var probe = await ask("nvidia:" + id, questions[0].0, jpeg)
                    if let e = probe.error, e.contains("temporarily") || e.contains("timed out") || e.contains("503") || e.contains("429") {
                        try? await Task.sleep(nanoseconds: 8_000_000_000)
                        probe = await ask("nvidia:" + id, questions[0].0, jpeg)
                    }
                    nvidiaTried.append(id + (probe.error == nil ? " (takes images)" : ": " + String((probe.error ?? "").prefix(60))))
                    if probe.error == nil { models.append("nvidia:" + id) }
                }
            }
        }
        if !onlyGroq && !onlyNvidia { for m in ["gemma4:26b", "gemma4:e4b"] where installed.contains(m) { models.append(m) } }
        var lines = ["Vision bench \u{00B7} \(Date()) \u{00B7} made-up 1280\u{00D7}800 screen, \(questions.count) questions, temperature 0", "",
                     "Groq models tried with the picture:"] + groqTried.map { "  " + $0 } + ["", "NVIDIA models tried with the picture:"] + nvidiaTried.map { "  " + $0 } + [""]
        for m in models {
            // A first call that loads the model (local) or opens the connection: timed apart.
            var warm = await ask(m, questions[0].0, jpeg)
            if let e = warm.error, e.lowercased().contains("rate limit") { try? await Task.sleep(nanoseconds: 30_000_000_000); warm = await ask(m, questions[0].0, jpeg) }
            if let e = warm.error { lines.append("\(m): unavailable (\(e))"); lines.append(""); continue }
            var good = 0
            var rateWaits = 0.0
            var times: [Double] = []
            var detail: [String] = []
            for (q, want) in questions {
                var r = await ask(m, q, jpeg)
                // Groq's free tier: wait out a rate limit (it says how long) and try once more, timing only the answer.
                for _ in 0..<3 {
                    guard let e = r.error, e.lowercased().contains("rate limit") else { break }
                    let wait = e.range(of: #"in ([0-9.]+)s"#, options: .regularExpression).flatMap { Double(e[$0].dropFirst(3).dropLast()) } ?? 20
                    rateWaits += wait
                    try? await Task.sleep(nanoseconds: UInt64((min(wait, 65) + 1) * 1_000_000_000))
                    r = await ask(m, q, jpeg)
                }
                if let e = r.error { detail.append("  ! \(q.prefix(40)) \u{2192} error: \(e)"); continue }
                let ok = right(r.answer, want)
                if ok { good += 1 }
                times.append(r.ms)
                detail.append(String(format: "  %@ %-58@ \u{2192} %@ (want %@)  %5.0f ms", ok ? "\u{2713}" : "\u{2717}", String(q.prefix(58)) as NSString,
                                     String(r.answer.prefix(24)).replacingOccurrences(of: "\n", with: " ") as NSString, want as NSString, r.ms))
                if m.hasPrefix("groq:") { try? await Task.sleep(nanoseconds: 600_000_000) }   // stay under the free per-minute limit
            }
            let sorted = times.sorted()
            let median = sorted.isEmpty ? 0 : sorted[sorted.count / 2]
            lines.append(String(format: "%@: %d/%d right, median %.0f ms, first call %.0f ms", m, good, questions.count, median, warm.ms)
                         + (rateWaits > 0 ? String(format: ", waited %.0f s for rate limits", rateWaits) : ""))
            lines += detail
            lines.append("")
        }
        let out = lines.joined(separator: "\n")
        print(out)
        try? out.write(to: logs.appendingPathComponent("vision-bench.txt"), atomically: true, encoding: .utf8)
    }
}
