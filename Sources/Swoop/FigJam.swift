import AppKit
import Carbon.HIToolbox
import SwoopCore

/// FigJam by voice. The toolbar's tools are pressed through Accessibility (they are labelled: "Sticky note", "Shapes and
/// connectors", "Ellipse", "Star stamp"...); the canvas itself only takes real input, so the click, drag and keys there go
/// through the system like a person's, and the pointer is put back afterwards. Things on the board are found by their words
/// (read off the screen), and new things go in an empty spot.
extension Agent {
    /// Figma in front with a FigJam board (its Sticky note tool is there). The board's window frame.
    func figjamBoard(_ st: RunState) throws -> CGRect {
        guard let front = NSWorkspace.shared.frontmostApplication, (front.localizedName ?? "").lowercased().contains("figma") else {
            throw StepError.unresolved("FigJam isn\u{2019}t in front")
        }
        st.pid = front.processIdentifier
        guard let s = AX.snapshot(pid: st.pid, budgetMs: 300), s.elements.contains(where: { $0.normLabel.hasPrefix("sticky note") }) else {
            throw StepError.unresolved("no FigJam board in front")
        }
        guard let win = Executor.windows(pid: st.pid).first, let wf = AX.frame(win) else { throw StepError.failed("no board window") }
        return wf
    }

    /// Presses the FigJam control with this label (a tool, a shape, a stamp). True when it was there.
    @discardableResult
    func pressFigjam(_ label: String, pid: pid_t, prefix: Bool = false) -> Bool {
        guard let s = AX.snapshot(pid: pid, budgetMs: 350) else { return false }
        let want = Norm.text(label)
        guard let e = s.elements.first(where: { $0.normLabel == want }) ?? (prefix ? s.elements.first(where: { $0.normLabel.hasPrefix(want) }) : nil),
              e.id < s.refs.count else { return false }
        return AXUIElementPerformAction(s.refs[e.id], kAXPressAction as CFString) == .success
    }

    /// The empty spot nearest the middle of what is showing, big enough for `side` points (with a margin), from a look at
    /// the board. Nothing free: zoom out once and look again. `avoid` holds spots just used and not yet drawn.
    func figjamFreeSpot(_ st: RunState, frame wf: CGRect, side: CGFloat = 240, avoid: [CGRect] = []) async -> CGPoint {
        for attempt in 0..<2 {
            if let (img, frame) = await Capture.windowImage(pid: st.pid, maxEdge: 1600, near: wf) {
                let bg = Agent.canvasColor(img, frame: frame, within: wf)
                let area = CGRect(x: wf.minX + 30, y: wf.minY + 100, width: wf.width - 60, height: wf.height - 230)
                let step = max(side / 3, 40)
                let mid = CGPoint(x: area.midX, y: area.midY)
                var best: (CGPoint, CGFloat)?
                var y = area.minY
                while y + side <= area.maxY {
                    var x = area.minX
                    while x + side <= area.maxX {
                        let r = CGRect(x: x - 12, y: y - 12, width: side + 24, height: side + 24)
                        if !avoid.contains(where: { $0.intersects(r) }), Agent.looksEmpty(img, frame: frame, rect: r, background: bg) {
                            let d = hypot(x + side / 2 - mid.x, y + side / 2 - mid.y)
                            if d < (best?.1 ?? .greatestFiniteMagnitude) { best = (CGPoint(x: x, y: y), d) }
                        }
                        x += step
                    }
                    y += step
                }
                if let best { return best.0 }
            }
            // The board is full where it shows: step back and look again.
            if attempt == 0 { pressFigjam("zoom out", pid: st.pid); try? await Task.sleep(nanoseconds: 450_000_000) }
        }
        return CGPoint(x: wf.midX - side / 2, y: wf.midY - side / 2)
    }

    /// Everything written on the board, read off a picture of it at twice the size.
    func boardWords(_ st: RunState, frame wf: CGRect) async -> [Element] {
        guard let (img, frame) = await Capture.windowImage(pid: st.pid, maxEdge: 2560, near: wf) else { return [] }
        var big = img
        if img.width < 3000, let ctx = CGContext(data: nil, width: img.width * 2, height: img.height * 2, bitsPerComponent: 8, bytesPerRow: 0,
                                                 space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            ctx.interpolationQuality = .high
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width * 2, height: img.height * 2))
            if let b = ctx.makeImage() { big = b }
        }
        return Eyes.readText(big, frame: frame, words: true)
    }

    /// Where these words are on the board (read off the screen), the middle of the best match.
    func findOnBoard(_ words: String, _ st: RunState, frame wf: CGRect) async -> CGRect? {
        guard let (img, frame) = await Capture.windowImage(pid: st.pid, maxEdge: 2560, near: wf) else { lastBoardRead = "no picture"; return nil }
        // A screen without Retina doubling draws sticky text about 14 pixels tall: read it from a picture twice the size.
        var big = img
        if img.width < 3000, let ctx = CGContext(data: nil, width: img.width * 2, height: img.height * 2, bitsPerComponent: 8, bytesPerRow: 0,
                                                 space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            ctx.interpolationQuality = .high
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width * 2, height: img.height * 2))
            if let b = ctx.makeImage() { big = b }
        }
        let read = Eyes.readText(big, frame: frame, words: true)
        lastBoardRead = "\(img.width)x\(img.height), read: " + read.prefix(14).map { $0.label }.joined(separator: " / ")
        let logs = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Swoop/board-read.txt")
        try? read.map { "\($0.label)  @\(Int($0.frame.minX)),\(Int($0.frame.minY)) \(Int($0.frame.width))x\(Int($0.frame.height))" }.joined(separator: "\n").write(to: logs, atomically: true, encoding: .utf8)
        let want = Norm.text(words)
        if let exact = read.first(where: { $0.normLabel == want }) { return exact.frame }
        if let part = read.first(where: { $0.normLabel.contains(want) }) { return part.frame }
        let best = read.map { ($0, Norm.similarity($0.normLabel, want)) }.max { $0.1 < $1.1 }
        return (best?.1 ?? 0) >= 0.7 ? best?.0.frame : nil
    }

    func runFigjam(_ action: String, _ args: [String], _ st: RunState) async throws -> String {
        let wf = try figjamBoard(st)
        if st.mode == .dry || st.mode == .guide { return "dry" }
        let pid = st.pid
        // Real input on the canvas; the pointer goes back where it was.
        let saved = CGEvent(source: nil)?.location
        defer { if let saved { CGWarpMouseCursorPosition(saved) } }
        func key(_ code: Int, _ flags: CGEventFlags = []) { executor.postKey(CGKeyCode(code), flags: flags, pid: nil) }
        func pause(_ ms: UInt64) async { try? await Task.sleep(nanoseconds: ms * 1_000_000) }
        func click(_ p: CGPoint) { _ = executor.click(point: p, pid: pid, count: 1, right: false, mode: .drive) }
        // Out of any sticky or text still being written.
        key(kVK_Escape); await pause(80); key(kVK_Escape); await pause(80)
        func target(_ words: String) async throws -> CGRect {
            guard let r = await findOnBoard(words, st, frame: wf) else { throw StepError.cancelled("can\u{2019}t see \u{201C}\(words)\u{201D} on the board (\(lastBoardRead.prefix(300)))") }
            overlay.act(words, at: CGPoint(x: r.midX, y: r.midY), rect: r, style: .act, hold: 1.2)
            return r
        }

        switch action {
        case "tool":
            guard let name = args.first, pressFigjam(name, pid: pid, prefix: true) else { throw StepError.unresolved("no \u{201C}\(args.first ?? "")\u{201D} tool in FigJam") }
            return "figjam-tool"
        case "shape", "text", "section", "table":
            let tool = ["shape": "shapes and connectors", "text": "text", "section": "section", "table": "table"][action]!
            guard pressFigjam(tool, pid: pid) else { throw StepError.unresolved("no \(action) tool in FigJam") }
            await pause(250)
            if action == "shape", let shape = args.first, !pressFigjam(shape, pid: pid) {
                throw StepError.unresolved("no \u{201C}\(shape)\u{201D} shape in FigJam")
            }
            await pause(120)
            // A section starts bigger than a sticky.
            let side: CGFloat = action == "section" ? 420 : action == "table" ? 300 : 240
            let p = await figjamFreeSpot(st, frame: wf, side: side)
            overlay.act(describe(action, args), at: p, rect: nil, style: .act, hold: 1.2)
            // Shapes and sections are centred on the click; text starts at it.
            click(action == "text" ? CGPoint(x: p.x + 20, y: p.y + 40) : CGPoint(x: p.x + side / 2, y: p.y + side / 2))
            await pause(400)
            if action == "section" {
                // A section is named on its title ("Section 3"): double-click it, then the new name.
                if let name = args.first, !name.isEmpty {
                    key(kVK_Escape); await pause(200)
                    let titles = await boardWords(st, frame: wf).filter { $0.normLabel.hasPrefix("section") }
                    let near = titles.min { hypot($0.frame.midX - p.x, $0.frame.midY - p.y) < hypot($1.frame.midX - p.x, $1.frame.midY - p.y) }
                    if let t = near {
                        _ = executor.click(point: CGPoint(x: t.frame.midX, y: t.frame.midY), pid: pid, count: 2, right: false, mode: .drive)
                        await pause(250)
                        executor.postKey(CGKeyCode(kVK_ANSI_A), flags: .maskCommand, pid: nil)
                        await pause(60)
                        executor.typeKeys(name, pid: nil)
                        await pause(120)
                        key(kVK_Return)
                        await pause(120)
                    }
                }
                key(kVK_Escape)
                return "figjam-section"
            }
            let words = action == "shape" ? args.dropFirst().first : args.first
            if let words, !words.isEmpty {
                // A new shape or section takes typing straight away; text opens for typing.
                executor.typeKeys(words, pid: nil)
                await pause(150)
            }
            if action != "text" || words != nil { key(kVK_Escape); await pause(80); key(kVK_Escape) }
            return "figjam-\(action)"
        case "connect":
            guard args.count == 2 else { throw StepError.failed("connect what to what") }
            let a = try await target(args[0]), b = try await target(args[1])
            guard pressFigjam("shapes and connectors", pid: pid) else { throw StepError.unresolved("no connector tool in FigJam") }
            await pause(250)
            guard pressFigjam("connector", pid: pid) else { throw StepError.unresolved("no connector in FigJam") }
            await pause(150)
            // From the middle of one to the middle of the other: FigJam snaps the ends onto both.
            _ = executor.drag(from: CGPoint(x: a.midX, y: a.midY + 40), to: CGPoint(x: b.midX, y: b.midY + 40), pid: pid, mode: .drive)
            await pause(200)
            key(kVK_Escape)
            return "figjam-connect"
        case "stamp":
            guard let name = args.first else { throw StepError.failed("which stamp") }
            guard pressFigjam("stamp", pid: pid) else { throw StepError.unresolved("no stamp tool in FigJam") }
            await pause(300)
            guard pressFigjam(name + " stamp", pid: pid, prefix: true) || pressFigjam(name, pid: pid, prefix: true) else {
                key(kVK_Escape)
                throw StepError.unresolved("no \u{201C}\(name)\u{201D} stamp in FigJam")
            }
            await pause(150)
            let at: CGPoint
            if args.count > 1 { let r = try await target(args[1]); at = CGPoint(x: r.maxX + 30, y: r.minY) }
            else { let p = await figjamFreeSpot(st, frame: wf, side: 60); at = CGPoint(x: p.x + 30, y: p.y + 30) }
            click(at)
            await pause(200)
            key(kVK_Escape)
            return "figjam-stamp"
        case "comment":
            guard let text = args.first, !text.isEmpty else { throw StepError.failed("what to say in the comment") }
            guard pressFigjam("comment", pid: pid) else { throw StepError.unresolved("no comment tool in FigJam") }
            await pause(250)
            let at: CGPoint
            if args.count > 1 { let r = try await target(args[1]); at = CGPoint(x: r.midX, y: r.midY) }
            else { let p = await figjamFreeSpot(st, frame: wf, side: 60); at = CGPoint(x: p.x + 30, y: p.y + 30) }
            click(at)
            await pause(450)
            executor.typeKeys(text, pid: nil)
            await pause(150)
            key(kVK_Return)   // posts it
            await pause(300)
            key(kVK_Escape)
            return "figjam-comment"
        default:
            throw StepError.failed("unknown FigJam action")
        }
    }

    private func describe(_ action: String, _ args: [String]) -> String { Command.figjam(action, args).describe() }
}
