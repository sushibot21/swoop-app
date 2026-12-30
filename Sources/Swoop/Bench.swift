import AppKit
import SwoopCore

/// Measures the on-Mac path: parse + ground on a large synthetic UI, and live tree reads.
enum Bench {
    static func percentile(_ xs: [Double], _ p: Double) -> Double {
        let s = xs.sorted()
        guard !s.isEmpty else { return 0 }
        return s[min(s.count - 1, Int(Double(s.count - 1) * p))]
    }

    static func syntheticElements(_ n: Int) -> [Element] {
        let words = ["account", "billing", "profile", "inbox", "archive", "drafts", "export", "import", "share", "filter",
                     "sort", "view", "edit", "copy", "download", "upload", "folder", "project", "settings", "team", "invite",
                     "report", "summary", "calendar", "today", "upcoming", "label", "priority", "status", "comment", "history"]
        let roles = ["AXButton", "AXStaticText", "AXLink", "AXTextField", "AXCheckBox", "AXRow", "AXStaticText", "AXMenuItem"]
        var rng = SystemRandomNumberGenerator()
        var els: [Element] = []
        els.reserveCapacity(n)
        for i in 0..<n {
            let a = words.randomElement(using: &rng)!, b = words.randomElement(using: &rng)!
            let role = roles[i % roles.count]
            els.append(Element(id: i, role: role, label: i % 3 == 0 ? a : "\(a) \(b)",
                               frame: CGRect(x: Double(i % 40) * 30, y: Double(i / 40) * 24, width: 80, height: 22)))
        }
        // The controls the phrases are aimed at, spread through the tree.
        let targets: [(String, String, String, String)] = [
            ("AXTextField", "AXSearchField", "", "Search people"), ("AXButton", "", "Send message", ""),
            ("AXTextField", "", "Email", ""), ("AXTextField", "", "Notes", ""), ("AXButton", "", "Add contact", ""),
            ("AXRow", "", "Theo Brandt Engineering", ""), ("AXStaticText", "", "Mira Okonjo", ""),
        ]
        for (k, t) in targets.enumerated() {
            let id = n + k
            els.insert(Element(id: id, role: t.0, subrole: t.1, label: t.2, placeholder: t.3,
                               frame: CGRect(x: 100, y: 100 + Double(k) * 30, width: 160, height: 24)), at: (k + 1) * n / (targets.count + 1))
        }
        return els
    }

    static func synthetic() -> String {
        let n = 2000
        let t0 = Timeline.now()
        let els = syntheticElements(n)
        let buildMs = Timeline.ms(t0, Timeline.now())
        var apps = AppMatcher(names: ["Safari", "Google Chrome", "Mail", "Notes", "Finder", "System Settings", "Slack", "Figma"])
        for i in 0..<150 { apps.add("Utility App \(i)") }
        let parser = InstantParser()
        parser.resolveApp = { apps.resolve($0) }
        let phrases = ["click the send button", "search for Mira", "type hello into the email field", "select Theo Brandt",
                       "go to the notes field", "click Add contact", "open safari", "press command shift t", "new tab", "scroll down"]
        var out = "On-Mac decision path, \(els.count) elements (a dense window)\n"
        out += String(format: "Normalizing the tree once (at snapshot time): %.2f ms\n\n", buildMs)
        out += "phrase                              p50 \u{00B5}s   p99 \u{00B5}s   max \u{00B5}s\n"
        var all: [Double] = []
        for phrase in phrases {
            var times: [Double] = []
            for _ in 0..<500 {
                let a = Timeline.now()
                if let cmds = parser.parse(phrase) {
                    for c in cmds {
                        switch c {
                        case .click(.label(let q, let h), _, _), .focus(.label(let q, let h)): _ = Grounder.best(q, hint: h, in: els)
                        case .type(_, .some(.label(let q, let h))): _ = Grounder.best(q, hint: h, in: els)
                        default: break
                        }
                    }
                }
                times.append(Timeline.ms(a, Timeline.now()) * 1000)
            }
            all += times
            out += String(format: "%-34@ %7.1f  %7.1f  %7.1f\n", phrase as NSString, percentile(times, 0.5), percentile(times, 0.99), times.max() ?? 0)
        }
        out += String(format: "\nAll phrases: p50 %.3f ms, p99 %.3f ms\n", percentile(all, 0.5) / 1000, percentile(all, 0.99) / 1000)
        var lineTimes: [Double] = []
        for _ in 0..<2000 {
            let a = Timeline.now()
            _ = LineParser.parse("type #12 \"Mira Okonjo\"")
            lineTimes.append(Timeline.ms(a, Timeline.now()) * 1000)
        }
        out += String(format: "Model line parse: p50 %.1f \u{00B5}s\n", percentile(lineTimes, 0.5))
        return out
    }

    static func snapshots(pid: pid_t) -> String {
        let name = NSRunningApplication(processIdentifier: pid)?.localizedName ?? "pid \(pid)"
        guard AX.trusted(prompt: false) else { return "Live tree read of \(name): skipped (Accessibility not granted)" }
        var times: [Double] = []
        var nodes = 0, els = 0
        for _ in 0..<12 {
            guard let s = AX.snapshot(pid: pid) else { return "Live tree read of \(name): no readable window" }
            times.append(s.ms); nodes = s.nodeCount; els = s.elements.count
        }
        return String(format: "Live tree read of %@ (%d nodes, %d controls)\nfirst %.1f ms, p50 %.1f ms, p95 %.1f ms\n(prefetched while you talk, so it is off the critical path)",
                      name as NSString, nodes, els, times.first ?? 0, percentile(times, 0.5), percentile(times, 0.95))
    }
}
