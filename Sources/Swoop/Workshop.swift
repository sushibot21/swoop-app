import AppKit
import Carbon.HIToolbox
import SwoopCore

/// Today's note in Apple Notes ("Swoop notes · 30 Dec 2026"), written in the background through AppleScript so nothing
/// comes to the front while you share your screen. macOS asks once to let Swoop control Notes.
enum NotesBook {
    static var title: String {
        let f = DateFormatter()
        f.dateFormat = "d MMM yyyy"
        return "Swoop notes \u{00B7} " + f.string(from: Date())
    }

    /// Adds one timestamped line. Returns an error to show, or nil.
    static func add(_ line: String) -> String? {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        let html = "<div>" + f.string(from: Date()) + "&nbsp;&nbsp;" + escapeHTML(line) + "</div>"
        let t = escapeAS(title)
        let src = """
        tell application "Notes"
            set hits to (notes whose name is "\(t)")
            if (count of hits) is 0 then
                make new note with properties {name:"\(t)", body:"<div><h1>\(escapeAS(escapeHTML(title)))</h1></div>\(escapeAS(html))"}
            else
                set n to item 1 of hits
                set body of n to (body of n) & "\(escapeAS(html))"
            end if
        end tell
        """
        return run(src)
    }

    /// Brings today's note up in Notes.
    static func show() -> String? {
        let t = escapeAS(title)
        return run("""
        tell application "Notes"
            set hits to (notes whose name is "\(t)")
            if (count of hits) is 0 then error "no notes today" number 1
            show item 1 of hits
            activate
        end tell
        """)
    }

    /// osascript off the main thread (Notes can take a second); nil when it worked.
    private static func run(_ src: String) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", src]
        let err = Pipe()
        p.standardError = err
        p.standardOutput = Pipe()
        do { try p.run() } catch { return "Notes could not be reached" }
        p.waitUntilExit()
        guard p.terminationStatus != 0 else { return nil }
        let msg = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        if msg.contains("-1743") || msg.lowercased().contains("not authorized") {
            return "allow Swoop to control Notes (System Settings \u{203A} Privacy & Security \u{203A} Automation)"
        }
        if msg.contains("no notes today") { return "no notes yet today" }
        return "Notes said no: " + msg.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80)
    }

    static func escapeHTML(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }

    static func escapeAS(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }
}

extension Agent {
    // MARK: FigJam stickies

    /// Sticky notes on the FigJam board in front, the way a person adds them: S (FigJam's sticky tool), a click on a clear
    /// spot, the words, Esc. Several go in a grid; the next batch goes beside the last one.
    func placeStickies(_ texts: [String], _ st: RunState, at pointer: CGPoint? = nil) async throws -> String {
        // The board in front (Figma with FigJam's Sticky note tool showing), as the other FigJam tools find it.
        let wf: CGRect
        do { wf = try figjamBoard(st) } catch {
            overlay.message("Stickies go on a FigJam board", detail: "open the board, then ask again", style: .warn, hold: 3)
            throw StepError.cancelled("no FigJam board in front")
        }
        let page = AX.page(pid: st.pid).lowercased()
        // A new board (or another one) starts again from the middle.
        if stickyBoard != page { stickyBoard = page; stickySlot = 0 }
        // A FigJam sticky is 240 units square; boards open at 100% and FigJam shows no zoom number, so 100% unless it says.
        let zoom = Agent.designZoom(st.pid) ?? 1.0
        let gap = min(max(270 * zoom, 90), 330)
        let cols = 4
        let centre = CGPoint(x: wf.midX - gap * 1.5, y: wf.midY - gap * 0.5)
        if st.mode == .dry || st.mode == .guide {
            overlay.act("Would add \(texts.count) sticky note\(texts.count == 1 ? "" : "s")", at: centre, rect: nil, style: .dry, hold: 3)
            return "dry"
        }
        // FigJam's canvas takes real input only: the tool by Accessibility, then a real click, keys to the front app, and
        // the pointer put back where it was afterwards.
        let saved = CGEvent(source: nil)?.location
        defer { if let saved { CGWarpMouseCursorPosition(saved) } }
        func pickTool() -> Bool {
            guard let s = AX.snapshot(pid: st.pid, budgetMs: 300),
                  let tool = s.elements.first(where: { $0.normLabel.hasPrefix("sticky note") }), tool.id < s.refs.count else { return false }
            return AXUIElementPerformAction(s.refs[tool.id], kAXPressAction as CFString) == .success
        }
        // Out of any sticky still being written ("write hello on it" leaves it open), or the first click only closes it.
        for _ in 0..<2 { executor.postKey(CGKeyCode(kVK_Escape), flags: [], pid: nil); try? await Task.sleep(nanoseconds: 90_000_000) }
        // A look at the board for each sticky, so it never lands on anything already there (Swoop's own or the user's).
        let side = 240 * zoom
        var placed: [CGRect] = []
        var notes: [String] = []
        for t in texts {
            if st.token.cancelled { throw StepError.cancelled("stopped") }
            var p = pointer ?? .zero
            if pointer == nil {
                p = await figjamFreeSpot(st, frame: wf, side: side, avoid: placed)
                notes.append("at \(Int(p.x)),\(Int(p.y))")
            }
            placed.append(CGRect(x: p.x, y: p.y, width: side, height: side))
            // FigJam centres a new sticky on the click (unless it goes where the pointer is).
            if pointer == nil { p = CGPoint(x: p.x + side / 2, y: p.y + side / 2) }
            overlay.act("Sticky \u{201C}\(t.prefix(30))\u{201D}", at: p, rect: nil, style: .act, hold: 1.2)
            if !pickTool() { executor.postKey(CGKeyCode(kVK_ANSI_S), flags: [], pid: nil) }   // FigJam's own shortcut, S
            try? await Task.sleep(nanoseconds: 120_000_000)
            _ = executor.click(point: p, pid: st.pid, count: 1, right: false, mode: .drive)
            try? await Task.sleep(nanoseconds: 380_000_000)   // the sticky opens for typing
            // An empty one stays open, so what is said next goes on it.
            if t.isEmpty { continue }
            executor.typeKeys(t, pid: nil)
            try? await Task.sleep(nanoseconds: 150_000_000)
            executor.postKey(CGKeyCode(kVK_Escape), flags: [], pid: nil)
            try? await Task.sleep(nanoseconds: 120_000_000)
            executor.postKey(CGKeyCode(kVK_Escape), flags: [], pid: nil)
            try? await Task.sleep(nanoseconds: 80_000_000)
        }
        st.snap = nil
        return "figjam-sticky (" + notes.joined(separator: ", ") + ")"
    }

    /// The board's own colour: the commonest colour across the canvas (stickies and shapes are the exceptions).
    static func canvasColor(_ img: CGImage, frame: CGRect, within wf: CGRect) -> (Int, Int, Int) {
        let sx = CGFloat(img.width) / frame.width, sy = CGFloat(img.height) / frame.height
        guard let data = img.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return (245, 245, 245) }
        let bpr = img.bytesPerRow, bpp = max(img.bitsPerPixel / 8, 4)
        var counts: [Int: (Int, (Int, Int, Int))] = [:]
        for i in 0..<20 { for j in 0..<12 {
            let x = wf.minX + 30 + (wf.width - 60) * (CGFloat(i) + 0.5) / 20, y = wf.minY + 100 + (wf.height - 230) * (CGFloat(j) + 0.5) / 12
            let ix = min(max(Int((x - frame.minX) * sx), 0), img.width - 1), iy = min(max(Int((y - frame.minY) * sy), 0), img.height - 1)
            let o = iy * bpr + ix * bpp
            let c = (Int(bytes[o]), Int(bytes[o + 1]), Int(bytes[o + 2]))
            let key = (c.0 >> 3) << 10 | (c.1 >> 3) << 5 | (c.2 >> 3)
            counts[key] = ((counts[key]?.0 ?? 0) + 1, c)
        } }
        return counts.values.max { $0.0 < $1.0 }?.1 ?? (245, 245, 245)
    }

    /// Whether a part of a window picture is empty board: nearly all of it the colour of the board's own background
    /// (sampled away from everything, at the window's left edge), dots of the grid allowed.
    static func looksEmpty(_ img: CGImage, frame: CGRect, rect: CGRect, background: (Int, Int, Int)? = nil) -> Bool {
        let sx = CGFloat(img.width) / frame.width, sy = CGFloat(img.height) / frame.height
        guard let data = img.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return true }
        let bpr = img.bytesPerRow, bpp = max(img.bitsPerPixel / 8, 4)
        func px(_ x: CGFloat, _ y: CGFloat) -> (Int, Int, Int) {
            let ix = min(max(Int((x - frame.minX) * sx), 0), img.width - 1), iy = min(max(Int((y - frame.minY) * sy), 0), img.height - 1)
            let o = iy * bpr + ix * bpp
            return (Int(bytes[o]), Int(bytes[o + 1]), Int(bytes[o + 2]))
        }
        let bg = background ?? px(frame.minX + 40, frame.midY)
        let bgLight = (bg.0 + bg.1 + bg.2) / 3
        // What counts as something there: anything brighter than the board (a white shape), anything coloured (a sticky),
        // anything dark (text, outlines). Light neutral grey is FigJam's grid of dots: only a lot of it counts.
        var taken = 0, grey = 0
        for i in 0..<20 { for j in 0..<20 {
            let c = px(rect.minX + rect.width * (CGFloat(i) + 0.5) / 20, rect.minY + rect.height * (CGFloat(j) + 0.5) / 20)
            let light = (c.0 + c.1 + c.2) / 3
            let colourful = max(c.0, c.1, c.2) - min(c.0, c.1, c.2) > 18
            if abs(c.0 - bg.0) + abs(c.1 - bg.1) + abs(c.2 - bg.2) <= 12 { continue }
            if light > bgLight + 5 || colourful || light < 150 { taken += 1 } else { grey += 1 }
        } }
        return taken < 2 && grey < 16
    }

    // MARK: Notes

    func takeNote(_ action: String, _ text: String, _ st: RunState) async throws -> String {
        switch action {
        case "start":
            notesOn = true
            if let e = await Task.detached(operation: { NotesBook.add("\u{2014} notes started \u{2014}") }).value { throw StepError.failed(e) }
            overlay.message("Taking notes", detail: "everything you say goes into \u{201C}\(NotesBook.title)\u{201D}; say \u{201C}stop taking notes\u{201D}", style: .done, hold: 4)
        case "stop":
            notesOn = false
            overlay.message("Stopped taking notes", detail: NotesBook.title, style: .done, hold: 2.5)
        case "show":
            if let e = await Task.detached(operation: { NotesBook.show() }).value { throw StepError.failed(e) }
        default:
            if let e = await Task.detached(operation: { NotesBook.add(text) }).value { throw StepError.failed(e) }
            overlay.message("Noted", detail: "\u{201C}\(text.prefix(60))\u{201D}", style: .done, hold: 2)
        }
        return "notes"
    }

    /// While notes are on: a phrase that was not a request goes into today's note. True when it was taken.
    func noteIfTaking(_ phrase: String) -> Bool {
        guard notesOn else { return false }
        let t = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.split(separator: " ").count >= 2 else { return false }
        Task.detached { [weak self] in
            let e = NotesBook.add(t)
            await MainActor.run { self?.overlay.message(e == nil ? "Noted" : "Couldn\u{2019}t note that", detail: e ?? "\u{201C}\(t.prefix(60))\u{201D}", style: e == nil ? .info : .warn, hold: 1.5) }
        }
        return true
    }

    // MARK: Screen sharing

    static let meetingApps = ["Microsoft Teams", "zoom.us", "Webex", "Cisco Webex Meetings", "Slack"]

    /// Share in the meeting that is on: its Share button, then the whole screen or the window asked for; "stop" ends it.
    /// Anything not where it is expected throws, and the step model takes over with the app's know-how.
    func shareScreen(_ what: String, _ st: RunState) async throws -> String {
        let front = NSWorkspace.shared.frontmostApplication
        // The window to share, when it is "this window": the one in front before the meeting comes up.
        let shareApp = what == "window" ? front?.localizedName : (what == "screen" || what == "stop" ? nil : what)
        guard let meeting = NSWorkspace.shared.runningApplications.first(where: { Agent.meetingApps.contains($0.localizedName ?? "") && $0.isActive })
                ?? NSWorkspace.shared.runningApplications.first(where: { Agent.meetingApps.contains($0.localizedName ?? "") }) else {
            throw StepError.unresolved("no meeting app is open")
        }
        let pid = meeting.processIdentifier
        // The meeting's own window: the one with a Leave button.
        var meetingSnap: AXSnapshot?
        for w in Executor.windows(pid: pid) {
            if let s = AX.snapshot(pid: pid, budgetMs: 250, window: w),
               s.elements.contains(where: { $0.kind == .button && ($0.normLabel.hasPrefix("leave") || $0.normLabel.hasPrefix("hang up") || $0.normLabel == "end") }) {
                meetingSnap = s; break
            }
        }
        guard let s = meetingSnap else { throw StepError.unresolved("no meeting is on in \(meeting.localizedName ?? "the meeting app")") }
        if st.mode == .dry || st.mode == .guide { return "dry" }

        if what == "stop" {
            let stop = s.elements.first { $0.kind == .button && ($0.normLabel.hasPrefix("stop sharing") || $0.normLabel.hasPrefix("stop presenting") || $0.normLabel == "stop share") }
            if let stop {
                _ = executor.click(node: stop.id, snap: s, count: 1, right: false, mode: st.mode)
                return "meeting-stop-share"
            }
            if meeting.localizedName == "Microsoft Teams" {
                meeting.activate()
                try? await Task.sleep(nanoseconds: 200_000_000)
                _ = executor.press(["cmd", "shift", "e"], pid: pid, mode: st.mode)   // Teams: share on and off
                return "teams-shortcut"
            }
            throw StepError.unresolved("no Stop sharing button")
        }

        let shareButton = s.elements.filter { $0.kind == .button && $0.enabled }.first { e in
            let l = e.normLabel
            return l == "share" || l.hasPrefix("share content") || l.hasPrefix("share screen") || l == "share tray" || l.hasPrefix("open share")
        }
        meeting.activate()
        try? await Task.sleep(nanoseconds: 200_000_000)
        if let b = shareButton {
            overlay.act("Share", at: b.center, rect: b.frame, style: .act, hold: 1.2)
            _ = executor.click(node: b.id, snap: s, count: 1, right: false, mode: st.mode)
        } else if meeting.localizedName == "Microsoft Teams" {
            _ = executor.press(["cmd", "shift", "e"], pid: pid, mode: st.mode)
        } else {
            throw StepError.unresolved("no Share button in the meeting")
        }
        // The share tray or picker: the screen, or the window by its app's name.
        let want = shareApp.map(Norm.text)
        for _ in 0..<12 {
            try? await Task.sleep(nanoseconds: 250_000_000)
            for w in Executor.windows(pid: pid) {
                guard let p = AX.snapshot(pid: pid, budgetMs: 250, window: w) else { continue }
                let choices = p.elements.filter { [.button, .row, .link, .tab, .other].contains($0.kind) || $0.role == "AXGroup" || $0.role == "AXImage" }
                let pick: Element? = want.map { name in choices.first { !$0.normLabel.isEmpty && $0.normLabel.contains(name) } } ?? choices.first { e in
                    let l = e.normLabel
                    return l == "screen" || l.hasPrefix("screen 1") || l.hasPrefix("screen #1") || l == "desktop" || l.hasPrefix("desktop 1")
                        || l.hasPrefix("entire screen") || l.hasPrefix("your entire screen") || l.hasPrefix("share screen") || l.hasPrefix("built in")
                }
                guard let pick = pick ?? nil else { continue }
                overlay.act(pick.label, at: pick.center, rect: pick.frame, style: .act, hold: 1.2)
                _ = executor.click(node: pick.id, snap: p, count: 1, right: false, mode: st.mode)
                // Zoom and some trays confirm with a Share button after the pick.
                try? await Task.sleep(nanoseconds: 400_000_000)
                if let q = AX.snapshot(pid: pid, budgetMs: 250, window: w),
                   let go = q.elements.first(where: { $0.kind == .button && $0.enabled && ($0.normLabel == "share" || $0.normLabel == "start sharing") }) {
                    _ = executor.click(node: go.id, snap: q, count: 1, right: false, mode: st.mode)
                }
                return "meeting-share"
            }
        }
        throw StepError.unresolved("the share picker did not show \(shareApp ?? "a screen") to pick")
    }
}

extension Agent {
    /// "Make a new FigJam file": Figma's own "New FigJam file" button (Home's top right), going Home first if needed.
    func figmaNewFile(_ kind: String, _ st: RunState) async throws -> String {
        let word = ["figjam": "figjam", "slides": "slides", "design": "design"][kind] ?? kind
        // Figma in front (opened when it is not).
        if !(NSWorkspace.shared.frontmostApplication?.localizedName ?? "").lowercased().contains("figma") {
            guard let app = NSWorkspace.shared.runningApplications.first(where: { ($0.localizedName ?? "").lowercased().hasPrefix("figma") && $0.activationPolicy == .regular }) else {
                try await execute(.open("Figma"), st)
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                return try await figmaNewFile(kind, st)
            }
            app.activate()
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        guard let figma = NSWorkspace.shared.frontmostApplication else { throw StepError.unresolved("Figma is not in front") }
        st.pid = figma.processIdentifier
        func newButton() -> (AXSnapshot, Element)? {
            guard let s = AX.snapshot(pid: st.pid, budgetMs: 400) else { return nil }
            let hits = s.elements.filter { $0.kind == .button && $0.enabled && $0.normLabel.contains(word) && ($0.normLabel.hasPrefix("new ") || $0.normLabel == word) }
            return hits.sorted { $0.normLabel.hasPrefix("new ") && !$1.normLabel.hasPrefix("new ") }.first.map { (s, $0) }
        }
        var found = newButton()
        if found == nil, let s = AX.snapshot(pid: st.pid, budgetMs: 400),
           let home = s.elements.first(where: { [.button, .tab, .link].contains($0.kind) && $0.normLabel == "home" }) {
            // Not on Home: Figma's Home tab first.
            _ = executor.click(node: home.id, snap: s, count: 1, right: false, mode: st.mode)
            for _ in 0..<15 where found == nil {
                try? await Task.sleep(nanoseconds: 150_000_000)
                found = newButton()
            }
        }
        guard let (s, b) = found else { throw StepError.unresolved("no \u{201C}New \(kind == "figjam" ? "FigJam" : kind.capitalized) file\u{201D} button in Figma") }
        if st.mode == .dry || st.mode == .guide { return "dry" }
        overlay.act(b.label, at: b.center, rect: b.frame, style: .act, hold: 1.2)
        _ = executor.click(node: b.id, snap: s, count: 1, right: false, mode: st.mode)
        st.snap = nil
        st.context = AX.context(pid: st.pid)
        st.checkedAt = Timeline.now()
        return "figma-new-\(kind)"
    }
}
