import Foundation
import CoreGraphics
import SwoopCore

/// Which model plans fastest and best, on requests the size of real ones: an invented mail window (no real
/// names or mail), three tasks, three runs each. Times the first command line and checks it is the right one.
/// Run: Swoop --model-bench   (results also in ~/Library/Logs/Swoop/model-bench.txt)
enum ModelBench {
    /// A mail app the way Swoop reads one: toolbar, folders, 60 messages, an open message from Priya.
    static func mailWindow(idBase: Int = 1) -> [Element] {
        var els: [Element] = []
        var id = idBase
        func add(_ role: String, _ label: String, _ x: Double, _ y: Double, _ w: Double = 90, _ h: Double = 24, sub: String = "", ph: String = "", value: String = "") {
            els.append(Element(id: id, role: role, subrole: sub, label: label, value: value, placeholder: ph,
                               frame: CGRect(x: x, y: y, width: w, height: h)))
            id += 1
        }
        for (i, b) in ["New mail", "Reply", "Reply all", "Forward", "Delete", "Archive", "Move", "Flag", "Mark as unread", "Categorize",
                       "Snooze", "Sweep", "Report", "Print"].enumerated() {
            add("AXButton", b, 300 + Double(i) * 70, 60)
        }
        add("AXTextField", "", 900, 20, 360, 28, sub: "AXSearchField", ph: "Search")
        for (i, f) in ["Inbox", "Drafts", "Sent Items", "Deleted Items", "Archive", "Junk Email", "Newsletters", "Projects", "Receipts",
                       "Travel", "Conversation History", "Outbox"].enumerated() {
            add("AXRow", f, 20, 110 + Double(i) * 28, 220, 26)
        }
        let first = ["Sam", "Lena", "Priya", "Marco", "Aiko", "Dev", "Nora", "Felix", "Hana", "Omar", "Ines", "Theo", "Ravi", "Zoe", "Luca"]
        let last = ["Carter", "Ortiz", "Nair", "Rossi", "Tanaka", "Patel", "Lind", "Becker", "Sato", "Haddad", "Duarte", "Brandt"]
        let subjects = ["Q3 planning notes", "Lunch on Thursday?", "Design review moved to 3pm", "Invoice 4471", "Your trip itinerary",
                        "Re: onboarding checklist", "Weekly status", "Draft deck for Monday", "Feedback on the prototype",
                        "Offsite logistics", "Contract renewal", "Quick question about the API", "Photos from the event",
                        "Re: budget approval", "Reminder: timesheets due"]
        for i in 0..<60 {
            var sender = "\(first[i % first.count]) \(last[(i * 7) % last.count])"
            var subject = subjects[(i * 5) % subjects.count]
            if i == 9 { sender = "Lena Ortiz"; subject = "Dinner plans for Friday" }
            if i == 23 { sender = "Product Weekly"; subject = "This week in product: 12 launches" }
            add("AXRow", "\(sender), \(subject), \(9 + i % 9):\(String(format: "%02d", (i * 13) % 60))", 260, 110 + Double(i) * 30, 420, 28)
        }
        add("AXStaticText", "Priya Nair", 700, 110, 300, 20)
        add("AXStaticText", "Design review moved to 3pm", 700, 136, 400, 22)
        for (i, line) in ["Hi all,", "The design review is now at 3pm in room 4.", "Please bring the latest prototype.", "Thanks, Priya"].enumerated() {
            add("AXStaticText", line, 700, 180 + Double(i) * 22, 500, 20)
        }
        return els
    }

    struct Job { let text: String; let ok: (Command, [Element]) -> Bool }

    static func label(_ t: Target, _ els: [Element]) -> String {
        if case .element(let id) = t { return Norm.text(els.first { $0.id == id }?.label ?? "") }
        if case .label(let q, _) = t { return Norm.text(q) }
        return ""
    }

    static let tasks: [Job] = [
        Job(text: "write a new email to Sam Carter saying lunch at 1 is fine") { cmd, els in
            switch cmd {
            case .press(let k): return k == ["cmd", "n"]
            case .click(let t, _, _): return label(t, els).contains("new mail")
            default: return false
            }
        },
        Job(text: "reply to Lena Ortiz's email saying thanks, see you then") { cmd, els in
            switch cmd {
            case .click(let t, _, _): return label(t, els).contains("lena ortiz")
            default: return false
            }
        },
        Job(text: "move the Product Weekly newsletter to Archive") { cmd, els in
            switch cmd {
            case .click(let t, _, _): return label(t, els).contains("product weekly")
            case .drag(let a, _): return label(a, els).contains("product weekly")
            default: return false
            }
        },
    ]

    static func run() async {
        let els = mailWindow()   // for the header; each run gets its own numbering below
        var lines: [String] = ["Swoop model benchmark \u{00B7} \(Date())",
                               "Invented mail window, \(els.count) controls, renumbered every run so nothing is cached. 3 tasks x 3 runs. Times are from sending the request.", ""]
        func emit(_ s: String) { print(s); lines.append(s) }

        var models: [(id: String, title: String)] = []
        let local = Planner.ollamaModels()
        for m in ["gemma4:e4b", "gemma4:26b"] where local.contains(m) { models.append(("ollama:" + m, m + " (on this Mac)")) }
        if Keychain.hasNvidiaKey, let k = Keychain.nvidiaKey {
            models += Planner.nvidiaModels
            // The key's shape only, never the key.
            emit("NVIDIA key: \(k.count) characters, " + (k.hasPrefix("nvapi-") ? "starts with nvapi-" : "does NOT start with nvapi- (copied the wrong thing?)"))
        } else { emit("No NVIDIA key saved: local model only.") }
        if let only = ProcessInfo.processInfo.environment["SWOOP_BENCH_ONLY"] { models = models.filter { $0.id.contains(only) } }

        emit(String(format: "%-38@ %9@ %9@ %9@ %8@  %@", "model" as NSString, "1st line" as NSString, "p90" as NSString,
                    "total" as NSString, "right" as NSString, "in tok" as NSString))
        var keyRejected = false
        for (id, title) in models {
            // NVIDIA refused the key once: it refuses it for every model, so do not keep asking.
            if keyRejected && id.hasPrefix("nvidia:") { continue }
            let cfg = Config(); cfg.model = id
            let planner = Planner(config: cfg)
            let hosted = id.hasPrefix("nvidia:")
            var firsts: [Double] = [], totals: [Double] = [], right = 0, runs = 0, inTok = 0
            var errors: [String] = []
            var sample = ""
            // One untimed request first: loads the local model or opens the connection, as Swoop's prewarm does.
            for (ti, task) in ([tasks[0]] + tasks + tasks + tasks).enumerated() {
                let warm = ti == 0
                // Fresh #ids every run, as every real read has: no model can answer from a cached copy of the prompt.
                let els = mailWindow(idBase: 1 + ti * 137)
                let prompt = Prompt.turn(task: task.text, limit: hosted ? 250 : 90, app: "Mail", mode: "Background",
                                         elements: els, done: [], screenshot: nil)
                var firstLine: Double?, firstCmd: Command?, got: [String] = []
                let t0 = Timeline.now()
                do {
                    let onLine: (String) async -> Void = { l in
                        got.append(l)
                        guard let c = LineParser.parse(l) else { return }
                        if case .say = c { return }
                        if case .done = c { return }
                        if firstCmd == nil { firstCmd = c; firstLine = Timeline.ms(t0, Timeline.now()) }
                    }
                    let r = hosted ? try await planner.nvidiaTurn(text: prompt, cancelled: { false }, onLine: onLine)
                                   : try await planner.turn(text: prompt, image: nil, cancelled: { false }, onLine: onLine)
                    if !warm {
                        runs += 1
                        totals.append(Timeline.ms(t0, Timeline.now()))
                        if let f = firstLine { firsts.append(f) }
                        if let c = firstCmd, task.ok(c, els) { right += 1 }
                        inTok = r.usage?.input ?? inTok
                        if sample.isEmpty, ti == 2 { sample = got.prefix(3).joined(separator: " | ") }
                    }
                } catch {
                    if !warm { runs += 1; errors.append(Planner.short(error)) }
                    if errors.count <= 1, hosted { emit("    first error: " + String(error.localizedDescription.prefix(240))) }
                    if hosted, let p = error as? Planner.PlannerError, case .http(let code, _) = p, code == 401 || code == 403 {
                        keyRejected = true
                        emit("    NVIDIA rejected the key: stopping the NVIDIA part of the benchmark.")
                        break
                    }
                }
                // Stay under the free tier's ~40 requests a minute.
                if hosted { try? await Task.sleep(nanoseconds: 1_700_000_000) }
            }
            func med(_ a: [Double]) -> Double { a.isEmpty ? -1 : a.sorted()[a.count / 2] }
            func p90(_ a: [Double]) -> Double { a.isEmpty ? -1 : a.sorted()[min(a.count - 1, Int(Double(a.count) * 0.9))] }
            emit(String(format: "%-38@ %7.0f ms %6.0f ms %6.0f ms %5d/%d  %d", title as NSString, med(firsts), p90(firsts), med(totals),
                        right, runs, inTok))
            if !sample.isEmpty { emit("    e.g. \u{201C}\(tasks[1].text)\u{201D} -> \(sample.prefix(140))") }
            if !errors.isEmpty { emit("    errors: " + Dictionary(grouping: errors, by: { $0 }).map { "\($0.key) x\($0.value.count)" }.joined(separator: ", ")) }
        }
        let text = lines.joined(separator: "\n")
        try? text.write(to: RunLog.file.deletingLastPathComponent().appendingPathComponent("model-bench.txt"), atomically: true, encoding: .utf8)
    }
}
