import Foundation

/// A request with several tasks in it, written down as an ordered list before anything runs, then done one task at a
/// time. A task is ticked only when the screen shows it happened (its check, or a model looking at the screen), never
/// because an action was sent. Everything found on the way (a result, a number, a name) is kept for the later tasks.
public struct Checklist {
    public enum Status: String { case todo, doing, done, failed }

    public struct Item {
        public var step: String
        public var expect: Expect
        public var status: Status = .todo
        public var evidence = ""
        public var attempts = 0
        public var checked = true        // false: done as far as anyone could tell, but nothing could confirm it
        /// Words the page must show once this task is done, beyond its address: a search's words in the results,
        /// what was searched for on the video that opened ("Dude Perfect" as its channel).
        public var shows = ""
        public init(step: String, expect: Expect) { self.step = step; self.expect = expect }
    }

    public let request: String
    public private(set) var items: [Item]
    /// What tasks found out, in order ("1234 × 5678 = 7006652"), for the tasks after them.
    public private(set) var facts: [String] = []

    public init(request: String, steps: [String]) {
        self.request = request
        items = steps.map { Item(step: $0, expect: Expect.from($0)) }
        var searched = ""
        for k in items.indices {
            switch items[k].expect {
            case .search(let q): searched = q; items[k].shows = q
            case .video: items[k].shows = searched
            default: break
            }
        }
    }

    public var count: Int { items.count }
    public var doneCount: Int { items.filter { $0.status == .done }.count }
    public var finished: Bool { !items.isEmpty && items.allSatisfy { $0.status == .done } }

    public mutating func start(_ i: Int) {
        items[i].status = .doing
        items[i].attempts += 1
    }

    public mutating func finish(_ i: Int, ok: Bool, evidence: String, checked: Bool = true) {
        items[i].status = ok ? .done : .failed
        items[i].evidence = evidence
        items[i].checked = checked
    }

    /// A conditional skill step, decided when it comes up: from now on this task is just its own step.
    public mutating func replaceStep(_ i: Int, with step: String) {
        guard items.indices.contains(i) else { return }
        items[i].step = step
        items[i].expect = Expect.from(step)
    }

    public mutating func learn(_ fact: String) {
        let f = Norm.trim(fact)
        guard !f.isEmpty, f.count <= 200, !facts.contains(f) else { return }
        facts.append(f)
        if facts.count > 12 { facts.removeFirst() }
    }

    /// What the model doing task `i` is told: the whole request, every task and where it stands, what was found so far.
    public func note(for i: Int, failed: String? = nil) -> String {
        var s = "The user asked: \u{201C}\(request)\u{201D}\nSwoop wrote it down as \(items.count) tasks, done in order:\n"
        for (k, it) in items.enumerated() {
            let mark: String
            switch it.status {
            case .done: mark = "done" + (it.evidence.isEmpty ? "" : " (\(it.evidence))")
            case .failed: mark = "not done" + (it.evidence.isEmpty ? "" : " (\(it.evidence))")
            case .doing, .todo: mark = k == i ? "NOW" : (k < i ? "done" : "later")
            }
            s += "\(k + 1). \(it.step)  [\(mark)]\n"
        }
        if !facts.isEmpty { s += "Found so far: " + facts.joined(separator: "; ") + "\n" }
        s += "Do task \(i + 1) only (\(items[i].step)). The tasks marked done are done: do not repeat them. Write done when task \(i + 1) is finished."
        if let failed { s += "\nThe last attempt at task \(i + 1) did not work: \(failed). Look at the screen as it is now and do it a different way." }
        return s
    }

    /// One line for the user: what was done, checked, and where it stopped.
    public func summary() -> String {
        if finished {
            let unchecked = items.filter { !$0.checked }.count
            if unchecked > 0 { return "Done: all \(items.count) tasks, \(unchecked) of them not checked (\(items.first { !$0.checked }!.evidence))" }
            return items.count == 1 ? "Done" : "Done: all \(items.count) tasks, each checked"
        }
        if let k = items.firstIndex(where: { $0.status == .failed }) {
            let why = items[k].evidence.isEmpty ? "" : ": " + items[k].evidence
            return "Did \(doneCount) of \(items.count). Task \(k + 1) (\(items[k].step)) didn\u{2019}t happen\(why)"
        }
        return "Did \(doneCount) of \(items.count)"
    }

    /// For the task list on screen: "1 Open Microsoft Edge ✓ · 2 Search for Dude Perfect …".
    public func line(current i: Int?) -> String {
        items.enumerated().map { k, it in
            let tick = it.status == .done ? " \u{2713}" : it.status == .failed ? " \u{2717}" : (k == i ? " \u{2026}" : "")
            return "\(k + 1) \(it.step)\(tick)"
        }.joined(separator: "  \u{00B7}  ")
    }

    /// A task that needs something an earlier task found ("type the result", "paste the number from step 2"):
    /// the model does it, with what was found, rather than the instant grammar typing those words literally.
    public static func usesEarlier(_ step: String) -> Bool {
        let w = " " + Norm.text(step) + " "
        for k in [" the result", " the answer", " the value", " the number", " the total", " what you found", " found in step",
                  " from step", " of step", " step 1", " step 2", " step 3", " step 4", " step 5", " that number", " that value"]
            where w.contains(k + " ") { return true }
        return false
    }

    /// Sending, deleting, buying, posting, and anything that makes or types something: never retried on a doubt
    /// (a second try could send twice, or draw a second rectangle). Opening, searching and clicking through are.
    public static func once(_ step: String) -> Bool {
        let w = Set(Norm.text(step).split(separator: " ").map(String.init))
        return !w.isDisjoint(with: ["send", "post", "submit", "delete", "remove", "buy", "pay", "order", "publish", "reply", "forward", "trash",
                                    "archive", "create", "draw", "add", "make", "new", "write", "type", "paste", "insert", "upload", "move",
                                    "rename", "copy", "duplicate", "message", "email", "call", "book", "schedule", "invite"])
    }
}

/// What should be true on screen once a task is done.
public enum Expect: Equatable {
    /// That app is in front.
    case app(String)
    /// A page of that site is showing (its name in the address or the tab title).
    case site(String)
    /// The words searched for show in the address, the title or a search box.
    case search(String)
    /// A video page is open (a YouTube /watch address, or the page changed to a video).
    case video
    /// Those words are in the focused field, or somewhere in the window.
    case typed(String)
    /// Something visible changed (a click that opens or selects something).
    case changed
    /// No rule fits: a model looks at the screen and says whether it happened.
    case judge
    /// Nothing to see (scroll, volume, pause, keys): sending it is all there is.
    case none

    /// Reads the planner's step forms (Plan.system).
    public static func from(_ step: String) -> Expect {
        let raw = Norm.trim(step)
        let s = Norm.text(raw)
        let words = s.split(separator: " ").map(String.init)
        guard let first = words.first else { return .none }

        if let q = quoted(raw) {
            if first == "type" || first == "message" || first == "write" { return .typed(q) }
        }
        if s.hasPrefix("search for ") || s.hasPrefix("look up ") || s.hasPrefix("find ") && s.contains(" on ") {
            var q = s.hasPrefix("search for ") ? String(s.dropFirst(11)) : s.hasPrefix("look up ") ? String(s.dropFirst(8)) : String(s.dropFirst(5))
            for tail in [" on ", " in "] {
                if let r = q.range(of: tail, options: .backwards) { q = String(q[..<r.lowerBound]) }
            }
            for lead in ["the latest ", "the newest ", "latest ", "newest ", "the "] where q.hasPrefix(lead) { q = String(q.dropFirst(lead.count)) }
            for tail in [" video", " videos"] where q.hasSuffix(tail) { q = String(q.dropLast(tail.count)) }
            if let qq = quoted(raw) { q = Norm.text(qq) }
            return q.isEmpty ? .changed : .search(q)
        }
        if (first == "click" || first == "play" || first == "open" || first == "watch") && words.contains(where: { $0 == "video" || $0 == "videos" }) {
            return words.contains("pause") ? .none : .video
        }
        if first == "play" && (s == "play it" || s == "play the video" || s.hasPrefix("play the first") || s.hasPrefix("play the latest")) { return .video }
        if first == "open" {
            let rest = words.dropFirst().joined(separator: " ")
            if rest.hasPrefix("the ") || rest.hasPrefix("a ") || rest.hasPrefix("new ") || rest.hasPrefix("it") { return .changed }
            var target = rest
            if let r = target.range(of: " in ") { target = String(target[..<r.lowerBound]) }
            if let site = siteName(target) { return .site(site) }
            return target.isEmpty ? .changed : .app(target)
        }
        if first == "go" && (s.hasPrefix("go to ") || s == "go back" || s == "go forward") {
            let target = String(s.dropFirst(6))
            if s.hasPrefix("go to "), let site = siteName(target) { return .site(site) }
            return .changed
        }
        if first == "click" || first == "select" || first == "choose" || first == "pick" || first == "send" || first == "submit" { return .changed }
        if ["scroll", "pause", "mute", "unmute", "press", "turn", "volume", "skip", "resume", "zoom"].contains(first) { return .none }
        if s.hasPrefix("put ") || s.contains(" side by side") || s.contains(" on the left") || s.contains(" on the right") { return .none }
        return .judge
    }

    /// A site's short name when the target is a site ("youtube.com", "youtube", "the English Wikipedia article").
    static func siteName(_ target: String) -> String? {
        let t = Norm.text(target)
        if t.isEmpty { return nil }
        // "youtube com", "en wikipedia org wiki dubai": the name just before the top-level domain.
        let parts = t.split(separator: " ").map(String.init)
        if let i = parts.firstIndex(where: { ["com", "org", "net", "io", "ai", "co", "app", "dev", "so", "tv", "me"].contains($0) }), i > 0,
           !["www", "https", "http"].contains(parts[i - 1]) { return parts[i - 1] }
        if Sites.known[t] != nil { return t }
        return nil
    }

    static func quoted(_ s: String) -> String? {
        for (open, close) in [("\u{201C}", "\u{201D}"), ("\"", "\""), ("\u{2018}", "\u{2019}")] {
            guard let a = s.range(of: open) else { continue }
            guard let b = s.range(of: close, range: a.upperBound..<s.endIndex) else { continue }
            let q = String(s[a.upperBound..<b.lowerBound])
            if !q.trimmingCharacters(in: .whitespaces).isEmpty { return q }
        }
        return nil
    }
}

/// Did a task happen? Asked of a fast text model when no rule settles it, with the screen as it is now.
public enum Check {
    public static let system = """
    You check whether one task on a Mac actually happened, by looking at the screen as it is now.
    You are given the whole request, the task, what the screen showed before the task, and what it shows now.

    Reply with exactly these lines:
    yes   or   no
    why: one short sentence of evidence from the screen (a title, an address, a field's text, a control)
    found: the value the task was meant to find out, if it was one (a number, a name, a result), else leave this line out

    Rules:
    - Say yes only when the screen shows the task's result. An action being sent is not evidence.
    - The task asked for a specific thing: if the screen shows a different page, chat, video or value, say no.
    - Judge only this task, not the rest of the request.
    """

    public static func turn(request: String, task: String, before: String, now: String, screen: String) -> String {
        var s = "Request: \(request)\nTask: \(task)\n"
        s += "Before the task: \(before.isEmpty ? "(not read)" : before)\n"
        s += "Now: \(now.isEmpty ? "(not read)" : now)\n"
        if !screen.isEmpty { s += "On screen now:\n" + screen + "\n" }
        return s
    }

    /// The model's verdict: true/false (nil when it gave neither), its evidence, and a found value.
    public static func parse(_ lines: [String]) -> (ok: Bool?, why: String, found: String?) {
        var ok: Bool?
        var why = "", found: String?
        for raw in lines {
            let l = Norm.trim(raw)
            let low = l.lowercased()
            if ok == nil {
                if low == "yes" || low.hasPrefix("yes ") || low.hasPrefix("yes.") || low.hasPrefix("yes,") { ok = true; continue }
                if low == "no" || low.hasPrefix("no ") || low.hasPrefix("no.") || low.hasPrefix("no,") { ok = false; continue }
            }
            if low.hasPrefix("why:") { why = Norm.trim(String(l.dropFirst(4))) }
            else if low.hasPrefix("found:") {
                let f = Norm.trim(String(l.dropFirst(6)))
                let fl = f.lowercased()
                if !f.isEmpty, fl != "none", fl != "n/a", fl != "-", !fl.hasPrefix("nothing") { found = f }
            }
        }
        return (ok, why, found)
    }
}

/// What the screen showed at one moment, cheaply read: the app in front, its window and page (title and address),
/// the focused field's text, and a stamp of the window and focus.
public struct Seen: Equatable {
    public var app: String
    public var context: String
    public var focused: String
    public var stamp: String
    public init(app: String = "", context: String = "", focused: String = "", stamp: String = "") {
        self.app = app; self.context = context; self.focused = focused; self.stamp = stamp
    }
    /// For a model, and for the log.
    public var text: String {
        var s = app.isEmpty ? context : app + (context.isEmpty ? "" : ": " + context)
        if !focused.isEmpty { s += " \u{00B7} focused field: \u{201C}\(focused.prefix(80))\u{201D}" }
        return s
    }
}

extension Expect {
    private static let filler: Set<String> = ["the", "a", "an", "of", "on", "in", "for", "to", "and", "video", "videos"]

    /// Evidence that the task happened, or nil when the screen does not show it (yet).
    public func holds(before: Seen, now: Seen) -> String? {
        let ctx = Expect.plain(now.context)
        switch self {
        case .app(let name):
            let n = Norm.text(name), a = Norm.text(now.app)
            guard !a.isEmpty, !n.isEmpty else { return nil }
            return a == n || a.contains(n) || n.hasPrefix(a) || n.contains(" " + a) ? "\(now.app) is in front" : nil
        case .site(let name):
            let n = Norm.text(name)
            return !n.isEmpty && (" " + ctx + " ").contains(" " + n) ? "showing \(Expect.short(now.context))" : nil
        case .search(let q):
            let want = Norm.text(q).split(separator: " ").map(String.init).filter { $0.count >= 2 && !Expect.filler.contains($0) }
            guard !want.isEmpty else { return nil }
            let hay = " " + ctx + " " + Norm.text(now.focused) + " "
            return want.allSatisfy({ hay.contains(" " + $0) }) ? "results for \u{201C}\(q)\u{201D} showing" : nil
        case .video:
            let raw = now.context.lowercased()
            if raw.contains("/watch") || raw.contains("youtube.com/shorts/") || raw.contains("youtu.be/") { return "a video is open: \(Expect.short(now.context))" }
            if now.context != before.context, !raw.contains("youtube"), !now.context.isEmpty { return "the page changed to \(Expect.short(now.context))" }
            return nil
        case .typed(let t):
            let want = Norm.text(t), have = Norm.text(now.focused)
            guard !want.isEmpty else { return nil }
            return have.contains(want) || (want.count > 40 && have.contains(String(want.prefix(40)))) ? "the field shows \u{201C}\(t.prefix(40))\u{201D}" : nil
        case .changed:
            if now.app != before.app { return "\(now.app) came to the front" }
            if now.context != before.context { return "now showing \(Expect.short(now.context))" }
            if now.stamp != before.stamp || now.focused != before.focused { return "the window or focus changed" }
            return nil
        case .none: return "sent"
        case .judge: return nil
        }
    }

    /// What the screen shows instead, for the log and for the next attempt.
    public func missing(now: Seen) -> String {
        switch self {
        case .app(let name): return "\(now.app.isEmpty ? "another app" : now.app) is in front, not \(name)"
        case .site(let name): return "\(name) is not showing (\(Expect.short(now.context)))"
        case .search(let q): return "no results for \u{201C}\(q)\u{201D} on screen (\(Expect.short(now.context)))"
        case .video: return "no video opened (\(Expect.short(now.context)))"
        case .typed(let t): return "the field does not show \u{201C}\(t.prefix(40))\u{201D}"
        case .changed: return "nothing changed on screen"
        case .none, .judge: return ""
        }
    }

    /// How long a person would wait for it before calling it a miss (seconds).
    public var patience: Double {
        switch self {
        case .app: return 5
        case .site, .search, .video: return 7
        case .typed: return 1.5
        case .changed: return 3
        case .none, .judge: return 0
        }
    }

    /// Title and address in plain words: "+", "%20" and "=" become spaces, so a search address reads as its words.
    static func plain(_ s: String) -> String {
        Norm.text((s.removingPercentEncoding ?? s).replacingOccurrences(of: "+", with: " "))
    }

    static func short(_ s: String) -> String {
        let t = Norm.trim(s)
        return t.isEmpty ? "nothing readable" : (t.count > 70 ? String(t.prefix(69)) + "\u{2026}" : t)
    }
}
