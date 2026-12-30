import AppKit
import Carbon.HIToolbox
import SwoopCore

final class CancelToken {
    private let lock = NSLock()
    private var flag = false
    var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return flag }
    func cancel() { lock.lock(); flag = true; lock.unlock() }
}

/// State of one request as it runs, shared by the instant path and the model path.
final class RunState {
    var pid: pid_t
    var snap: AXSnapshot?
    var pinned: AXSnapshot?          // the tree an outside agent got #ids from
    var shot: Capture.Shot?
    var normalizedPoints = false     // the model that saw the screenshot gives positions 0-1000 across and down it (Gemma)
    var settling = false
    var lastField: Element?
    var lastRead = ""                 // what the last failed lookup saw, for the log
    var ambiguous: ([Element], AXSnapshot)?   // several controls share the name: ask which
    var task = ""                     // the request, for checking what may be typed
    var undo: [() -> Void] = []       // how to take back this request's steps, newest last
    var pickedSuggestion = false      // a recipient was picked from suggestions: skip the Return
    var sent = false                  // a message went out: the request is over, never type or send it again
    var ledger = Ledger()             // steps that create, type or send, written down before they run
    var observed: Stamp?              // the window and focus when the model's element list was read
    var observedDigest = ""           // and what that list showed
    var actedSinceObserved = false
    var staleRefusals = 0             // times this request looked again because the screen had changed
    var context: String?              // what the target app was showing when this request started
    var composeContext: String?       // where the message being written was typed
    var checkedAt = Timeline.now()
    var pointed = 0
    var inkCleared = false            // old drawings were wiped when this request first acted on the screen
    var goal: String?                 // the whole request, when this run is one step of a plan
    var facts: [String] = []          // what earlier tasks of the plan found out (may be typed)
    var checking = false              // a check follows this run: the model's "done" is not announced as done
    var tokens = (input: 0, cached: 0, output: 0, requests: 0)
    var done: [String] = []
    var steps: [[String: Any]] = []
    var localMs = 0.0
    let tl: Timeline
    let token: CancelToken
    let startedAt = Timeline.now()
    let began = Date()
    let mode: Mode
    var source = "voice"

    init(pid: pid_t, tl: Timeline, token: CancelToken, mode: Mode) {
        self.pid = pid; self.tl = tl; self.token = token; self.mode = mode
    }
}

enum StepError: Error {
    case unresolved(String)
    case failed(String)
    case cancelled(String)
    case stale(String)        // the screen changed since it was read: look again rather than act
}

/// The orchestrator. Instant grammar first (no network), Accessibility grounding for targets,
/// the model only when the request needs judgment. Every step is timed.
final class Agent {
    let config: Config
    let overlay: Overlay
    let planner: Planner
    let executor = Executor()
    let parser = InstantParser()
    let confirm = ConfirmPanel()
    weak var input: InputMonitor?
    var handsFreeOn: (() -> Bool)?

    private let lock = NSLock()
    private var cached: AXSnapshot?
    private var token: CancelToken?
    private var task: Task<Void, Never>?
    private var lastExternalPID: pid_t?
    private var pending: (cmd: Command, candidates: [Element], snap: AXSnapshot, pid: pid_t, at: Date)?
    private var lastUndo: (at: Date, actions: [() -> Void], text: String)?
    private var queueGen = 0
    private var queueTail: Task<Void, Never>?
    private var runningModel = false
    private var runsInFlight = 0
    private var waiting: [(id: UUID, text: String)] = []      // hands-free requests heard, not yet started
    private var recent: [String] = []                          // the last few requests and what came of them, for follow-ups
    private(set) var lastChecklist: Checklist?                 // the last request written down as tasks, with what each found
    var stickySlot = 0                                         // where the next FigJam sticky goes on the board
    var stickyBoard = ""                                       // the board the slots belong to
    var notesOn = false                                        // "start taking notes": what is said goes into today's note
    var watchTask: Task<Void, Never>?                          // "tell me when …": one watch at a time
    var lastFinderError: String?                               // why Finder would not say which folder it shows
    var lastBoardRead = ""                                     // what the last look at a FigJam board read (for the log)
    private var lastRecap: (request: String, steps: [String])?  // for "what did you do"
    /// A request is being carried out or waits on a confirm: only then does double Esc mean "stop".
    var isBusy: Bool { lock.withLock { runsInFlight > 0 } || confirm.isAsking }
    var muteSpeech: () -> Bool = { false }
    private(set) var lastReport = "No runs yet."
    private(set) var lastLocalMs = 0.0
    private(set) var lastOutcome = ""

    init(config: Config, overlay: Overlay) {
        self.config = config
        self.overlay = overlay
        self.planner = Planner(config: config)
        parser.resolveApp = { AppIndex.shared.resolve($0) }
        parser.frontApp = { NSWorkspace.shared.frontmostApplication?.localizedName ?? "" }
        if let a = NSWorkspace.shared.frontmostApplication, a.processIdentifier != getpid() { lastExternalPID = a.processIdentifier }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, app.processIdentifier != getpid() else { return }
            self?.lastExternalPID = app.processIdentifier
        }
    }

    // MARK: Targets and prefetch

    var overridePID: pid_t?   // diagnostics: aim at the test app

    func targetPID() -> pid_t? {
        if let p = overridePID { return p }
        if let a = NSWorkspace.shared.frontmostApplication, a.processIdentifier != getpid() { return a.processIdentifier }
        return lastExternalPID
    }

    /// Read the front window while the user is still talking or typing, so grounding is instant on release.
    func prefetch(pid forced: pid_t? = nil) {
        guard let pid = forced ?? targetPID() else { return }
        lock.withLock { cached = nil }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let s = AX.snapshot(pid: pid) else { return }
            self?.lock.lock(); self?.cached = s; self?.lock.unlock()
        }
        planner.prewarm()
    }

    private func takeCached(_ pid: pid_t) -> AXSnapshot? {
        lock.lock(); defer { lock.unlock() }
        guard let s = cached, s.pid == pid, s.ageSeconds < 4 else { return nil }
        return s
    }

    /// Use a tree someone else just read (an agent's observe) as the read-ahead.
    func seed(_ s: AXSnapshot) { lock.withLock { cached = s } }

    func cachedSnapshotMs(_ pid: pid_t) -> Double? {
        lock.lock(); defer { lock.unlock() }
        guard let s = cached, s.pid == pid, s.ageSeconds < 4 else { return nil }
        return s.ms
    }

    /// Words the speech recognizer should expect: Swoop's own phrases, apps, sites, then what is on screen.
    static let commandPhrases = ["side by side", "two windows", "snap left", "snap right", "left half", "right half", "maximize",
                                 "on the left", "on the right", "send it", "new tab", "scroll down", "scroll up", "draw a rectangle",
                                 "where is", "search for", "type", "stop listening", "number two", "the second one", "YouTube", "Spotify",
                                 "Gmail", "Figma", "Microsoft Edge", "Outlook", "Teams", "Groq", "Swoop", "Finder", "Downloads",
                                 "PewDiePie", "MrBeast", "David Dobrik", "Markiplier", "Marques Brownlee"]

    var vocabulary: [String] {
        lock.lock(); let v = cached?.vocabulary ?? []; lock.unlock()
        // What is on screen first ("TruePX", a chat's name): the recognizer only takes 100 hints.
        return v + AppIndex.shared.runningNames + Agent.commandPhrases
    }

    /// Re-read the front window for the recognizer's hints, keeping the old read until the new one is in.
    func refreshVocabulary() {
        guard let pid = targetPID() else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let s = AX.snapshot(pid: pid, budgetMs: 120) else { return }
            self?.lock.lock(); self?.cached = s; self?.lock.unlock()
        }
    }

    // MARK: Requests

    func handle(_ raw: String, heardAt: UInt64 = Timeline.now(), source: String, speechMs: Double? = nil, pid forced: pid_t? = nil) {
        DebugLog.note("request", "\(source): \(raw)")
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { overlay.message("Didn\u{2019}t catch that", style: .info, hold: 1.2); return }
        if runAlongside(text, source: source) { return }
        stop(silent: true)
        let tok = CancelToken()
        lock.withLock { token = tok }
        let tl = Timeline(start: heardAt)
        task = Task.detached(priority: .userInitiated) { [weak self] in
            await self?.run(text, tl: tl, token: tok, source: source, speechMs: speechMs, forced: forced)
        }
    }

    /// Hands-free: requests from one breath run in order. A new request replaces a model task in progress.
    /// Hands-free: every request heard goes on a list and runs in the order it was said, one at a time, so
    /// "open Teams, select Akanksha and type hello" does all three. A later request never drops an earlier one;
    /// only a correction ("no, …", "actually …", "I meant …") or "stop" clears what is waiting.
    func enqueue(_ text: String, source: String, note: String? = nil, expectedContext: String? = nil) {
        if runAlongside(text, source: source) { return }
        var text = text
        if let fixed = Agent.correction(text) {
            stop(silent: true)
            text = fixed
            guard !text.isEmpty else { overlay.message("Okay, dropped that", style: .stopped, hold: 1.5); return }
        }
        let id = UUID()
        lock.lock()
        let gen = queueGen
        let prev = queueTail
        waiting.append((id, text))
        lock.unlock()
        showQueue()
        let tok = CancelToken()
        let t = Task.detached(priority: .userInitiated) { [weak self] in
            await prev?.value
            guard let self else { return }
            let go = self.lock.withLock { () -> Bool in
                self.waiting.removeAll { $0.id == id }
                guard self.queueGen == gen else { return false }
                self.token = tok
                return true
            }
            self.showQueue()
            guard go else { return }
            await self.run(text, tl: Timeline(), token: tok, source: source, speechMs: nil, forced: nil, mode: nil, note: note, expected: expectedContext)
        }
        lock.withLock { queueTail = t }
    }

    var waitingCount: Int { lock.withLock { waiting.count } }

    private func showQueue() {
        let list = lock.withLock { waiting.map(\.text) }
        overlay.island?.setQueue(list)
    }

    /// "no, open Slack" -> "open Slack"; "scratch that" -> "". nil when it is not a correction.
    static func correction(_ text: String) -> String? {
        let t = Norm.trim(text)
        let key = Norm.text(t)
        if ["no", "nope", "scratch that", "cancel that", "not that", "forget that", "forget it", "never mind that", "undo that request"].contains(key) { return "" }
        for p in ["no no ", "no wait ", "wait no ", "no, ", "no ", "nope ", "actually ", "instead ", "i meant ", "i mean ", "not that ",
                  "scratch that ", "sorry i meant ", "sorry "] {
            if let r = Norm.drop(prefix: p, from: t) {
                var rest = Norm.trim(r)
                while let f = rest.first, ",.".contains(f) { rest.removeFirst(); rest = Norm.trim(rest) }
                return rest
            }
        }
        return nil
    }

    /// Take back the last request's steps (hands-free: the sentence went on to mean something else).
    @discardableResult
    func undoLast(ifNewerThan seconds: Double, text: String? = nil) -> Bool {
        guard let u = lock.withLock({ lastUndo }), Date().timeIntervalSince(u.at) < seconds, text == nil || u.text == text else { return false }
        lock.withLock { lastUndo = nil }
        for a in u.actions.reversed() { a() }
        RunLog.write(["text": u.text, "source": "undo", "outcome": "undone"])
        return true
    }

    /// Hands-free changed its mind: after the early request has finished, take it back and run the full one.
    /// Queued like everything else, so it never races the early action.
    func enqueueRevision(undo earlyText: String, then text: String, note: String?) {
        lock.lock()
        let prev = queueTail
        let gen = queueGen
        lock.unlock()
        let tok = CancelToken()
        let t = Task.detached(priority: .userInitiated) { [weak self] in
            await prev?.value
            guard let self, self.lock.withLock({ self.queueGen == gen }) else { return }
            if self.undoLast(ifNewerThan: 30, text: earlyText) {
                self.overlay.message("Changed my mind", detail: "\u{201C}\(text.prefix(48))\u{201D}", style: .info, hold: 1.2)
            }
            self.lock.withLock { self.token = tok }
            await self.run(text, tl: Timeline(), token: tok, source: "handsfree", speechMs: nil, forced: nil, mode: nil, note: note, expected: nil)
        }
        lock.withLock { queueTail = t }
    }

    /// One actionable control with exactly this name in the read-ahead tree.
    func exactlyOneControl(named q: String) -> Bool {
        let n = Norm.text(q)
        lock.lock(); let els = cached?.elements ?? []; lock.unlock()
        return els.filter { $0.kind.actionable && $0.normLabel == n }.count == 1
    }

    func stop(silent: Bool = false) {
        lock.lock(); let t = token; token = nil; queueGen += 1; waiting.removeAll(); lock.unlock()
        showQueue()
        t?.cancel()
        task?.cancel()
        confirm.cancel()
        if !silent { overlay.message("Stopped", style: .stopped, hold: 1.4) }
    }

    /// For the self-test and the command line: run one request to completion against a given app.
    func perform(_ text: String, pid: pid_t, source: String = "test", mode: Mode? = nil) async -> String {
        let tok = CancelToken()
        lock.withLock { token = tok }
        await run(text, tl: Timeline(), token: tok, source: source, speechMs: nil, forced: pid, mode: mode)
        return lastReport
    }

    private func run(_ text: String, tl: Timeline, token: CancelToken, source: String, speechMs: Double?, forced: pid_t?, mode: Mode? = nil, note: String? = nil, expected: String? = nil) async {
        lock.withLock { runsInFlight += 1 }
        overlay.island?.setBusy(true)
        DispatchQueue.main.async { [weak self] in self?.input?.stopShortcutActive = true }
        defer {
            let left = lock.withLock { runsInFlight -= 1; return runsInFlight }
            if left == 0 {
                overlay.island?.setBusy(false)
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.input?.stopShortcutActive = self.lock.withLock { self.runsInFlight > 0 }
                }
            }
        }
        guard let pid = forced ?? targetPID() else { overlay.message("No app in front", style: .warn); return }
        Speaker.shared.stop()
        let st = RunState(pid: pid, tl: tl, token: token, mode: mode ?? config.mode)
        st.source = source
        st.task = text
        st.context = AX.context(pid: pid)
        if let expected, !expected.isEmpty, st.context != expected {
            // Said while another tab or chat was showing: do not carry it over to this one.
            overlay.message("You switched away, so I didn\u{2019}t do \u{201C}\(text.prefix(40))\u{201D}", style: .warn, hold: 3)
            RunLog.write(["text": text, "source": source, "outcome": "skipped: context changed since it was said"])
            return
        }
        st.snap = takeCached(pid)
        var entry: [String: Any] = ["text": text, "source": source, "mode": st.mode.rawValue]
        if let speechMs { entry["speech_ms"] = speechMs }
        let steps = siteAware(parser.parse(text), text, pid)
        tl.mark("parse")
        var path = "instant"
        var outcome = "done"

        let blockedFront = isBlocked(pid) && !(steps?.first.map { if case .open = $0 { return true } else { return false } } ?? false)
        if blockedFront {
            path = "none"
            outcome = "blocked app"
            overlay.message("Swoop stays out of \(appName(pid))", detail: "Unblock it from the Swoop menu", style: .warn, hold: 3)
        } else if let skill = SkillLibrary.shared.match(text, front: appName(pid)) {
            // A skill the user wrote for this: its steps, their way.
            path = "skill"
            outcome = await runSkill(skill, text, st)
        } else if steps == nil, let thing = Answer.whereTarget(text), config.screenshots != "never" || planner.available || Keychain.hasGroqKey {
            // "Where is the dark screen with the filters panel": find and mark it, never click.
            path = "answer"
            lock.withLock { runningModel = true }
            outcome = await runAnswer(text, st, seek: thing)
            lock.withLock { runningModel = false }
        } else if steps == nil, Answer.isQuestion(text), planner.available || Keychain.hasGroqKey {
            // A question about the screen: box where the answer is and put the answer under it. Nothing is clicked.
            path = "answer"
            lock.withLock { runningModel = true }
            outcome = await runAnswer(text, st)
            lock.withLock { runningModel = false }
        } else if Plan.isCompound(text, parser: parser) && (planner.available || Keychain.hasGroqKey) {
            // Several things in one sentence: plan the steps once, then do them in order.
            path = "plan"
            lock.withLock { runningModel = true }
            outcome = await runPlanned(text, st)
            lock.withLock { runningModel = false }
        } else if let steps {
            do {
                try await runInstant(steps, st)
            } catch StepError.cancelled(let why) {
                outcome = "cancelled: \(why)"
            } catch {
                let why = Agent.reason(error)
                // "The first video" that is not there: a model cannot find it either.
                let nthVideo = steps.contains { if case .click(.nth(let tag, _, _), _, _) = $0 { return tag.hasPrefix("\u{1}") }; return false }
                let song = steps.contains { if case .playSong = $0 { return true }; return false }
                if song {
                    // A song Swoop could not find or start: say so; a model clicking around Spotify only made it worse.
                    outcome = "unresolved: \(why)"
                    overlay.message("Couldn\u{2019}t play that on Spotify", detail: String(why.prefix(80)), style: .warn, hold: 4)
                } else if nthVideo {
                    outcome = "unresolved: \(why)"
                    overlay.message("No video on screen to play", detail: "open YouTube results first", style: .warn, hold: 3)
                } else if steps.count == 1, Agent.marksSomething(steps[0]), config.screenshots != "never", Capture.allowed {
                    // "Where is the logo", "circle the laughing emoji", and no control has that name (an emoji, a shape on
                    // a canvas, part of a picture): look, then draw what was asked for there.
                    path = "look"
                    lock.withLock { runningModel = true }
                    var seek: String?, shape: InkShape?
                    switch steps[0] {
                    case .point(.label(let q, _), _), .point(.nth(let q, _, _), _): seek = q
                    case .ink(let sh, .label(let q, _), _, _), .ink(let sh, .nth(let q, _, _), _, _): seek = q; shape = sh
                    default: break
                    }
                    outcome = await runAnswer(text, st, look: true, seek: seek, shape: shape)
                    lock.withLock { runningModel = false }
                } else if planner.available {
                    path = "instant+model"
                    st.steps.append(["cmd": "Quick path stopped", "ms": 0, "via": String(why.prefix(200))])
                    outcome = await checkedModel(text, st, note: "A quick attempt stopped here: \(why).")
                } else {
                    outcome = "unresolved: \(why)"
                    overlay.message("Couldn\u{2019}t do that here", detail: why + ". Add an API key for harder requests.", style: .error, hold: 3.5)
                }
            }
        } else if planner.available {
            path = "model"
            lock.withLock { runningModel = true }
            outcome = await checkedModel(text, st, note: note)
            lock.withLock { runningModel = false }
        } else {
            path = "none"
            outcome = "needs model"
            overlay.message("That one needs a model", detail: "Swoop menu \u{203A} Model: pick an Ollama model or set an API key", style: .warn, hold: 3)
        }

        if path == "instant" && outcome == "done" && st.done.count > 1 {
            overlay.message("Done", detail: String(format: "%d steps \u{00B7} %.1f ms on this Mac", st.done.count, st.localMs), style: .done, hold: 2)
        }
        tl.mark("end")
        if !st.undo.isEmpty { lock.withLock { lastUndo = (Date(), st.undo, text) } }
        if path != "none" || outcome != "blocked app" {
            let did = st.done.filter { !$0.hasPrefix("NOT DONE") }.prefix(4).joined(separator: ", ")
            var line = "\u{201C}\(text.prefix(120))\u{201D} in \(appName(st.pid)): \(did.isEmpty ? "nothing done" : did) (\(outcome.prefix(80)))"
            if path == "plan", let list = lock.withLock({ lastChecklist }), list.request == text {
                line += " Tasks: " + list.line(current: nil)
                if !list.facts.isEmpty { line += ". Found: " + list.facts.joined(separator: "; ") }
            }
            lock.withLock { recent.append(line); if recent.count > 8 { recent.removeFirst(recent.count - 8) } }
            let isRecap = steps?.contains { if case .recap = $0 { return true }; if case .memory = $0 { return true }; return false } ?? false
            if !isRecap, !st.done.isEmpty { lock.withLock { lastRecap = (text, st.done) } }
        }
        entry["path"] = path
        entry["outcome"] = outcome
        entry["local_ms"] = (st.localMs * 1000).rounded() / 1000
        entry["marks"] = tl.dictionary
        entry["steps"] = st.steps
        if path != "instant" {
            entry["model"] = config.model
            entry["tokens"] = ["input": st.tokens.input, "cached": st.tokens.cached, "output": st.tokens.output, "requests": st.tokens.requests]
        }
        RunLog.write(entry)
        var report = "\u{201C}\(text)\u{201D}\npath: \(path)   outcome: \(outcome)   mode: \(st.mode.title)\n"
        if let speechMs { report += String(format: "speech final: %.0f ms after release\n", speechMs) }
        report += String(format: "on-Mac work: %.2f ms across %d steps\n", st.localMs, st.steps.count)
        if st.tokens.requests > 0 {
            report += "model: \(st.tokens.requests) requests, \(st.tokens.input) in + \(st.tokens.cached) cached, \(st.tokens.output) out tokens\n"
        }
        report += "\n"
        for s in st.steps {
            report += String(format: "%7.2f ms  %@  (%@)\n", s["ms"] as? Double ?? 0, (s["cmd"] as? String ?? "") as NSString, (s["via"] as? String ?? "") as NSString)
        }
        report += "\nTimeline (from release):\n" + tl.table
        lastReport = report
        lastLocalMs = st.localMs
        lastOutcome = outcome
    }

    func isBlocked(_ pid: pid_t) -> Bool {
        guard let bid = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier else { return false }
        return config.blockedApps.contains(bid)
    }

    func appName(_ pid: pid_t) -> String { NSRunningApplication(processIdentifier: pid)?.localizedName ?? "this app" }

    static func reason(_ e: Error) -> String {
        switch e {
        case StepError.unresolved(let w), StepError.failed(let w), StepError.cancelled(let w), StepError.stale(let w): return w
        default: return e.localizedDescription
        }
    }

    // MARK: Instant path

    private func runInstant(_ steps: [Command], _ st: RunState) async throws {
        for (i, cmd) in steps.enumerated() {
            if st.token.cancelled { throw StepError.cancelled("stopped") }
            if st.mode == .dry, case .open(let name) = cmd, i < steps.count - 1 {
                // The app is not open in a dry run, so later steps cannot be located. Show the plan.
                let rest = steps[(i + 1)...].map { $0.describe() }.joined(separator: ", then ")
                overlay.message("Would open \(name), then \(rest.prefix(1).lowercased() + rest.dropFirst())", detail: "dry run", style: .dry, hold: 4)
                st.done.append("Open \(name)")
                return
            }
            do {
                try await execute(cmd, st)
                if i < steps.count - 1 { await pause(after: cmd) }
            } catch StepError.unresolved where cmd == .click(.label("send", .button), count: 1, right: false) {
                // No Send button on screen: Return sends in a message box.
                try await execute(.press(["return"]), st)
            }
        }
    }

    // MARK: Model path

    private func runModel(_ task: String, _ st: RunState, note: String?) async -> String {
        let modelName = (Config.models + Planner.nvidiaModels + Planner.groqModels).first { $0.id == config.model }?.title ?? config.model
        if !planner.isLocal, config.dailyTokenLimit > 0, Usage.today().tokens >= config.dailyTokenLimit {
            overlay.message("Today\u{2019}s model limit is used up", detail: "\(Usage.short(config.dailyTokenLimit)) tokens; change it in config.json", style: .warn, hold: 4)
            return "daily limit"
        }
        if isBlocked(st.pid) {
            overlay.message("Swoop stays out of \(appName(st.pid))", style: .warn, hold: 3)
            return "blocked app"
        }
        overlay.message("Thinking\u{2026}", detail: modelName, style: .think, hold: 30)
        var previousActed = 0
        var seenTurns = Set<String>()
        let maxTurns = planner.isLocal ? 5 : 8
        let began = Date()
        for turn in 0..<maxTurns {
            // A request that has not got there in 20 s is not going to: stop rather than keep the user waiting.
            if Date().timeIntervalSince(began) > 20 {
                overlay.message("That\u{2019}s taking too long, so I stopped", style: .warn, hold: 3)
                return "stopped: over 20 s"
            }
            if st.token.cancelled { return "cancelled" }
            if turn > 0 && previousActed > 0 {
                // A click may be opening a window or a page: give it a moment before reading again.
                try? await Task.sleep(nanoseconds: 300_000_000)
                st.snap = nil
            }
            var seenBefore: Stamp?
            if st.snap == nil || st.snap!.pid != st.pid || st.snap!.ageSeconds > 2 {
                if st.settling { await waitSettled(st) }
                seenBefore = AX.stamp(pid: st.pid)   // before the read: a change during it also counts
                // The whole screen, front window first: the thing asked about may be in the window beside it.
                st.snap = AX.snapshot(pid: st.pid).map { AX.screenSnapshot(front: $0, budgetMs: 250) }
                st.tl.mark("t\(turn).snapshot")
            }
            // What the model is about to be shown. Every step it writes is checked against this first.
            st.observed = seenBefore ?? AX.stamp(pid: st.pid)
            st.observedDigest = Ledger.digest(st.snap?.elements ?? [])
            st.actedSinceObserved = false
            let els = st.snap?.elements ?? []
            st.shot = nil
            let labeled = els.filter { $0.kind.actionable && !($0.label.isEmpty && $0.placeholder.isEmpty) }.count
            let appTitle = st.snap?.appName ?? appName(st.pid), winTitle = AX.context(pid: st.pid)
            if !isBlocked(st.pid), config.screenshots == "always"
                || (config.screenshots == "auto" && VisionPolicy.wanted(request: task, app: appTitle, title: winTitle, labeled: labeled)) {
                let grid = VisionPolicy.isCanvas(app: appTitle, title: winTitle) || labeled < 6
                st.shot = await Eyes.look(pid: st.pid, elements: els, request: task, grid: grid, window: st.snap?.windowFrame)?.shot
                st.tl.mark("t\(turn).screenshot")
            }
            // A turn with a picture runs on local Gemma (Planner.turn), which gives positions on a 0-1000 scale.
            let seesLocally = await Planner.visionModel() != nil
            st.normalizedPoints = st.shot != nil && (planner.isLocal || planner.isNvidia || planner.isGroq) && seesLocally
            let prompt = Prompt.turn(task: task, limit: planner.isLocal ? 90 : 250, app: st.snap?.appName ?? NSRunningApplication(processIdentifier: st.pid)?.localizedName ?? "App",
                                     mode: st.mode.title, elements: els, done: st.done, screenshot: st.shot?.pixelSize,
                                     note: turn == 0 ? contextNote(note, st) : nil, window: st.snap?.windowFrame)
            var finished = false
            var acted = 0
            var lines = 0
            var actionLines: [String] = []
            var failure: String?
            var held: String?          // the screen changed under the plan: the rest of this turn is dropped
            var skipped = 0
            do {
                let result = try await planner.turn(text: prompt, image: st.shot?.jpeg, cancelled: { st.token.cancelled }) { line in
                    lines += 1
                    if lines == 1 { st.tl.mark("t\(turn).first_line") }
                    actionLines.append(line.trimmingCharacters(in: .whitespaces))
                    guard !finished, failure == nil, held == nil, !st.token.cancelled, let cmd = LineParser.parse(line) else { return }
                    switch cmd {
                    case .done(let s):
                        finished = true
                        // In a checked run the model's word is not enough: say so only once the screen shows it.
                        if st.checking { self.overlay.message("Checking\u{2026}", detail: st.task, style: .think, hold: 4) }
                        else { self.overlay.message((s?.isEmpty ?? true) ? "Done" : s!, style: .done, hold: 3) }
                        if let s, !s.isEmpty, s.count <= 140, self.shouldTalk(st) { Speaker.shared.say(s) }
                    case .say(let s):
                        self.speak(s, st)
                        st.done.append("Said: \(s.prefix(80))")
                    default:
                        // Lines after a send (the model typing the message again) are dropped.
                        if st.sent { return }
                        // Never type words the user did not say (a misheard request once became "Hello World").
                        if case .type(let typed, _) = cmd, !Agent.textFromRequest(typed, request: (st.goal ?? st.task) + " " + st.facts.joined(separator: " ")) {
                            st.done.append("NOT DONE type \u{201C}\(typed.prefix(40))\u{201D}: the user did not say these words. Type only what they asked for, or write done")
                            st.steps.append(["cmd": "Hold: type \u{201C}\(typed.prefix(40))\u{201D}", "ms": 0, "via": "not in the request"])
                            return
                        }
                        let label = self.label(of: cmd, st)
                        let shown = cmd.describe(label: label)
                        // NOCA, observation-bound actions: act only on the screen the plan was made from.
                        if let why = self.preflight(cmd, st) {
                            held = why
                            st.staleRefusals += 1
                            st.done.append("NOT DONE \(shown): \(why) before I could do it")
                            st.steps.append(["cmd": "Hold: \(shown)", "ms": 0, "via": "screen changed: \(why)"])
                            return
                        }
                        // NOCA, reconcile instead of replay: a step from an earlier turn runs again only on evidence.
                        var entry: Int?
                        if let key = Ledger.key(cmd, label: label) {
                            // Window, focus and what this turn's fresh read showed: a step that took effect changes one.
                            let now = AX.stamp(pid: st.pid).description + " #" + st.observedDigest
                            if case .skip(let why) = st.ledger.check(key, turn: turn, now: now, shown: self.fieldShows(cmd, st)) {
                                skipped += 1
                                st.done.append("\(shown): \(why), not repeated")
                                st.steps.append(["cmd": "Skip repeat: \(shown)", "ms": 0, "via": why])
                                return
                            }
                            entry = st.ledger.begin(key, turn: turn, before: now)
                        }
                        do {
                            try await self.execute(cmd, st)
                            await self.pause(after: cmd)
                            acted += 1
                            st.actedSinceObserved = true
                            if let entry {
                                let via = st.steps.last?["via"] as? String ?? ""
                                st.ledger.finish(entry, via.contains("unconfirmed") || via.contains("still busy") ? .uncertain : .ok)
                            }
                        } catch StepError.cancelled(let why) {
                            failure = "cancelled: \(why)"; st.token.cancel()   // its entry stays in flight: uncertain
                        } catch StepError.stale(let why) {
                            held = why
                            st.staleRefusals += 1
                            if let entry { st.ledger.finish(entry, .failed) }
                            st.done.append("NOT DONE \(shown): \(why)")
                        } catch {
                            failure = Agent.reason(error)
                            if let entry { st.ledger.finish(entry, .failed) }
                            st.done.append("FAILED \(cmd.describe()): \(failure!)")
                            st.snap = nil   // the next turn reads the window again
                        }
                    }
                }
                st.tl.mark("t\(turn).stream_end")
                if let u = result.usage {
                    st.tokens.input += u.input; st.tokens.cached += u.cacheRead
                    st.tokens.output += result.outputTokens; st.tokens.requests += 1
                    if !planner.isLocal { Usage.add(input: u.input, cached: u.cacheRead, output: result.outputTokens) }
                }
                if let ft = result.firstTokenMs { st.steps.append(["cmd": "model first token", "ms": (ft * 10).rounded() / 10, "via": result.via ?? config.model]) }
                if result.stopReason == "refusal" {
                    overlay.message("The model declined this one", style: .error)
                    return "refused"
                }
            } catch {
                overlay.message("Model error", detail: error.localizedDescription, style: .error, hold: 4)
                return "error: \(error.localizedDescription)"
            }
            if let failure, failure.hasPrefix("cancelled") { return failure }
            // Once something is sent the request is over: another turn could only type or send it again.
            if st.sent { finished = true }
            if finished {
                let t = st.tokens
                overlay.detail("\(t.requests) model call\(t.requests == 1 ? "" : "s") \u{00B7} \(Usage.short(t.input + t.cached)) in \u{00B7} \(t.output) out tokens")
                return "done"
            }
            if st.mode == .guide && st.pointed > 0 { return "guided" }
            if st.mode == .dry {
                overlay.message("Dry run: that is what I would do", style: .dry, hold: 3)
                return "dry"
            }
            if let held {
                // The app moved on by itself (a draft opened, a dialog appeared): look again and re-plan.
                overlay.message("The screen changed, looking again", detail: held, style: .info, hold: 1.5)
                st.snap = nil
                previousActed = acted
                continue
            }
            if acted == 0 && failure == nil {
                if skipped > 0 {
                    overlay.message("Already done", style: .done, hold: 2)
                    return "done (nothing left to repeat)"
                }
                return "no actions"
            }
            // Same steps as an earlier turn (by what was done, not by #ids, which change every read): going round in circles.
            let signature = st.steps.suffix(acted).compactMap { $0["cmd"] as? String }.joined(separator: "\n")
            if !signature.isEmpty && seenTurns.contains(signature) {
                // Say plainly that it is not done, and where it got stuck, rather than leave it half-way without a word.
                let last = st.done.last(where: { !$0.hasPrefix("Said:") }) ?? "the first step"
                overlay.message("I couldn\u{2019}t finish that", detail: "stuck at: \(last.prefix(60)) \u{00B7} it\u{2019}s not done", style: .warn, hold: 5)
                return "stopped: repeating the same steps"
            }
            seenTurns.insert(signature)
            previousActed = acted
        }
        overlay.message("Stopped after \(maxTurns) tries", style: .warn)
        return "turn limit"
    }

    /// NOCA's observation-bound actions, at Swoop's cost (about a millisecond): the model planned from one view of
    /// the window. If the app has since moved on by itself (a draft opened, a dialog appeared, focus jumped), the
    /// step is held and the window read again. After two such holds in one request Swoop stops being picky.
    private func preflight(_ cmd: Command, _ st: RunState) -> String? {
        guard st.mode != .dry, st.mode != .guide, st.staleRefusals < 2, let seen = st.observed else { return nil }
        switch cmd {
        case .click, .focus, .type, .press, .setValue, .drag, .scroll, .choose: break
        default: return nil
        }
        let now = AX.stamp(pid: st.pid)
        if now.window != seen.window { return "a different window or dialog came up" }
        // Before Swoop's first step, focus moving means the app changed on its own; after it, Swoop moved it.
        if !st.actedSinceObserved && st.staleRefusals == 0 && now.focus != seen.focus { return "the focus moved" }
        return nil
    }

    /// The name of what a step acts on, for the ledger and the log.
    private func label(of cmd: Command, _ st: RunState) -> String? {
        switch cmd {
        case .click(.element(let id), _, _), .focus(.element(let id)):
            guard let e = (st.snap ?? st.pinned)?.element(id) else { return nil }
            return e.label.isEmpty ? e.placeholder : e.label
        case .click(.label(let q, _), _, _), .click(.nth(let q, _, _), _, _):
            return q
        default:
            return nil
        }
    }

    /// For typing: whether the field already holds the text. nil when it cannot be read, or when it is a To/Cc
    /// box (names become chips, so the text vanishes even though it worked).
    private func fieldShows(_ cmd: Command, _ st: RunState) -> Bool? {
        let text: String, into: Target?
        switch cmd {
        case .type(let t, let i): text = t; into = i
        case .setValue(let tg, let t): text = t; into = tg
        default: return nil
        }
        var el: AXUIElement?, meta: Element?
        if case .element(let id)? = into, let s = st.snap ?? st.pinned, let e = s.element(id) { el = s.refs[id]; meta = e }
        else { el = AX.focusedElement(pid: st.pid); meta = st.lastField }
        if let m = meta, Risk.pickerField(m.label + " " + m.placeholder) { return nil }
        guard let el, let v = AX.copy(el, kAXValueAttribute) as? String else { return nil }
        let want = text.filter { !$0.isWhitespace }.lowercased()
        guard !want.isEmpty else { return nil }
        return v.filter { !$0.isWhitespace }.lowercased().contains(want)
    }

    private func waitSettled(_ st: RunState) async {
        let deadline = Timeline.now() + 3_000_000_000
        while Timeline.now() < deadline && !st.token.cancelled {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == st.pid && AX.hasWindow(pid: st.pid) { break }
            try? await Task.sleep(nanoseconds: 15_000_000)
        }
        st.settling = false
    }

    // MARK: One command

    private enum Resolved { case node(Int, Element, AXSnapshot), point(CGPoint) }

    private func resolve(_ t: Target, _ st: RunState) async -> Resolved? {
        switch t {
        case .pointer: return .point(Overlay.mouseTopLeft)
        case .point(let x, let y):
            if st.normalizedPoints, let shot = st.shot {
                return .point(shot.toScreen(x * shot.pixelSize.width / 1000, y * shot.pixelSize.height / 1000))
            }
            return .point(st.shot?.toScreen(x, y) ?? CGPoint(x: x, y: y))
        case .element(let id):
            guard let s = st.snap ?? st.pinned, let e = s.element(id) else { return nil }
            // A remembered control must still be there, where it was, and usable (not in a tab or chat that was
            // switched away, not covered by a newer state of the app).
            if s.ageSeconds > 0.3, !AX.stillThere(s.refs[id], e) {
                st.lastRead = "#\(id) moved, is disabled or is no longer showing; read the window again"
                return nil
            }
            return .node(id, e, s)
        case .label, .nth:
            let settling = st.settling
            let attempts = settling ? 6 : 2
            for attempt in 0..<attempts {
                if settling && attempt == 0 { await waitSettled(st) }
                let fresh: Bool
                if st.snap == nil || st.snap!.pid != st.pid {
                    st.snap = AX.snapshot(pid: st.pid)
                    st.tl.mark("snapshot")
                    fresh = true
                } else {
                    fresh = st.snap!.ageSeconds < 0.15
                }
                guard let s = st.snap else { st.lastRead = "no readable window in pid \(st.pid)"; return nil }
                st.lastRead = "\(s.elements.count) controls read from \(s.appName) (pid \(s.pid))"
                switch t {
                case .nth(let tag, let hint, let n) where tag.isEmpty || tag.hasPrefix("\u{1}"):
                    // "the first link": by kind and reading order, page content before browser chrome.
                    Agent.shelfPicked = false
                    let wantsShelf = tag == "\u{1}video" && Shelf.wantsLatest(st.goal ?? st.task)
                    var picks = Agent.byKind(hint, s, video: tag == "\u{1}video", latest: wantsShelf)
                    if wantsShelf, !Agent.shelfPicked, AX.page(pid: st.pid).contains("/results?search_query") {
                        // YouTube draws its results in pieces: wait (at most 2 s) for "Latest from …" before settling for
                        // the first video in the list, which is the most popular, not the newest.
                        for _ in 0..<8 where !Agent.shelfPicked {
                            try? await Task.sleep(nanoseconds: 250_000_000)
                            guard let again = AX.snapshot(pid: st.pid) else { continue }
                            st.snap = again
                            picks = Agent.byKind(hint, again, video: true, latest: true)
                        }
                    }
                    let s = st.snap ?? s
                    let i = n == -1 ? picks.count - 1 : n - 1
                    if i >= 0 && i < picks.count {
                        if Agent.shelfPicked { st.steps.append(["cmd": "Video \(i + 1) of the \u{201C}Latest from\u{201D} shelf", "ms": 0, "via": picks[i].label.prefix(60).description]) }
                        st.tl.mark("ground")
                        return .node(picks[i].id, picks[i], s)
                    }
                case .nth(let q, let hint, let n):
                    if let e = Grounder.nth(q, hint: hint, n, in: s.elements) {
                        // Read ahead a moment ago: make sure it is still there before acting on it.
                        if !fresh, s.ageSeconds > 0.3, !AX.stillThere(s.refs[e.id], e) { st.snap = nil; continue }
                        st.tl.mark("ground")
                        return .node(e.id, e, s)
                    }
                case .label(let q, let hint):
                    // In a browser, "the search box" is the page's own (YouTube's), not the address bar.
                    if hint == .search, Sites.isBrowser(s.appName),
                       let m = Grounder.best(q, hint: hint, in: s.elements.filter { s.inWebArea($0.id) }), m.score >= 0.8 {
                        st.tl.mark("ground")
                        return .node(m.element.id, m.element, s)
                    }
                    if let m = Grounder.best(q, hint: hint, in: s.elements) {
                        if !fresh, s.ageSeconds > 0.3, !AX.stillThere(s.refs[m.element.id], m.element) { st.snap = nil; continue }
                        // Several controls with the same name: do not guess.
                        let ties = m.element.kind == .field ? [] : Grounder.ties(q, hint: hint, in: s.elements)
                        if ties.count > 1 { st.ambiguous = (ties, s); return nil }
                        st.tl.mark("ground")
                        return .node(m.element.id, m.element, s)
                    }
                default: break
                }
                // Look again: a cached tree may be stale, a fresh app may still be drawing.
                st.snap = nil
                if fresh && !settling && attempt > 0 { break }
                if fresh { try? await Task.sleep(nanoseconds: UInt64(60_000_000 * (attempt + 1))) }
            }
            // Not in the window in front: every window on screen (split screen, another app beside it). Found there, that
            // window comes forward first, the way you would click into it.
            if let base = AX.snapshot(pid: st.pid) {
                let screen = AX.screenSnapshot(front: base)
                let others = screen.elements.filter { screen.elsewhere($0.id) }
                var hit: Element?
                switch t {
                case .label(let q, let hint): hit = Grounder.best(q, hint: hint, in: others).flatMap { $0.score >= 0.6 ? $0.element : nil }
                case .nth(let q, let hint, let n) where !q.isEmpty && !q.hasPrefix("\u{1}"): hit = Grounder.nth(q, hint: hint, n, in: others)
                default: break
                }
                if let e = hit, let o = screen.owner(of: e.id) {
                    if st.mode == .dry { st.pid = o.pid } else { bringForward(o, st) }
                    st.snap = screen
                    st.tl.mark("ground-screen")
                    return .node(e.id, e, screen)
                }
            }
            return nil
        }
    }

    /// Bring a window from a screen snapshot to the front and make its app the one Swoop works in.
    func bringForward(_ o: AXSnapshot.Owner, _ st: RunState) {
        if let w = o.window {
            AXUIElementSetAttributeValue(w, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementPerformAction(w, kAXRaiseAction as CFString)
        }
        NSRunningApplication(processIdentifier: o.pid)?.activate()
        st.pid = o.pid
        usleep(120_000)
        st.context = AX.context(pid: o.pid)
    }

    /// Resolve, or put numbers on the tied controls and ask which one (the answer is "two", "the last one"...).
    private func resolveOrAsk(_ t: Target, _ cmd: Command, _ st: RunState) async throws -> Resolved? {
        st.ambiguous = nil
        if let r = await resolve(t, st) { return r }
        guard let (cands, snap) = st.ambiguous else { return nil }
        let shown = Array(cands.prefix(9))
        lock.withLock { pending = (cmd, shown, snap, st.pid, Date()) }
        overlay.badges(shown.map(\.frame))
        overlay.message("\(cands.count) match. Which one?", detail: "Say a number, 1 to \(shown.count)", style: .info, hold: 12)
        throw StepError.cancelled("asked which one (\(cands.count) matches)")
    }

    private func ask(_ question: String, near p: CGPoint) async -> Bool {
        await withCheckedContinuation { c in confirm.ask(question, near: p) { c.resume(returning: $0) } }
    }

    /// After typing a name into a To/Cc/invite field, wait for the app's suggestion list and click the best match.
    private func pickSuggestion(_ typed: String, below field: Element, _ st: RunState) async -> Element? {
        let q = Norm.text(typed)
        let qt = q.split(separator: " ").map(String.init)
        let deadline = Timeline.now() + 1_500_000_000
        while Timeline.now() < deadline && !st.token.cancelled {
            try? await Task.sleep(nanoseconds: 90_000_000)
            guard let s = AX.snapshot(pid: st.pid, budgetMs: 160) else { continue }
            var best: (Element, Double)?
            for e in s.elements where e.frame.minY >= field.frame.minY - 4 && e.frame.minY <= field.frame.maxY + 420
                && abs(e.frame.midY - field.frame.midY) > 4 && e.kind != .field && !e.label.isEmpty {
                let n = e.normLabel
                if n.contains("search directory") || n.contains("search people") { continue }
                let score = Grounder.textScore(q, qt, n, e.labelTokens)
                let kindBonus = [.row, .menu, .button, .other].contains(e.kind) ? 0.05 : 0
                if score >= 0.45, score + kindBonus > (best?.1 ?? 0) { best = (e, score + kindBonus) }
            }
            if let (e, _) = best {
                let out = executor.click(node: e.id, snap: s, count: 1, right: false, mode: st.mode)
                if out.ok { st.snap = nil; return e }
            }
        }
        return nil
    }

    /// Stop rather than act in the wrong place: if the user switched tab, chat or window in the target app
    /// (they clicked or typed since the last check and what it shows changed), nothing more is done.
    /// The #id a command acts on, if any.
    static func elementTarget(_ c: Command) -> Int? {
        switch c {
        case .click(.element(let id), _, _), .focus(.element(let id)), .setValue(.element(let id), _), .type(_, .element(let id)): return id
        default: return nil
        }
    }

    /// "Where is X" or a mark on X ("circle X", "underline X"): what the look can find when no control has that name.
    static func marksSomething(_ c: Command) -> Bool {
        switch c {
        case .point(.label, _), .point(.nth, _): return true
        case .ink(let sh, .label, _, _), .ink(let sh, .nth, _, _): return [.circle, .box, .underline, .arrow, .highlight].contains(sh)
        default: return false
        }
    }

    /// Commands that click, type or scroll in an app (the ones that wait out the user's own input).
    static func makesInput(_ cmd: Command) -> Bool {
        switch cmd {
        case .click, .focus, .type, .press, .setValue, .scroll, .calc: return true
        default: return false
        }
    }

    private func guardContext(_ cmd: Command, _ st: RunState) throws {
        switch cmd {
        case .click, .focus, .type, .press, .setValue, .scroll: break
        default: return
        }
        guard st.mode != .dry, st.mode != .guide, let before = st.context else { return }
        let now = AX.context(pid: st.pid)
        defer { st.checkedAt = Timeline.now() }
        guard now != before else { return }
        let userActed = (input?.lastUserAction ?? 0) > st.checkedAt
        if userActed {
            overlay.message("You switched to something else, so I stopped", detail: "Ask again when you\u{2019}re ready", style: .warn, hold: 3.5)
            throw StepError.cancelled("the window changed under me")
        }
        st.context = now   // Swoop's own last step changed it (opened a chat, a tab): follow along
    }

    func execute(_ cmd: Command, _ st: RunState) async throws {
        var mode = st.mode
        // A canvas (FigJam, Figma, Miro...) answers real input only: its point clicks, drags and keys go through the system
        // like a person's (it was ignoring them), and the pointer is put back where it was afterwards.
        var putBack: CGPoint?
        if mode == .background, Agent.canvasInput(cmd),
           VisionPolicy.isCanvas(app: appName(st.pid), title: AX.context(pid: st.pid)) {
            mode = .drive
            putBack = CGEvent(source: nil)?.location
        }
        defer { if let putBack { CGWarpMouseCursorPosition(putBack) } }
        // A model step on a control in another window (it saw the whole screen): bring that window forward first.
        if mode != .dry, mode != .guide, let s = st.snap, let id = Agent.elementTarget(cmd), s.elsewhere(id), let o = s.owner(of: id) {
            bringForward(o, st)
        }
        try guardContext(cmd, st)
        var t0 = Timeline.now()
        if mode == .drive, st.token.cancelled == false, let input, input.lastUserInput > st.startedAt {
            throw StepError.cancelled("you took over")
        }
        // Quiet period: while you are typing or clicking, wait until you pause before the next click or
        // keystroke, so Swoop's input never lands in the middle of yours. At most 4 s, then it carries on.
        if mode == .background, let input, Agent.makesInput(cmd) {
            let quiet: UInt64 = 500_000_000
            let limit = Timeline.now() + 4_000_000_000
            var waited = false
            while input.lastUserAction > st.startedAt, Timeline.now() &- input.lastUserAction < quiet, Timeline.now() < limit, !st.token.cancelled {
                if !waited { waited = true; overlay.message("Waiting for you to pause", detail: "then I\u{2019}ll carry on", style: .info, hold: 1.2) }
                try? await Task.sleep(nanoseconds: 60_000_000)
            }
            if st.token.cancelled { throw StepError.cancelled("stopped") }
            if waited { st.tl.mark("quiet") }
        }
        // Return in a chat or mail composer sends. Only when the user asked for a send (a model once pressed Return for
        // "delete the message" and sent it).
        if case .press(let keys) = cmd, keys.last == "return", !Agent.asksToSend(st.goal ?? st.task), returnWouldSend(st, needFocus: true) {
            overlay.message("Return would send this, so I didn\u{2019}t press it", detail: "say \u{201C}send it\u{201D} to send", style: .warn, hold: 3.5)
            throw StepError.cancelled("Return would have sent the message; the user did not ask to send")
        }
        if case .type(let text, let into) = cmd, text.contains("\n"), !Agent.asksToSend(st.goal ?? st.task), returnWouldSend(st, needFocus: into == nil) {
            let flat = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
            if flat.isEmpty {
                overlay.message("Return would send this, so I didn\u{2019}t press it", detail: "say \u{201C}send it\u{201D} to send", style: .warn, hold: 3.5)
                throw StepError.cancelled("a new line would have sent the message; the user did not ask to send")
            }
            return try await execute(.type(flat, into: into), st)
        }
        // Drawings from an earlier request go once this one starts changing the screen under them.
        if !st.inkCleared {
            switch cmd {
            case .click, .focus, .type, .setValue, .press, .scroll, .open, .files, .drag, .windows, .quit, .draw:
                st.inkCleared = true
                overlay.eraseInk(drawnBefore: st.began)
            default: break
            }
        }

        func record(_ label: String, via: String, at p: CGPoint?, rect: CGRect?, show: Bool = true) {
            let ms = Timeline.ms(t0, Timeline.now())
            st.localMs += ms
            st.done.append(label)
            var step: [String: Any] = ["cmd": label, "ms": (ms * 1000).rounded() / 1000, "via": via]
            if !executor.trace.isEmpty { step["calls"] = executor.trace.joined(separator: ", ") }
            executor.resetTrace()
            st.steps.append(step)
            st.tl.mark("act\(st.steps.count)")
            guard show else { return }
            let shown = mode == .dry ? "Would " + label.prefix(1).lowercased() + label.dropFirst() : label
            let detail = mode == .dry ? "dry run" : String(format: "%.1f ms", ms)
            if let p { overlay.act(shown, detail: detail, at: p, rect: rect, style: mode == .dry ? .dry : .act) }
            else { overlay.message(shown, detail: detail, style: mode == .dry ? .dry : .info, hold: 2) }
        }

        func gate(_ label: String, risky: String?, near p: CGPoint) async throws {
            guard mode != .dry, let risky, Risk.needsConfirm(risky, level: config.confirmLevel) else { return }
            let wait0 = Timeline.now()
            overlay.act("\(label)?", detail: "asks first: \(risky)", at: p, style: .warn, hold: 10)
            guard await ask("\(label)?", near: p) else {
                overlay.message("Cancelled", style: .warn, hold: 1.2)
                throw StepError.cancelled("not confirmed")
            }
            t0 += Timeline.now() - wait0   // the user's thinking time is not our latency
        }

        func handOff(_ kind: String, at p: CGPoint?, rect: CGRect?) throws -> Never {
            let what = kind == "verification_code" ? "the code" : "the password"
            if let p { overlay.act("Your turn: type \(what)", detail: "Swoop never types passwords or codes", at: p, rect: rect, style: .warn, hold: 6) }
            else { overlay.message("Your turn: type \(what)", detail: "Swoop never types passwords or codes", style: .warn, hold: 6) }
            throw StepError.cancelled("handed to you: \(kind)")
        }

        /// Guide: show where, in order, with a beat between steps so the eye can follow.
        func point(_ t: Target, note: String?, verb: String) async throws {
            guard let r = try await resolveOrAsk(t, cmd, st) else { throw StepError.unresolved("no control matching \(Agent.name(t)) on screen") }
            if st.pointed > 0 { try? await Task.sleep(nanoseconds: 1_300_000_000) }
            st.pointed += 1
            switch r {
            case .node(_, let e, _):
                let name = e.label.isEmpty ? e.placeholder : e.label
                let text = note ?? (name.isEmpty ? verb : "\(verb) \u{201C}\(name)\u{201D}")
                // "Where is X": a snug box and nothing else. Guide steps keep their caption.
                let plain = note == nil && verb == "Here:"
                if plain, st.pointed == 1 { overlay.eraseInk(drawnBefore: Date()) }   // showing something new clears the old marks
                overlay.ink(plain ? .box : .circle, rect: e.frame, text: nil, color: nil, caption: plain ? nil : text)
                if shouldTalk(st) { Speaker.shared.say(note ?? (verb == "Here:" ? (name.isEmpty ? "Here." : "Here\u{2019}s \(name).") : "\(verb) \(name)")) }
                record(text, via: "point", at: nil, rect: nil, show: false)
            case .point(let p):
                let text = note ?? verb
                overlay.ink(.circle, rect: CGRect(x: p.x - 16, y: p.y - 16, width: 32, height: 32), text: nil, color: nil, caption: text)
                if shouldTalk(st), let note { Speaker.shared.say(note) }
                record(text, via: "point", at: nil, rect: nil, show: false)
            }
        }

        if mode == .guide {
            switch cmd {
            case .click(let t, let count, let right):
                try await point(t, note: nil, verb: right ? "Right-click" : (count == 2 ? "Double-click" : "Click")); return
            case .focus(let t):
                try await point(t, note: nil, verb: "Click into"); return
            case .type(let text, let into):
                let short = text.count > 30 ? String(text.prefix(30)) + "\u{2026}" : text
                if let into { try await point(into, note: nil, verb: "Type \u{201C}\(short)\u{201D} in"); return }
                overlay.message("Type \u{201C}\(short)\u{201D}", detail: "your turn", style: .info, hold: 5); return
            case .press, .open, .scroll:
                overlay.message(cmd.describe(), detail: "your turn", style: .info, hold: 5)
                record(cmd.describe(), via: "guide", at: nil, rect: nil, show: false); return
            default: break
            }
        }

        /// Empty a text field: the named one, the focused one, else the likeliest input. Select all and delete, only
        /// ever inside a text field (anywhere else those keys could delete files or layers). Never sends.
        func clear(_ t: Target?) async throws {
            if mode == .dry || mode == .guide { record("Clear the text", via: mode.rawValue, at: nil, rect: nil); return }
            var frame: CGRect?
            if let t, t != .pointer {
                guard let r = try await resolveOrAsk(t, cmd, st), case .node(let id, let e, let s) = r else {
                    throw StepError.unresolved("no field matching \(Agent.name(t)) on screen")
                }
                if e.isSecure { try handOff("password_field", at: e.center, rect: e.frame) }
                _ = executor.focus(node: id, snap: s, mode: mode)
                frame = e.frame
                try? await Task.sleep(nanoseconds: 50_000_000)
            } else if let live = AX.focusedElement(pid: st.pid), AX.isTextEntry(live) {
                frame = AX.frame(live)
            } else {
                if st.snap == nil || st.snap!.pid != st.pid { st.snap = AX.snapshot(pid: st.pid) }
                guard let s = st.snap, let (id, e) = Agent.pickInput(s, recent: st.lastField) else { throw StepError.unresolved("no text field to clear") }
                if e.isSecure { try handOff("password_field", at: e.center, rect: e.frame) }
                _ = executor.focus(node: id, snap: s, mode: mode)
                frame = e.frame
                try? await Task.sleep(nanoseconds: 60_000_000)
            }
            guard let f = AX.focusedElement(pid: st.pid), AX.isTextEntry(f) else {
                throw StepError.unresolved("no text field has focus, so nothing was cleared")
            }
            if AX.describe(f, id: -1).isSecure { try handOff("password_field", at: nil, rect: nil) }
            let m: Mode = mode == .drive ? .drive : .background
            _ = executor.press(["cmd", "a"], pid: st.pid, mode: m)
            try? await Task.sleep(nanoseconds: 30_000_000)
            _ = executor.press(["delete"], pid: st.pid, mode: m)
            record("Clear the text", via: "keys", at: frame.map { CGPoint(x: $0.midX, y: $0.midY) }, rect: frame)
        }

        switch cmd {
        case .quit(let name):
            let label = cmd.describe()
            if mode == .dry || mode == .guide { record(label, via: mode.rawValue, at: nil, rect: nil); return }
            guard let url = AppIndex.shared.url(for: name),
                  let running = NSWorkspace.shared.runningApplications.first(where: { $0.bundleURL == url }) else {
                record("\(name) is not running", via: "noop", at: nil, rect: nil); return
            }
            running.terminate()   // the app may still ask to save unsaved work
            record(label, via: "quit-app", at: nil, rect: nil)

        case .draw(let spec):
            // "frame 100x100": a shape, and the exact size in the design app's own units.
            let parts = spec.split(separator: " ").map(String.init)
            let shape = parts.first ?? spec
            let exact: (Int, Int)? = parts.count > 1 ? {
                let n = parts[1].split(separator: "x").compactMap { Int($0) }
                return n.count == 2 ? (n[0], n[1]) : nil
            }() : nil
            let appName = (NSRunningApplication(processIdentifier: st.pid)?.localizedName ?? "").lowercased()
            let page = (st.context ?? "").lowercased()
            let designApps = ["figma", "sketch", "freeform", "penpot", "framer", "miro", "excalidraw", "tldraw", "whimsical"]
            guard designApps.contains(where: { appName.contains($0) || page.contains($0) }) else {
                // Not a design app: no model guessing (it once typed "arrow" into the address bar).
                overlay.message("Shapes are drawn in design apps", detail: "say \u{201C}draw an arrow to the …\u{201D} to point at something", style: .warn, hold: 3)
                throw StepError.cancelled("drawing shapes is built in for design apps only")
            }
            guard let win = Executor.windows(pid: st.pid).first, let wf = AX.frame(win) else { throw StepError.failed("no window to draw in") }
            let keys: [String: [String]] = ["rectangle": ["r"], "square": ["r"], "circle": ["o"], "ellipse": ["o"], "line": ["l"],
                                            "arrow": ["shift", "l"], "frame": ["f"]]
            // Middle of the canvas, clear of side panels.
            let c = CGPoint(x: wf.midX, y: wf.midY + 20)
            var (w, h): (CGFloat, CGFloat) = ["square", "circle"].contains(shape) ? (160, 160) : (shape == "line" || shape == "arrow" ? (220, 0) : (220, 140))
            if let (ew, eh) = exact {
                // On screen the canvas is zoomed: "18%" means 100 units are 18 points. Drag that, then type the size in.
                let zoom = Agent.designZoom(st.pid) ?? 1
                w = max(CGFloat(ew) * zoom, 12); h = max(CGFloat(eh) * zoom, 12)
                w = min(w, wf.width * 0.6); h = min(h, wf.height * 0.6)
            }
            let a = CGPoint(x: c.x - w / 2, y: c.y - h / 2), b = CGPoint(x: c.x + w / 2, y: c.y + h / 2)
            let label = cmd.describe()
            if mode == .dry || mode == .guide { record(label, via: mode.rawValue, at: c, rect: CGRect(x: a.x, y: a.y, width: w, height: max(h, 2))); return }
            _ = executor.press(keys[shape] ?? ["r"], pid: st.pid, mode: mode)
            try? await Task.sleep(nanoseconds: 60_000_000)
            let out = executor.drag(from: a, to: b, pid: st.pid, mode: mode)
            st.snap = nil
            var via = out.via
            if let (ew, eh) = exact {
                // The new shape is selected: its W and H boxes take the exact numbers.
                try? await Task.sleep(nanoseconds: 300_000_000)
                if await setDesignSize(ew, eh, st) { via += " + size \(ew)\u{00D7}\(eh)" } else { via += " (size by zoom)" }
            }
            record(label + (exact.map { " \($0.0)\u{00D7}\($0.1)" } ?? ""), via: via, at: b, rect: CGRect(x: a.x, y: a.y, width: w, height: max(h, 2)))

        case .windows(let layout):
            let label = cmd.describe()
            if mode == .dry || mode == .guide { record(label, via: mode.rawValue, at: nil, rect: nil); return }
            func pid(of name: String) async throws -> pid_t {
                if let url = AppIndex.shared.url(for: name),
                   let running = NSWorkspace.shared.runningApplications.first(where: { $0.bundleURL == url }) { return running.processIdentifier }
                let (out, p) = executor.open(name)
                guard out.ok, let p else { throw StepError.failed("could not open \(name)") }
                for _ in 0..<40 where Executor.windows(pid: p).isEmpty { try? await Task.sleep(nanoseconds: 50_000_000) }
                return p
            }
            func halves(_ area: CGRect) -> (CGRect, CGRect) {
                let w = floor(area.width / 2)
                return (CGRect(x: area.minX, y: area.minY, width: w, height: area.height),
                        CGRect(x: area.minX + w, y: area.minY, width: area.width - w, height: area.height))
            }
            // Every move can be taken back: remember where windows were.
            func move(_ w: AXUIElement, _ r: CGRect) {
                if let old = AX.frame(w) { st.undo.append { Executor.place(w, old) } }
                Executor.place(w, r)
            }
            /// Two windows of one app, side by side; returns them left, right.
            func pair(_ p: pid_t) async throws -> (AXUIElement, AXUIElement) {
                var wins = Executor.windows(pid: p)
                if wins.count < 2 {
                    _ = executor.press(["cmd", "n"], pid: p, mode: mode == .drive ? .drive : .background)
                    for _ in 0..<40 where Executor.windows(pid: p).count < 2 { try? await Task.sleep(nanoseconds: 50_000_000) }
                    wins = Executor.windows(pid: p)
                    if wins.count >= 2 { let ex = executor, w0 = wins[0]; st.undo.append { AX.perform(w0, kAXRaiseAction); _ = ex.press(["cmd", "w"], pid: p, mode: .background) } }
                }
                guard wins.count >= 2 else { throw StepError.failed("could not get a second window") }
                let (l, rgt) = halves(Executor.usableArea(for: wins[0]))
                move(wins[1], l)
                move(wins[0], rgt)
                // Both in front: bringing the app forward alone leaves the second window behind other apps.
                AX.perform(wins[1], kAXRaiseAction)
                AX.perform(wins[0], kAXRaiseAction)
                NSRunningApplication(processIdentifier: p)?.activate(options: [.activateAllWindows])
                return (wins[1], wins[0])
            }
            /// Load a page in one browser window: bring it forward, address bar, URL, Return.
            func load(_ url: String, in w: AXUIElement, pid p: pid_t) async {
                AX.perform(w, kAXRaiseAction)
                _ = AX.set(w, kAXMainAttribute, kCFBooleanTrue)
                _ = AX.set(w, kAXFocusedAttribute, kCFBooleanTrue)
                try? await Task.sleep(nanoseconds: 120_000_000)
                _ = executor.press(["cmd", "l"], pid: p, mode: mode == .drive ? .drive : .background)
                executor.typeKeys(url, pid: mode == .drive ? nil : p)
                _ = executor.press(["return"], pid: p, mode: mode == .drive ? .drive : .background)
                try? await Task.sleep(nanoseconds: 150_000_000)
            }
            func defaultBrowser() -> String? {
                guard let u = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!) else { return nil }
                return FileManager.default.displayName(atPath: u.path).replacingOccurrences(of: ".app", with: "")
            }
            let frontName = NSRunningApplication(processIdentifier: st.pid)?.localizedName ?? ""
            switch layout {
            case .maximizeSide(let left):
                let wins = Executor.windows(pid: st.pid).compactMap { w in AX.frame(w).map { (w, $0) } }.sorted { $0.1.minX < $1.1.minX }
                guard let (w, _) = left ? wins.first : wins.last else { throw StepError.failed("no window to fill the screen with") }
                AX.perform(w, kAXRaiseAction)
                move(w, Executor.usableArea(for: w))
            case .minimize:
                let appEl = AXUIElementCreateApplication(st.pid)
                guard let win = AX.element(appEl, kAXFocusedWindowAttribute) ?? Executor.windows(pid: st.pid).first else {
                    throw StepError.failed("no window to minimise")
                }
                guard AX.set(win, kAXMinimizedAttribute, kCFBooleanTrue) else { throw StepError.failed("this window can\u{2019}t be minimised") }
                st.undo.append { _ = AX.set(win, kAXMinimizedAttribute, kCFBooleanFalse) }
            case .hide(let name):
                var app = NSRunningApplication(processIdentifier: st.pid)
                if let name {
                    let url = AppIndex.shared.url(for: name)
                    app = NSWorkspace.shared.runningApplications.first { $0.bundleURL == url }
                    guard app != nil else { throw StepError.failed("\(name) is not running") }
                }
                guard let a = app, a.processIdentifier != getpid() else { throw StepError.failed("no app to hide") }
                a.hide()
                st.undo.append { a.unhide() }
            case .left, .right, .maximize:
                guard let win = Executor.windows(pid: st.pid).first else { throw StepError.failed("no window to move") }
                let area = Executor.usableArea(for: win)
                let (l, rgt) = halves(area)
                move(win, layout == .left ? l : (layout == .right ? rgt : area))
            case .sideBySide(let name):
                let p = name != nil ? try await pid(of: name!) : st.pid
                st.pid = p
                _ = try await pair(p)
            case .split(let a, let b, let named):
                let (siteA, siteB) = (Sites.url(a), Sites.url(b))
                let (appA, appB) = (AppIndex.shared.resolve(a), AppIndex.shared.resolve(b))
                let browser = named ?? (Sites.isBrowser(frontName) ? frontName : nil)
                    ?? ((appA == nil || appB == nil) && siteA != nil && siteB != nil ? defaultBrowser() : nil)
                if let br = browser, siteA != nil || siteB != nil {
                    // Two browser windows, a site in each.
                    let p = try await pid(of: br)
                    st.pid = p
                    let (wl, wr) = try await pair(p)
                    NSRunningApplication(processIdentifier: p)?.activate()
                    if let u = siteA { await load(u, in: wl, pid: p) }
                    if let u = siteB { await load(u, in: wr, pid: p) }
                } else if let x = appA, let y = appB {
                    let pa = try await pid(of: x), pb = try await pid(of: y)
                    guard let wa = Executor.windows(pid: pa).first, let wb = Executor.windows(pid: pb).first else { throw StepError.failed("both apps need a window") }
                    let (l, rgt) = halves(Executor.usableArea(for: wa))
                    move(wa, l)
                    move(wb, rgt)
                } else {
                    throw StepError.unresolved("could not tell which apps or sites \u{201C}\(a)\u{201D} and \u{201C}\(b)\u{201D} are")
                }
            case .side(let name, let left):
                let site = Sites.url(name), app = AppIndex.shared.resolve(name)
                if Sites.isBrowser(frontName), let u = site, Executor.windows(pid: st.pid).count >= 2 {
                    let wins = Executor.windows(pid: st.pid).sorted { (AX.frame($0)?.minX ?? 0) < (AX.frame($1)?.minX ?? 0) }
                    await load(u, in: left ? wins[0] : wins[wins.count - 1], pid: st.pid)
                } else if let x = app {
                    let p = try await pid(of: x)
                    guard let w = Executor.windows(pid: p).first else { throw StepError.failed("\(x) has no window") }
                    let (l, rgt) = halves(Executor.usableArea(for: w))
                    move(w, left ? l : rgt)
                    NSRunningApplication(processIdentifier: p)?.activate()
                } else {
                    throw StepError.unresolved("could not tell which app \u{201C}\(name)\u{201D} is")
                }
            }
            st.snap = nil
            st.context = AX.context(pid: st.pid)
            record(label, via: "ax-window", at: nil, rect: nil)

        case .drag(let from, let to):
            guard let ra = try await resolveOrAsk(from, cmd, st), let rb = try await resolveOrAsk(to, cmd, st) else {
                throw StepError.unresolved("could not find where to drag")
            }
            func pt(_ r: Resolved) -> CGPoint { if case .node(_, let e, _) = r { return e.center }; if case .point(let p) = r { return p }; return .zero }
            let (a, b) = (pt(ra), pt(rb))
            if mode == .dry || mode == .guide { record("Drag", via: mode.rawValue, at: b, rect: nil); return }
            let out = executor.drag(from: a, to: b, pid: st.pid, mode: mode)
            st.snap = nil
            record("Drag", via: out.via, at: b, rect: CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y)))

        case .choose(let n):
            guard let p = lock.withLock({ pending }), p.pid == st.pid, Date().timeIntervalSince(p.at) < 60 else {
                throw StepError.unresolved("nothing to choose from")
            }
            let index = n == -1 ? p.candidates.count - 1 : n - 1
            guard index >= 0 && index < p.candidates.count else { throw StepError.unresolved("there are only \(p.candidates.count) to choose from") }
            lock.withLock { pending = nil }
            overlay.clearBadges()
            st.snap = p.snap
            st.pinned = p.snap
            try await execute(p.cmd.retargeted(.element(p.candidates[index].id)), st)

        case .point(let t, let note):
            try await point(t, note: note, verb: "Here:")

        case .open(let name):
            if mode == .dry { record("Open \(name)", via: "dry", at: nil, rect: nil); return }
            // "Go to Home" in Figma means Figma's Home, not Apple's Home app: a button, tab or link of that name in the app in
            // front comes first.
            if Norm.text(st.task).hasPrefix("go to "), !name.contains(":"), !name.contains("."),
               let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != getpid(),
               let s = AX.snapshot(pid: front.processIdentifier, budgetMs: 250),
               let e = s.elements.first(where: { [.button, .tab, .link, .row].contains($0.kind) && $0.enabled && $0.normLabel == Norm.text(name) }) {
                overlay.act(e.label, at: e.center, rect: e.frame, style: .act, hold: 1.2)
                _ = executor.click(node: e.id, snap: s, count: 1, right: false, mode: mode)
                st.pid = front.processIdentifier
                st.snap = nil
                st.context = AX.context(pid: st.pid)
                st.checkedAt = Timeline.now()
                record("Click \u{201C}\(e.label)\u{201D} in \(front.localizedName ?? "the app")", via: "in-app before opening an app", at: e.center, rect: e.frame)
                return
            }
            overlay.message("Opening \(name)", style: .info, hold: 3)
            let previous = NSWorkspace.shared.frontmostApplication
            // Like a person: Spotlight, the app's name, Return (an app, not a site or folder, and not already in front).
            if config.actLikeAPerson, mode != .guide, !name.contains(":"), !name.hasPrefix("/"), !name.hasPrefix("~"),
               let app = AppIndex.shared.resolve(name), previous?.localizedName != app, let pid = await openWithSpotlight(app) {
                if previous?.processIdentifier != pid {
                    st.undo.append {
                        NSRunningApplication(processIdentifier: pid)?.hide()
                        if let prev = previous, let url = prev.bundleURL {
                            let c = NSWorkspace.OpenConfiguration(); c.activates = true
                            NSWorkspace.shared.openApplication(at: url, configuration: c, completionHandler: nil)
                        }
                    }
                }
                st.pid = pid
                st.snap = nil
                st.settling = true
                record("Open \(app)", via: "spotlight", at: nil, rect: nil)
                return
            }
            // A web address goes to the browser you are in (or were just in), not whichever is the default.
            let front = NSRunningApplication(processIdentifier: st.pid)
            let browser = front.flatMap { Sites.isBrowser($0.localizedName ?? "") ? $0.bundleURL : nil }
            // A YouTube search, done the way a person does it: its own search bar, typed, then (for "latest") the
            // "Latest from <channel>" shelf, else the channel's Videos tab. The search address is only the fallback.
            if config.actLikeAPerson, mode != .guide, name.hasPrefix("https://www.youtube.com/results?search_query="),
               let q = URLComponents(string: name)?.queryItems?.first(where: { $0.name == "search_query" })?.value, !q.isEmpty {
                // Said from another app (Teams, Figma): YouTube comes up in your browser first, then the same search.
                if browser == nil {
                    let (out, pid) = executor.open("https://www.youtube.com", browser: nil)
                    if out.ok, let pid { st.pid = pid; st.snap = nil; await waitForPage(pid) }
                }
                if Sites.isBrowser(appName(st.pid)), await youTubeLikeAPerson(q, latest: name.contains("sp=CAI"), st) {
                    st.snap = nil
                    // Swoop moved the page itself (YouTube, its results): the next step's guard starts from here.
                    st.context = AX.context(pid: st.pid)
                    st.checkedAt = Timeline.now()
                    record("Search YouTube for \u{201C}\(q)\u{201D}" + (name.contains("sp=CAI") ? ", latest" : ""), via: "youtube-search", at: nil, rect: nil)
                    return
                }
            }
            let (out, pid) = executor.open(name, browser: browser)
            guard out.ok else { throw StepError.failed("could not open \(name)") }
            if config.actLikeAPerson, !Agent.spotlightStage.isEmpty { st.steps.append(["cmd": "Spotlight", "ms": 0, "via": Agent.spotlightStage]); Agent.spotlightStage = "" }
            if let pid {
                if previous?.processIdentifier != pid {
                    st.undo.append {
                        NSRunningApplication(processIdentifier: pid)?.hide()
                        if let prev = previous, let url = prev.bundleURL {
                            let c = NSWorkspace.OpenConfiguration(); c.activates = true
                            NSWorkspace.shared.openApplication(at: url, configuration: c, completionHandler: nil)
                        }
                    }
                }
                st.pid = pid
            }
            st.snap = nil
            st.settling = true
            record("Open \(name)", via: out.via, at: nil, rect: nil)

        case .click(let target, let count, let right):
            var found = try await resolveOrAsk(target, cmd, st)
            if found == nil, case .nth(let tag, _, _) = target, tag.isEmpty || tag.hasPrefix("\u{1}"), Sites.isBrowser(appName(st.pid)) {
                // "Play the first video" right after a search: the results are still loading. Wait for them, look again.
                await waitForPage(st.pid)
                st.snap = nil
                found = try await resolveOrAsk(target, cmd, st)
            }
            guard let r = found else { throw StepError.unresolved("no control matching \(Agent.name(target)) on screen; \(st.lastRead)") }
            switch r {
            case .node(let id, let e, let s):
                let label = cmd.describe(label: e.label.isEmpty ? e.placeholder : e.label)
                if Risk.label(e.label) == "send", let typedIn = st.composeContext, AX.context(pid: st.pid) != typedIn {
                    overlay.message("The conversation changed, so I didn\u{2019}t send", style: .warn, hold: 3.5)
                    throw StepError.cancelled("conversation changed before sending")
                }
                try await gate(label, risky: Risk.label(e.label), near: e.center)
                if mode == .dry { record(label, via: "dry", at: e.center, rect: e.frame); return }
                // The real pointer clicks whatever is on top: never click through a window or popup covering it.
                if mode == .drive, let top = AX.owner(at: e.center), top != st.pid {
                    throw StepError.stale("something else is covering \(e.label.isEmpty ? "it" : e.label)")
                }
                let out = executor.click(node: id, snap: s, count: count, right: right, mode: mode)
                guard out.ok else { throw StepError.failed(out.error ?? "click failed") }
                st.snap = nil
                if e.kind == .field { st.lastField = e }
                if Risk.label(e.label) == "send" || Risk.label(e.label) == "post" { st.sent = true }
                record(label, via: out.via, at: e.center, rect: e.frame)
            case .point(let p):
                let label = cmd.describe()
                if mode == .dry { record(label, via: "dry", at: p, rect: nil); return }
                let out = executor.click(point: p, pid: st.pid, count: count, right: right, mode: mode)
                st.snap = nil
                record(label, via: out.via, at: p, rect: nil)
            }

        case .focus(let target):
            guard let r = try await resolveOrAsk(target, cmd, st), case .node(let id, let e, let s) = r else {
                throw StepError.unresolved("no field matching \(Agent.name(target)) on screen; \(st.lastRead)")
            }
            let label = cmd.describe(label: e.label.isEmpty ? e.placeholder : e.label)
            if mode == .dry { record(label, via: "dry", at: e.center, rect: e.frame); return }
            let out = executor.focus(node: id, snap: s, mode: mode)
            guard out.ok else { throw StepError.failed(out.error ?? "focus failed") }
            st.lastField = e
            if e.isSecure { try handOff("password_field", at: e.center, rect: e.frame) }
            record(label, via: out.via, at: e.center, rect: e.frame)

        case .type(let text, let into):
            var where_: (CGPoint, CGRect)?
            var target: (AXUIElement, Element, Bool)?
            if let into {
                guard let r = try await resolveOrAsk(into, cmd, st), case .node(let id, let e, let s) = r else {
                    throw StepError.unresolved("no field matching \(Agent.name(into)) on screen")
                }
                where_ = (e.center, e.frame)
                st.lastField = e
                if mode != .dry {
                    if e.isSecure { try handOff("password_field", at: e.center, rect: e.frame) }
                    let out = executor.focus(node: id, snap: s, mode: mode)
                    guard out.ok else { throw StepError.failed(out.error ?? "focus failed") }
                    if out.via == "ax-focus" { target = (s.refs[id], e, s.inWebArea(id)) }
                }
            } else if mode != .dry, st.lastField == nil, let live = AX.focusedElement(pid: st.pid), AX.isTextEntry(live) {
                // Something editable has focus right now (even an editor that is not a listed field): type there.
                let e = AX.describe(live, id: -1)
                where_ = (e.center, e.frame)
                target = (live, e, AX.inWebArea(live))
            } else {
                // No field named: the focused field, else the likeliest input on screen (a message box first).
                if st.snap == nil || st.snap!.pid != st.pid {
                    st.snap = AX.snapshot(pid: st.pid)
                    st.tl.mark("snapshot")
                }
                if let s = st.snap, let (id, e) = Agent.pickInput(s, recent: st.lastField) {
                    where_ = (e.center, e.frame)
                    st.lastField = e
                    if mode != .dry {
                        if e.isSecure { try handOff("password_field", at: e.center, rect: e.frame) }
                        if s.focusedID != id {
                            let out = executor.focus(node: id, snap: s, mode: mode)
                            guard out.ok else { throw StepError.failed(out.error ?? "focus failed") }
                        }
                        target = (s.refs[id], e, s.inWebArea(id))
                    }
                }
            }
            let label = cmd.describe()
            // Never type an address the user did not give and the screen does not show.
            let screenText = (st.snap?.elements ?? []).map { $0.label + " " + $0.value }.joined(separator: " ")
            let invented = Risk.inventedAddresses(text, allowed: st.task + " " + screenText + " " + st.done.joined(separator: " "))
            if !invented.isEmpty { throw StepError.failed("won't type \(invented[0]): it is not in the request or on screen") }
            if mode == .dry { record(label, via: "dry", at: where_?.0, rect: where_?.1); return }
            if let f = st.lastField, f.isSecure { try handOff("password_field", at: where_?.0, rect: where_?.1) }
            // To/Cc/invite boxes search as you type, and only real keystrokes start that search.
            let picker = st.lastField.map { Risk.pickerField($0.label + " " + $0.placeholder) } ?? false
            // A browser's address bar takes real keystrokes, or Return goes to what was there before.
            let addressBar = Sites.isBrowser(appName(st.pid)) && st.lastField.map { f in
                let w = Norm.text(f.label + " " + f.placeholder)
                return w.contains("address") || w.contains("smart search") || w.contains("search or enter") || w.contains("url")
            } ?? false
            let out = target.map { executor.type(text, into: $0.0, known: $0.1, web: $0.2 || picker || addressBar, pid: st.pid, mode: mode) }
                ?? executor.type(text, pid: st.pid, mode: mode)
            if let err = out.error, err == "password_field" || err == "verification_code" { try handOff(err, at: where_?.0, rect: where_?.1) }
            guard out.ok else { throw StepError.failed(out.error ?? "typing failed") }
            st.composeContext = AX.context(pid: st.pid)
            record(label, via: out.via, at: where_?.0, rect: where_?.1)
            if let field = st.lastField, Risk.pickerField(field.label + " " + field.placeholder) {
                t0 = Timeline.now()
                if let picked = await pickSuggestion(text, below: field, st) {
                    st.pickedSuggestion = true
                    record("Pick \u{201C}\(picked.label.prefix(50))\u{201D}", via: "suggestion", at: picked.center, rect: picked.frame)
                }
            }

        case .press(let chord) where st.pickedSuggestion && (chord == ["return"] || chord == ["tab"]) && st.lastField.map({ Risk.pickerField($0.label + " " + $0.placeholder) }) == true:
            // The recipient is already picked; Return now would only make a bare, unresolved name.
            st.pickedSuggestion = false
            record("Skip \(cmd.describe()) (suggestion already picked)", via: "skip", at: nil, rect: nil, show: false)

        case .press(let chord):
            let label = cmd.describe()
            var risky = Risk.chord(chord)
            if risky == nil, mode != .dry, mode != .guide, chord == ["return"] || chord == ["shift", "return"] {
                // Return in a chat or mail box sends the message.
                let field = st.lastField.map { $0.label + " " + $0.placeholder } ?? executor.focusedFieldText(pid: st.pid)
                if Risk.composer(field) { risky = "send" }
            }
            if risky == "send", let typedIn = st.composeContext, AX.context(pid: st.pid) != typedIn {
                overlay.message("The conversation changed, so I didn\u{2019}t send", style: .warn, hold: 3.5)
                throw StepError.cancelled("conversation changed before sending")
            }
            try await gate(risky == "send" && chord == ["return"] ? "Send the message" : label, risky: risky,
                           near: st.lastField?.center ?? Overlay.mouseTopLeft)
            if mode == .dry { record(label, via: "dry", at: nil, rect: nil); return }
            let focusBefore = chord == ["cmd", "n"] ? AX.focusedElement(pid: st.pid) : nil
            let out = executor.press(chord, pid: st.pid, mode: mode)
            guard out.ok else { throw StepError.failed(out.error ?? "key failed") }
            if risky == "send" { st.sent = true }
            if chord == ["cmd", "t"] || chord == ["cmd", "n"] {
                let p = st.pid, ex = executor, m = mode
                st.undo.append { _ = ex.press(["cmd", "w"], pid: p, mode: m) }
            }
            if chord == ["cmd", "n"] {
                // A new draft or window takes a moment to appear. Wait for it to take focus, so the next step
                // (or the model's next look) sees the draft, not the old window, and does not open a second one.
                let deadline = Timeline.now() + 700_000_000
                while Timeline.now() < deadline && !st.token.cancelled {
                    try? await Task.sleep(nanoseconds: 25_000_000)
                    let now = AX.focusedElement(pid: st.pid)
                    if let now, focusBefore.map({ !CFEqual($0, now) }) ?? true { break }
                }
            }
            if cmd.changesScreen { st.snap = nil }
            record(label, via: out.via, at: nil, rect: nil)

        case .scroll(let dir, let n):
            let label = cmd.describe()
            let wf = st.snap?.windowFrame ?? AX.frame(AX.element(AXUIElementCreateApplication(st.pid), kAXFocusedWindowAttribute) ?? AXUIElementCreateApplication(st.pid))
            let p = wf.map { CGPoint(x: $0.midX, y: $0.midY) }
            if mode == .dry { record(label, via: "dry", at: nil, rect: nil); return }
            let out = executor.scroll(dir, lines: n, pid: st.pid, at: p, mode: mode)
            let back: [ScrollDir: ScrollDir] = [.up: .down, .down: .up, .left: .right, .right: .left]
            let (sp, ex, m) = (st.pid, executor, mode)
            st.undo.append { _ = ex.scroll(back[dir]!, lines: n, pid: sp, at: p, mode: m) }
            st.snap = nil
            record(label, via: out.via, at: nil, rect: nil)

        case .setValue(let t, let text):
            guard let r = try await resolveOrAsk(t, cmd, st), case .node(let id, let e, let s) = r else { throw StepError.unresolved("no field \(Agent.name(t))") }
            if e.isSecure { try handOff("password_field", at: e.center, rect: e.frame) }
            let label = cmd.describe()
            if mode == .dry || mode == .guide { record(label, via: mode.rawValue, at: e.center, rect: e.frame); return }
            let out = executor.setValue(node: id, snap: s, text: text)
            guard out.ok else { throw StepError.failed(out.error ?? "could not set value") }
            record(label, via: out.via, at: e.center, rect: e.frame)

        case .media(let key, let n):
            let label = cmd.describe()
            if mode == .dry || mode == .guide { record(label, via: mode.rawValue, at: nil, rect: nil); return }
            // The play/pause key toggles: "pause" with nothing playing (or "play" with something playing) would do the opposite.
            if key == "pause" && !Mic.somethingPlaying() { record("Already paused", via: "noop", at: nil, rect: nil); return }
            if key == "resume" && Mic.somethingPlaying() { record("Already playing", via: "noop", at: nil, rect: nil); return }
            let out = executor.media(key, times: n)
            let opposite = ["volumeup": "volumedown", "volumedown": "volumeup", "brightnessup": "brightnessdown", "brightnessdown": "brightnessup"]
            if let o = opposite[key] { let ex = executor; st.undo.append { _ = ex.media(o, times: n) } }
            record(label, via: out.via, at: nil, rect: nil)

        case .wait(let ms):
            try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000)
            st.snap = nil

        case .say(let s):
            speak(s, st)

        case .done:
            break

        case .ink(let shape, let t, let text, let color):
            var rect: CGRect
            var name = ""
            if case .pointer = t {
                let m = Overlay.mouseTopLeft
                rect = CGRect(x: m.x + 18, y: m.y + 16, width: 0, height: 0)
            } else {
                guard let r = try await resolveOrAsk(t, cmd, st) else { throw StepError.unresolved("no control matching \(Agent.name(t)) on screen") }
                switch r {
                case .node(_, let e, _):
                    rect = e.frame
                    name = e.label.isEmpty ? e.placeholder : e.label
                case .point(let p):
                    rect = shape == .write ? CGRect(origin: p, size: .zero) : CGRect(x: p.x - 16, y: p.y - 16, width: 32, height: 32)
                }
            }
            let shown = cmd.describe(label: name)
            overlay.ink(shape, rect: rect, text: text, color: color, caption: shape == .note ? nil : shown)
            record(shown, via: "ink", at: nil, rect: nil, show: false)

        case .erase:
            overlay.eraseInk()
            record("Erase drawings", via: "ink", at: nil, rect: nil, show: false)

        case .files(let action, let name):
            let label = cmd.describe()
            if mode == .dry || mode == .guide { record(label, via: mode.rawValue, at: nil, rect: nil); return }
            switch action {
            case .latestDownload:
                guard let u = FileFinder.latestDownload() else { throw StepError.failed("found nothing in Downloads") }
                guard NSWorkspace.shared.open(u) else { throw StepError.failed("could not open \(u.lastPathComponent)") }
                st.snap = nil; st.settling = true
                record("Open \u{201C}\(u.lastPathComponent)\u{201D}", via: "downloads", at: nil, rect: nil)
            case .revealLatestDownload:
                guard let u = FileFinder.latestDownload() else { throw StepError.failed("found nothing in Downloads") }
                NSWorkspace.shared.activateFileViewerSelecting([u])
                st.snap = nil; st.settling = true
                record("Show \u{201C}\(u.lastPathComponent)\u{201D} in Downloads", via: "downloads", at: nil, rect: nil)
            case .open, .reveal:
                overlay.message("Looking for \u{201C}\(name)\u{201D}", style: .think, hold: 3)
                let hits = await FileFinder.find(name)
                guard let u = hits.first else { throw StepError.unresolved("no file matching \u{201C}\(name)\u{201D} in your home folder") }
                if action == .open {
                    guard NSWorkspace.shared.open(u) else { throw StepError.failed("could not open \(u.lastPathComponent)") }
                    record("Open \u{201C}\(u.lastPathComponent)\u{201D}", via: "spotlight", at: nil, rect: nil)
                } else {
                    NSWorkspace.shared.activateFileViewerSelecting([u])
                    record("Show \u{201C}\(u.lastPathComponent)\u{201D} in Finder", via: "spotlight", at: nil, rect: nil)
                }
                st.snap = nil; st.settling = true
            case .search:
                try await finderSearch(name, st)
                record(label, via: "finder", at: nil, rect: nil)
            }

        case .system(let action):
            let label = cmd.describe()
            if mode == .dry || mode == .guide { record(label, via: mode.rawValue, at: nil, rect: nil); return }
            let wasDark = UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
            if let err = SystemControl.run(action, executor: executor) {
                // A missing permission is not something a model can fix: say what to allow, and stop.
                overlay.message("Couldn\u{2019}t do that yet", detail: err, style: .warn, hold: 5)
                throw StepError.cancelled(err)
            }
            if ["dark", "light", "toggledark"].contains(action) {
                let ex = executor
                st.undo.append { _ = SystemControl.run(wasDark ? "dark" : "light", executor: ex) }
            }
            if action.hasPrefix("settings:") { st.snap = nil; st.settling = true }
            record(label, via: "system", at: nil, rect: nil)

        case .openThing(let name):
            // A real control with that name in the front app (a tab, a chat, a folder): never plain text, such as a
            // message that happens to contain the words.
            if case .node(_, let e, _)? = try await resolveOrAsk(.label(name, .any), cmd, st), e.kind.actionable,
               e.label.count <= max(40, name.count * 3) {
                try await execute(.click(.label(name, .any), count: 1, right: false), st)
                return
            }
            // In a browser: go there the way a person would, through the address bar.
            if Sites.isBrowser(appName(st.pid)) {
                if mode == .dry || mode == .guide { record("Go to \(name)", via: mode.rawValue, at: nil, rect: nil); return }
                let m: Mode = mode == .drive ? .drive : .background
                _ = executor.press(["cmd", "l"], pid: st.pid, mode: m)
                try? await Task.sleep(nanoseconds: 80_000_000)
                executor.typeKeys(name, pid: mode == .drive ? nil : st.pid)
                try? await Task.sleep(nanoseconds: 120_000_000)
                _ = executor.press(["return"], pid: st.pid, mode: m)
                st.snap = nil; st.settling = true
                record("Go to \u{201C}\(name)\u{201D}", via: "address-bar", at: nil, rect: nil)
                return
            }
            throw StepError.unresolved("no app, site or control called \(name)")

        case .clearText(let t):
            try await clear(t)

        case .eraseOrClear:
            if overlay.inkShown {
                overlay.eraseInk()
                record("Erase drawings", via: "ink", at: nil, rect: nil, show: false)
            } else {
                try await clear(nil)
            }

        case .folder(let f):
            let label = cmd.describe()
            if mode == .dry || mode == .guide { record(label, via: mode.rawValue, at: nil, rect: nil); return }
            let home = FileManager.default.homeDirectoryForCurrentUser
            let urls: [String: URL] = ["downloads": home.appendingPathComponent("Downloads"), "documents": home.appendingPathComponent("Documents"),
                                       "desktop": home.appendingPathComponent("Desktop"), "applications": URL(fileURLWithPath: "/Applications"),
                                       "home": home, "icloud": home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")]
            // Finder's own Go shortcuts move the window you are in, like a person would.
            let keys: [String: [String]] = ["downloads": ["opt", "cmd", "l"], "documents": ["shift", "cmd", "o"], "desktop": ["shift", "cmd", "d"],
                                            "applications": ["shift", "cmd", "a"], "home": ["shift", "cmd", "h"], "recents": ["shift", "cmd", "f"],
                                            "icloud": ["shift", "cmd", "i"]]
            let inFinder = NSRunningApplication(processIdentifier: st.pid)?.bundleIdentifier == "com.apple.finder" && !Executor.windows(pid: st.pid).isEmpty
            if inFinder, let k = keys[f] {
                _ = executor.press(k, pid: st.pid, mode: mode == .drive ? .drive : .background)
                record(label, via: "finder-go", at: nil, rect: nil)
            } else if let u = urls[f] {
                guard NSWorkspace.shared.open(u) else { throw StepError.failed("could not open \(f)") }
                record(label, via: "open-folder", at: nil, rect: nil)
            } else {
                let (out, p) = executor.open("Finder")
                guard out.ok, let p else { throw StepError.failed("Finder did not open") }
                for _ in 0..<20 where Executor.windows(pid: p).isEmpty { try? await Task.sleep(nanoseconds: 50_000_000) }
                if Executor.windows(pid: p).isEmpty { _ = executor.press(["cmd", "n"], pid: p, mode: .background); try? await Task.sleep(nanoseconds: 300_000_000) }
                _ = executor.press(keys[f] ?? ["shift", "cmd", "f"], pid: p, mode: .background)
                st.pid = p
                record(label, via: "finder-go", at: nil, rect: nil)
            }
            st.snap = nil; st.settling = true

        case .setting(let k, let v):
            if k == "pace" {
                config.pace = v
                config.save()
                let say = ["deliberate": "Deliberate: I\u{2019}ll pause after each step so you can follow",
                           "balanced": "Balanced: a short pause after each step", "fast": "Fast: no pauses"][v] ?? v
                overlay.message(say, detail: "Swoop menu \u{203A} Action speed", style: .done, hold: 2.5)
                record(cmd.describe(), via: "setting", at: nil, rect: nil, show: false)
                return
            }
            if k == "talk" {
                config.talk = v
                config.save()
                if v == "off" { Speaker.shared.stop() }
            }
            overlay.message(v == "off" ? "Okay, I\u{2019}ll stay quiet" : "I\u{2019}ll talk back when you speak", detail: "Swoop menu \u{203A} Talk back", style: .done, hold: 2.5)
            record(cmd.describe(), via: "setting", at: nil, rect: nil, show: false)

        case .about(let topic):
            let modelName = (Config.models + Planner.nvidiaModels + Planner.groqModels).first { $0.id == config.model }?.title ?? config.model
            let text: String
            switch topic {
            case "model": text = "Everyday commands run right on this Mac with no AI. Harder ones go to \(modelName)."
            case "who": text = "I\u{2019}m Swoop. I click, type, draw and find things on your Mac when you ask."
            case "listening": text = handsFreeOn?() == true ? ["Hi, I can hear you.", "Yes, I\u{2019}m here. Go ahead.", "Loud and clear."].randomElement()!
                                                           : "I\u{2019}m not listening right now. Double-tap right \u{2325} to turn me on."
            case "hello": text = ["Hi! What can I do for you?", "Hey, I\u{2019}m here.", "Hello! Ready when you are."].randomElement()!
            case "thanks": text = ["You\u{2019}re welcome.", "Anytime.", "Happy to help."].randomElement()!
            case "praise": text = ["Thanks!", "Glad that worked.", "On to the next one."].randomElement()!
            case "howareyou": text = ["All good, ready when you are.", "Doing well. What\u{2019}s next?"].randomElement()!
            case "test": text = "I can hear you loud and clear."
            case "whatToWrite": text = "What should I write on it?"
            default: text = "Try: open Teams, type hello, where is Export, circle Send, dark mode, open my latest download."
            }
            // Thanked or praised: the character smiles and hops.
            if topic == "thanks" || topic == "praise" { NotificationCenter.default.post(name: StatusChip.cheer, object: nil) }
            speak(text, st)
            record(cmd.describe(), via: "about", at: nil, rect: nil, show: false)

        case .stickyHere(let text):
            let via = try await placeStickies([text], st, at: Overlay.mouseTopLeft)
            record(cmd.describe(), via: via, at: nil, rect: nil, show: false)

        case .sticky(let texts):
            let via = try await placeStickies(texts, st)
            record(cmd.describe(), via: via, at: nil, rect: nil, show: false)
            overlay.message(texts == [""] ? "Sticky added \u{00B7} say what to write" : texts.count == 1 ? "Sticky added" : "\(texts.count) stickies added",
                            detail: texts == [""] ? nil : texts.prefix(3).joined(separator: " \u{00B7} "), style: .done, hold: 2.5)

        case .note(let action, let text):
            let via = try await takeNote(action, text, st)
            record(cmd.describe(), via: via, at: nil, rect: nil, show: false)

        case .fileOp(let action, let place, let args):
            let via = try await fileChore(action, place: place, args: args, st)
            record(cmd.describe(), via: via, at: nil, rect: nil, show: false)

        case .shortcut(let name):
            let via = try await runShortcut(name, st)
            record(cmd.describe(), via: via, at: nil, rect: nil, show: false)

        case .ask(let app, let question):
            // Like a person: the assistant comes up, the question goes into its message box, Return sends it.
            try await execute(.open(app), st)
            try? await Task.sleep(nanoseconds: 900_000_000)
            await waitForPage(targetPID() ?? st.pid)
            st.pid = targetPID() ?? st.pid
            st.snap = nil
            st.context = AX.context(pid: st.pid)
            try await execute(.type(question, into: nil), st)
            try? await Task.sleep(nanoseconds: 150_000_000)
            try await execute(.press(["return"]), st)

        case .figjam(let action, let args):
            let via = try await runFigjam(action, args, st)
            record(cmd.describe(), via: via, at: nil, rect: nil, show: false)
            overlay.message(cmd.describe(), style: .done, hold: 2)

        case .figmaNew(let kind):
            let via = try await figmaNewFile(kind, st)
            record(cmd.describe(), via: via, at: nil, rect: nil, show: false)

        case .playSong(let query):
            let via = try await playSong(query, st)
            record(cmd.describe(), via: via, at: nil, rect: nil, show: false)

        case .hovered(let action):
            let via = try await actOnHovered(action, st)
            record(cmd.describe(), via: via, at: nil, rect: nil, show: false)

        case .closeAllTabs(let app):
            // Each tab, one ⌘W at a time, until the window it was in is gone: counted on screen, never guessed.
            if let app {
                guard let ra = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == app }) else {
                    overlay.message("\(app) isn\u{2019}t open", style: .info, hold: 2); record(cmd.describe(), via: "not open", at: nil, rect: nil, show: false); return
                }
                ra.activate()
                st.pid = ra.processIdentifier
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
            guard let win = Executor.windows(pid: st.pid).first else { throw StepError.unresolved("no window with tabs in front") }
            if mode == .dry || mode == .guide { record(cmd.describe(), via: mode.rawValue, at: nil, rect: nil); return }
            var closed = 0
            for _ in 0..<80 {
                if st.token.cancelled { break }
                _ = executor.press(["cmd", "w"], pid: st.pid, mode: mode)
                closed += 1
                try? await Task.sleep(nanoseconds: 140_000_000)
                let still = Executor.windows(pid: st.pid).contains { CFEqual($0, win) }
                if !still { break }
                // A "close all tabs?" or "leave page?" question: stop and let the user answer it.
                if let sheet = AX.element(win, "AXSheet") ?? (AX.copy(win, kAXChildrenAttribute as String) as? [AXUIElement])?.first(where: { AX.string(AX.copy($0, kAXRoleAttribute as String)) == "AXSheet" }) {
                    _ = sheet
                    overlay.message("\(appName(st.pid)) is asking something", detail: "answer it, then say it again", style: .warn, hold: 4)
                    break
                }
            }
            st.snap = nil
            record(cmd.describe(), via: "cmd-w \u{00D7}\(closed)", at: nil, rect: nil, show: false)
            overlay.message("Closed \(closed) tab\(closed == 1 ? "" : "s")", detail: appName(st.pid), style: .done, hold: 2.5)

        case .watch(let what):
            let via = startWatch(what, st)
            record(cmd.describe(), via: via, at: nil, rect: nil, show: false)

        case .share(let what):
            let via = try await shareScreen(what, st)
            record(cmd.describe(), via: via, at: nil, rect: nil, show: false)
            overlay.message(cmd.describe(), style: .done, hold: 2)

        case .memory(let action, let note):
            let mem = Memory.shared
            switch action {
            case "add":
                mem.remember(note)
                overlay.message("Got it, I\u{2019}ll remember that", detail: "\u{201C}\(note.prefix(60))\u{201D}", style: .done, hold: 2.5)
            case "forget":
                let n = mem.forget(note)
                overlay.message(n == 0 ? "I had nothing like that to forget" : "Forgotten", detail: n > 1 ? "\(n) notes" : nil, style: n == 0 ? .info : .done, hold: 2.5)
            case "reset":
                mem.reset()
                overlay.message("My memory is clear", style: .done, hold: 2.5)
            default:
                let notes = mem.all
                answerLabel(notes.isEmpty ? "Nothing yet. Say \u{201C}remember that \u{2026}\u{201D}" : notes.suffix(8).map { "\u{2022} " + $0 }.joined(separator: "\n"))
            }
            record(cmd.describe(), via: "memory", at: nil, rect: nil, show: false)

        case .focusWindow(let app, let left):
            let name = app ?? appName(st.pid)
            guard let ra = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == name }) else {
                throw StepError.unresolved("\(name) is not open")
            }
            let wins = Executor.windows(pid: ra.processIdentifier).compactMap { w in AX.frame(w).map { (w, $0) } }
            guard let pick = left ? wins.min(by: { $0.1.minX < $1.1.minX }) : wins.max(by: { $0.1.minX < $1.1.minX }) else {
                throw StepError.unresolved("no \(name) window")
            }
            if mode == .dry { record(cmd.describe(), via: "dry", at: nil, rect: nil); return }
            bringForward(AXSnapshot.Owner(ids: 0..<0, pid: ra.processIdentifier, window: pick.0, app: name, title: "", frame: pick.1), st)
            st.snap = nil
            record(cmd.describe(), via: "ax-raise", at: nil, rect: nil)

        case .calc(let keys, let shown):
            // In Calculator: press the keys like a person (Esc first, so a new sum starts clean). Elsewhere: the answer.
            let front = NSRunningApplication(processIdentifier: st.pid)
            let inCalc = front?.localizedName == "Calculator" || front?.bundleIdentifier == "com.apple.calculator"
            if inCalc {
                if mode == .dry { record(cmd.describe(), via: "dry", at: nil, rect: nil); return }
                if keys == "\u{1b}" {
                    _ = executor.press(["escape"], pid: st.pid, mode: .background)
                } else {
                    if !shown.isEmpty { _ = executor.press(["escape"], pid: st.pid, mode: .background) }
                    executor.typeKeys(keys, pid: st.pid)
                }
                record(cmd.describe(), via: "keys", at: nil, rect: nil)
            } else if !shown.isEmpty {
                answerLabel(shown)
                record(shown, via: "sum", at: nil, rect: nil, show: false)
            } else if keys == "\u{1b}" {
                throw StepError.unresolved("nothing to clear here")
            } else {
                throw StepError.cancelled("the rest of a sum only means something in Calculator")
            }

        case .recap:
            if let last = lock.withLock({ lastRecap }) {
                let steps = last.steps.prefix(8).map { "\u{2022} " + $0 }.joined(separator: "\n")
                answerLabel("\u{201C}\(last.request.prefix(60))\u{201D}\n" + steps)
            } else {
                answerLabel("Nothing yet this session")
            }
            record(cmd.describe(), via: "recap", at: nil, rect: nil, show: false)
        }
    }

    /// A large answer label at the top centre of the main screen, under the status chip.
    func answerLabel(_ text: String) {
        overlay.eraseInk(drawnBefore: Date())   // a new answer replaces the last one
        DispatchQueue.main.async {
            let screen = NSScreen.screens.first
            let top = screen.map { $0.frame.maxY - $0.visibleFrame.maxY } ?? 32
            let mid = (screen?.frame.width ?? 1440) / 2
            self.overlay.ink(.label, rect: CGRect(x: mid, y: top + 96, width: 0, height: 0), text: text, color: nil, caption: nil)
        }
    }

    // MARK: Talking, drawing, files

    /// Talk back when the user talked to Swoop (or always / never, from the menu).
    func shouldTalk(_ st: RunState) -> Bool {
        switch config.talk {
        case "always": return true
        case "off": return false
        default: return st.source == "voice" || st.source == "handsfree"
        }
    }

    /// Say it on screen, and out loud when talking back. Speech never holds up the next step.
    /// Swoop talking back: the words in the rounded box under the chip (white on a dark page, black on a light one), the
    /// way an answer is shown in text, gone after a few seconds; out loud too when talking back is on.
    func speak(_ text: String, _ st: RunState) {
        reply(text)
        if shouldTalk(st) { Speaker.shared.say(text) }
    }

    /// The reply box under the chip, without wiping marks Swoop has just drawn. Fades after a few seconds.
    func reply(_ text: String) {
        let hold = max(4.0, Double(text.count) / 12)
        DispatchQueue.main.async {
            let screen = NSScreen.screens.first
            let top = screen.map { $0.frame.maxY - $0.visibleFrame.maxY } ?? 32
            let mid = (screen?.frame.width ?? 1440) / 2
            // Just under the chip (it is about 122 points tall under the menu bar).
            self.overlay.ink(.label, rect: CGRect(x: mid, y: top + 134, width: 0, height: 0), text: text, color: nil, caption: nil, cursor: false)
            let drawn = Date().addingTimeInterval(1.5)
            DispatchQueue.main.asyncAfter(deadline: .now() + hold) { self.overlay.eraseInk(drawnBefore: drawn) }
        }
    }

    /// A sentence with several requests: a model lists the steps, then each runs in order, through the instant grammar
    /// when it can and the step model otherwise, always told the overall goal. Stops at the first step that fails.
    /// Answer a question from the front window's text: a box on the source and a large label
    /// with the answer under it. Only drawing lines from the model are used; anything else is ignored.
    func runAnswer(_ text: String, _ st: RunState, look forced: Bool? = nil, seek: String? = nil, shape: InkShape? = nil) async -> String {
        overlay.message("Looking\u{2026}", style: .think, hold: 12)
        let shapeAsked = shape
        guard let snap = st.snap ?? AX.snapshot(pid: st.pid) else {
            overlay.message("I can\u{2019}t read this window", style: .warn, hold: 3)
            return "unresolved: window not readable"
        }
        // The whole screen: a question may be about the window beside the one in front.
        let screen = AX.screenSnapshot(front: snap)
        st.snap = screen
        let app = appName(st.pid)
        let title = screen.owners.count > 1 ? AX.describe(screen.owners) : AX.context(pid: st.pid)
        let labeled = snap.elements.filter { $0.kind.actionable && !($0.label.isEmpty && $0.placeholder.isEmpty) }.count
        let canLook = config.screenshots != "never" && Capture.allowed && !isBlocked(st.pid)
        let wantLook = canLook && (forced ?? (config.screenshots == "always" || VisionPolicy.wanted(request: text, app: app, title: title, labeled: labeled)))
        let canvas = VisionPolicy.isCanvas(app: app, title: title)

        // Eyes on demand: one capture, its words read on this Mac, and a marked copy for the vision model.
        var look: Eyes.Look?
        func takeLook() async {
            guard look == nil else { return }
            overlay.message("Looking at the screen\u{2026}", style: .think, hold: 15)
            look = await Eyes.look(pid: st.pid, elements: snap.elements, request: text, grid: canvas || labeled < 6, window: snap.windowFrame)
            if let look { st.shot = look.shot; st.tl.mark("look") }
        }
        if wantLook { await takeLook() }
        var words: [Int: Element] { Dictionary(uniqueKeysWithValues: (look?.words ?? []).map { ($0.id, $0) }) }

        // "Where is Huawei": the words are on screen, so box them straight away. No model.
        if let seek, let found = look?.words, !found.isEmpty {
            let ws = found + Eyes.phrases(found)
            let q = VisionPolicy.seekWords(seek)
            if let m = [Grounder.best(q, hint: .any, in: ws), Grounder.best(seek, hint: .any, in: ws)].compactMap({ $0 }).max(by: { $0.score < $1.score }),
               m.score >= 0.55 {
                overlay.eraseInk(drawnBefore: Date())
                overlay.ink(shape ?? .box, rect: m.element.frame, text: nil, color: nil, caption: nil)
                st.done.append("Here: \u{201C}\(m.element.label.prefix(40))\u{201D} (read off the screen)")
                return "done (read the screen)"
            }
        }

        func visionTurn() async -> (lines: [String], via: String)? {
            guard let look else { return nil }
            let t = Answer.turn(question: text, app: app, window: title, elements: screen.elements + look.words, memory: Memory.shared.text,
                                limit: max(90, look.marked.count + 30), include: Set(look.marked))
                + "\n" + Answer.visionNote(grid: look.grid) + (pointer.map { "\n" + $0 } ?? "")
            return await planner.visionAnswer(t, image: look.shot.jpeg)
        }
        // "What is this?", "how much is that?": the thing under the mouse pointer.
        let pointer = InstantParser.pointsAtSomething(text) ? pointerNote() : nil
        func textTurn() async -> (lines: [String], via: String)? {
            var t = Answer.turn(question: text, app: app, window: title, elements: screen.elements + (look?.words ?? []), memory: Memory.shared.text)
            if let pointer { t += "\n" + pointer }
            return await planner.answer(t)
        }

        var result: (lines: [String], via: String)?
        // How it looks (colours, pictures, shapes), or a canvas with no words: the picture. Otherwise the words
        // (Accessibility plus what was read off the screen) go to the fast text model.
        if look != nil, VisionPolicy.needsPicture(text) || ((look?.words.isEmpty ?? true) && labeled < 6) { result = await visionTurn() }
        if result == nil {
            result = await textTurn()
            // The words were not enough ("I can't see that on screen"): look, and ask the vision model once.
            if let r = result, r.lines.contains(where: VisionPolicy.saysCannotSee), canLook {
                await takeLook()
                if let seen = await visionTurn() { result = seen }
            }
        }
        guard let (lines, via) = result, !st.token.cancelled else {
            overlay.message("Couldn\u{2019}t get an answer", detail: "no model answered", style: .warn, hold: 3)
            return "unresolved: no answer"
        }
        st.tl.mark("answer")
        overlay.eraseInk(drawnBefore: Date())
        let read = words
        var shown = 0
        for line in lines {
            let l = line.trimmingCharacters(in: .whitespaces)
            if l.lowercased().hasPrefix("note"), let q = l.firstIndex(where: { $0 == "\"" || $0 == "\u{201C}" }) {
                let w = String(l[q...]).trimmingCharacters(in: CharacterSet(charactersIn: "\"\u{201C}\u{201D} "))
                guard !w.isEmpty else { continue }
                answerLabel(w)
                st.done.append("Answer: \u{201C}\(w.prefix(60))\u{201D}")
                shown += 1
                break
            }
            // A small model sometimes answers with just the number ("#100007"): take it as a box there.
            var parsed = LineParser.parse(l)
            if parsed == nil, l.hasPrefix("#"), let n = Int(l.dropFirst().prefix(while: \.isNumber)) { parsed = .ink(.box, .element(n), text: nil, color: nil) }
            guard let cmd = parsed else { continue }
            if case .done = cmd { break }
            // One mark: a label (box + answer) or, for "where is", a box. On a #ID, a word read off the screen, or
            // at picture pixels after a look.
            if case .ink(var shape, let t, var say, _) = cmd, shape == .label || shape == .box {
                if let asked = shapeAsked { shape = asked; say = nil }   // "circle the emoji": a circle there, no words
                if case .element(let id) = t, let w = read[id] {
                    overlay.ink(shape, rect: w.frame, text: say, color: nil, caption: nil)
                    st.done.append(shape == .label ? "Answer: \u{201C}\((say ?? "").prefix(60))\u{201D}" : "Here: \u{201C}\(w.label.prefix(40))\u{201D}")
                    shown += 1
                } else {
                    var run = cmd
                    var ok = false
                    if case .element(let id) = t, screen.element(id) != nil { ok = true }
                    // A position from the vision model is on a 0-1000 scale of the picture: turn it into picture pixels.
                    if case .element(let id) = t { run = .ink(shape, .element(id), text: say, color: nil) }
                    if case .point(let x, let y) = t, let shot = look?.shot, via.contains("looked"), x <= 1000, y <= 1000 {
                        run = .ink(shape, .point(x * shot.pixelSize.width / 1000, y * shot.pixelSize.height / 1000), text: say, color: nil)
                        ok = true
                    } else if case .point = t, st.shot != nil { ok = true; run = .ink(shape, t, text: say, color: nil) }
                    guard ok else { continue }
                    do { try await execute(run, st); shown += 1 } catch { continue }
                }
            }
            if shown >= 1 { break }   // one mark and one answer
        }
        if shown == 0 {
            // Overheard talk the model passed on: stay quiet. A typed or addressed question says it found nothing.
            if st.source != "handsfree" { overlay.message("I can\u{2019}t see that on screen", style: .warn, hold: 3) }
            return "unresolved: nothing to show (\(via)): " + lines.prefix(3).joined(separator: " | ").prefix(160)
        }
        return "done (\(via))"
    }

    func runPlanned(_ text: String, _ st: RunState) async -> String {
        overlay.message("Writing down the tasks\u{2026}", detail: String(text.prefix(48)), style: .think, hold: 8)
        let front = appName(st.pid)
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap(\.localizedName)
        let screen = (st.snap ?? takeCached(st.pid)).map { Prompt.elements(Prompt.relevant($0.elements, task: text, limit: 25), limit: 25) } ?? ""
        let t0 = Timeline.now()
        guard let (steps, via) = await planner.plan(Plan.turn(text, app: front, apps: apps, earlier: lock.withLock { recent }, screen: screen)
                                                       + (Memory.shared.text.map { "\nWhat the user asked Swoop to remember:\n" + $0 } ?? "")) else {
            st.steps.append(["cmd": "Plan", "ms": 0, "via": "no planner answered; one model task"])
            return planner.available ? await runModel(text, st, note: nil) : "needs model"
        }
        st.steps.append(["cmd": "Plan: " + steps.joined(separator: " \u{2192} "), "ms": Timeline.ms(t0, Timeline.now()), "via": via])
        return await runChecklist(text, steps: steps, st)
    }

    /// The tasks in order, one at a time, like a person: do it, wait for the screen to show it, then the next.
    /// A task is ticked only on evidence (its check, or the check model reading the screen). A miss gets one more
    /// try done differently (never for sends, deletes, payments); a second miss stops the run and says so.
    func runChecklist(_ text: String, steps: [String], _ st: RunState) async -> String {
        var list = Checklist(request: text, steps: steps)
        lock.withLock { lastChecklist = list }
        defer { lock.withLock { lastChecklist = list } }
        overlay.message(steps.count == 1 ? "1 task" : "\(steps.count) tasks", detail: list.line(current: nil), style: .info, hold: 2)
        for i in 0..<list.count {
            var step = list.items[i].step
            if st.token.cancelled { return "cancelled at step \(i + 1)" }
            // A skill's "If you see …: step": decided now, on the screen as it is.
            if let c = SkillBook.condition(step) {
                if screenShows(c.needle, pid: targetPID() ?? st.pid) {
                    list.replaceStep(i, with: c.step)
                    step = c.step
                } else {
                    list.finish(i, ok: true, evidence: "skipped: \u{201C}\(c.needle)\u{201D} is not on screen")
                    DebugLog.note("skill", "skipped \u{201C}\(step)\u{201D}")
                    continue
                }
            }
            list.start(i)
            overlay.message("\(i + 1)/\(list.count)  \(step)", detail: list.line(current: i), style: .info, hold: 10)
            let pid = targetPID() ?? st.pid
            let sub = RunState(pid: pid, tl: st.tl, token: st.token, mode: st.mode)
            sub.source = st.source
            sub.task = step
            sub.goal = text
            sub.facts = list.facts
            sub.checking = true
            sub.context = AX.context(pid: pid)
            sub.snap = nil          // read the page as it is now: the last task may have changed it a moment ago
            let before = seen(pid)
            var outcome = "done"
            let allowed = text + " " + list.facts.joined(separator: " ")
            if !Checklist.usesEarlier(step), let cmds = siteAware(parser.parse(step), step, pid) {
                // A task may only type words the user said, or something an earlier task found.
                if let bad = cmds.compactMap({ c -> String? in if case .type(let t, _) = c, !Agent.textFromRequest(t, request: allowed) { return t }; return nil }).first {
                    st.steps.append(["cmd": "Hold: \(step)", "ms": 0, "via": "would type \u{201C}\(bad.prefix(30))\u{201D}, not in the request"])
                    list.finish(i, ok: false, evidence: "it would have typed words you didn\u{2019}t say")
                    overlay.message(list.summary(), detail: list.line(current: i), style: .warn, hold: 5)
                    return "stopped at step \(i + 1): text not in the request"
                }
                do { try await runInstant(cmds, sub) }
                catch StepError.cancelled(let why) { outcome = "cancelled: \(why)" }
                catch {
                    outcome = planner.available ? await runModel(step, sub, note: list.note(for: i, failed: Agent.reason(error))) : "unresolved: \(Agent.reason(error))"
                }
            } else if planner.available {
                outcome = await runModel(step, sub, note: list.note(for: i))
            } else {
                outcome = "needs model"
            }
            if outcome.hasPrefix("cancelled") { merge(sub, into: st, step: i); return outcome }
            if st.mode == .dry || outcome == "dry" { merge(sub, into: st, step: i); list.finish(i, ok: true, evidence: "dry run"); continue }

            // Did it happen? Wait for the screen like a person would, then look.
            var verdict = await confirm(list.items[i], text: text, before: before, pid: pid, outcome: outcome, st: sub)
            if verdict.ok == false, list.items[i].attempts < 2, !Checklist.once(step), planner.available, !st.token.cancelled {
                st.steps.append(["cmd": "Check: \(step)", "ms": 0, "via": "not there: \(verdict.why); trying again"])
                overlay.message("Not done yet, trying another way", detail: verdict.why, style: .info, hold: 3)
                list.start(i)
                sub.snap = nil
                outcome = await runModel(step, sub, note: list.note(for: i, failed: verdict.why))
                if outcome.hasPrefix("cancelled") { merge(sub, into: st, step: i); return outcome }
                verdict = await confirm(list.items[i], text: text, before: before, pid: pid, outcome: outcome, st: sub)
            }
            merge(sub, into: st, step: i)
            if let found = verdict.found { list.learn("task \(i + 1) (\(step)): \(found)") }
            st.steps.append(["cmd": "Check: \(step)", "ms": 0, "via": (verdict.ok == true ? "yes, " : verdict.ok == false ? "no, " : "unsure, ") + verdict.why])
            if verdict.ok == nil, outcome.hasPrefix("done") || outcome == "no actions" {
                // Nothing could confirm it either way: carry on, and say so at the end instead of claiming it was checked.
                list.finish(i, ok: true, evidence: "couldn\u{2019}t check: \(verdict.why)", checked: false)
                overlay.message("\(i + 1)/\(list.count)  \(step)", detail: "done, couldn\u{2019}t check it", style: .info, hold: 2)
                await waitForPage(targetPID() ?? sub.pid)
                continue
            }
            guard verdict.ok == true else {
                list.finish(i, ok: false, evidence: verdict.why)
                overlay.message(list.summary(), detail: list.line(current: i), style: .warn, hold: 6)
                return "stopped at step \(i + 1) (\(step)): not confirmed: \(verdict.why)"
            }
            list.finish(i, ok: true, evidence: verdict.why)
            overlay.message("\u{2713} \(i + 1)/\(list.count)  \(step)", detail: verdict.why, style: .done, hold: 2)
            // Let the screen settle before the next task reads it: a page loading, a chat opening.
            await waitForPage(targetPID() ?? sub.pid)
        }
        overlay.message(list.summary(), detail: list.line(current: nil), style: .done, hold: 3)
        let unchecked = list.items.filter { !$0.checked }.count
        return unchecked == 0 ? "done (\(list.count) tasks, each checked)" : "done (\(list.count) tasks, \(unchecked) not checked)"
    }

    /// One request the model works out by itself, then checked on screen like a task of a list: "Done" only on evidence,
    /// one more try done differently on a miss, and an honest "didn't happen" after that.
    func checkedModel(_ text: String, _ st: RunState, note: String?) async -> String {
        let before = seen(st.pid)
        let item = Checklist.Item(step: text, expect: Expect.from(text))
        st.checking = true
        var outcome = await runModel(text, st, note: note)
        guard outcome.hasPrefix("done"), st.mode != .dry, st.mode != .guide, !st.token.cancelled, item.expect != .none else { return outcome }
        // A message that went out, or nothing acted on: nothing to look for.
        if st.sent || st.done.allSatisfy({ $0.hasPrefix("Said:") }) { return outcome }
        var v = await confirm(item, text: text, before: before, pid: st.pid, outcome: outcome, st: st)
        if v.ok == false, !Checklist.once(text), !st.token.cancelled {
            overlay.message("Not done yet, trying another way", detail: v.why, style: .info, hold: 3)
            st.snap = nil
            outcome = await runModel(text, st, note: (note.map { $0 + "\n" } ?? "") + "An attempt at this did not work: \(v.why). Look at the screen as it is now and do it a different way.")
            guard outcome.hasPrefix("done") else { return outcome }
            v = await confirm(item, text: text, before: before, pid: st.pid, outcome: outcome, st: st)
        }
        st.steps.append(["cmd": "Check", "ms": 0, "via": (v.ok == true ? "yes, " : v.ok == false ? "no, " : "unsure, ") + v.why])
        switch v.ok {
        case true?: overlay.message("Done", detail: v.why, style: .done, hold: 2.5); return "done (checked)"
        case false?: overlay.message("That didn\u{2019}t happen", detail: v.why, style: .warn, hold: 5); return "not confirmed: \(v.why)"
        case nil: overlay.message("Done, but I couldn\u{2019}t check it", detail: v.why, style: .info, hold: 3); return "done (unchecked)"
        }
    }

    /// Commands that act on a canvas itself (not on a labelled control): a point, a drag, a key, a shape.
    static func canvasInput(_ cmd: Command) -> Bool {
        switch cmd {
        case .click(.point, _, _), .click(.pointer, _, _), .drag, .press, .draw: return true
        default: return false
        }
    }

    /// Action speed: Deliberate pauses after each step so people can follow (a demo, a shared screen), Balanced a little,
    /// Fast not at all.
    func pause(after cmd: Command) async {
        guard cmd.changesScreen || { if case .type = cmd { return true }; return false }() else { return }
        let ms: UInt64 = config.pace == "deliberate" ? 650 : config.pace == "balanced" ? 220 : 0
        if ms > 0 { try? await Task.sleep(nanoseconds: ms * 1_000_000) }
    }

    private func merge(_ sub: RunState, into st: RunState, step i: Int) {
        st.done += sub.done.map { "[\(i + 1)] " + $0 }
        st.steps += sub.steps
        sub.steps = []; sub.done = []
        st.localMs += sub.localMs
        st.tokens.input += sub.tokens.input; st.tokens.output += sub.tokens.output; st.tokens.requests += sub.tokens.requests
        sub.tokens = (0, 0, 0, 0)
        st.undo += sub.undo
        st.pid = sub.pid
    }

    /// Whether the page's own content (links and text, not the search box) shows these words, re-read until `until`.
    func pageShows(_ words: String, pid: pid_t, until: Date) async -> Bool {
        let want = Norm.text(words).split(separator: " ").map(String.init).filter { $0.count >= 2 }
        guard !want.isEmpty else { return true }
        while true {
            if let s = AX.snapshot(pid: pid, budgetMs: 200) {
                let hit = s.elements.contains { e in
                    guard e.kind == .link, s.inWebArea(e.id), e.frame.width > 4, e.frame.height > 4 else { return false }
                    let l = " " + Norm.text(e.label) + " "
                    return want.allSatisfy { l.contains(" " + $0) }
                }
                if hit { return true }
            }
            if Date() > until { return false }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
    }

    /// The screen right now, in a few reads: the app in front, its window and page, the focused field.
    func seen(_ hint: pid_t) -> Seen {
        let front = NSWorkspace.shared.frontmostApplication
        let pid = front?.processIdentifier ?? hint
        var s = Seen(app: front?.localizedName ?? appName(pid), context: AX.page(pid: pid), stamp: AX.stamp(pid: pid).description)
        if let f = AX.focusedElement(pid: pid) { s.focused = AX.string(AX.copy(f, kAXValueAttribute)) }
        return s
    }

    /// Whether a task happened. Its rule first, re-read every 150 ms for as long as a person would wait; when the rule
    /// cannot tell (or says no), a fast text model reads the screen and the task and answers yes or no with evidence.
    func confirm(_ item: Checklist.Item, text: String, before: Seen, pid: pid_t, outcome: String, st: RunState) async
        -> (ok: Bool?, why: String, found: String?) {
        let t0 = Timeline.now()
        defer { st.tl.mark("check") }
        var now = seen(pid)
        if item.expect == .none {
            return outcome.hasPrefix("done") || outcome == "no actions" ? (true, "sent", nil) : (false, outcome, nil)
        }
        if item.expect != .judge {
            let deadline = Date().addingTimeInterval(item.expect.patience)
            while true {
                if let why = item.expect.holds(before: before, now: now) {
                    // The address can change before the page does (YouTube): the content must show it too.
                    if !item.shows.isEmpty {
                        let shown = await pageShows(item.shows, pid: NSWorkspace.shared.frontmostApplication?.processIdentifier ?? pid,
                                                    until: max(deadline, Date().addingTimeInterval(2.5)))
                        if !shown {
                            st.steps.append(["cmd": "Seen: \(item.step)", "ms": Timeline.ms(t0, Timeline.now()), "via": why + ", but the page doesn\u{2019}t show \u{201C}\(item.shows)\u{201D}"])
                            now = seen(pid)
                            break
                        }
                        let all = why + ", and the page shows \u{201C}\(item.shows)\u{201D}"
                        st.steps.append(["cmd": "Seen: \(item.step)", "ms": Timeline.ms(t0, Timeline.now()), "via": all])
                        return (true, all, nil)
                    }
                    st.steps.append(["cmd": "Seen: \(item.step)", "ms": Timeline.ms(t0, Timeline.now()), "via": why])
                    return (true, why, nil)
                }
                if Date() > deadline || st.token.cancelled { break }
                try? await Task.sleep(nanoseconds: 150_000_000)
                now = seen(pid)
            }
        }
        var missing = item.expect == .judge ? "" : item.expect.missing(now: now)
        if item.expect.holds(before: before, now: now) != nil, !item.shows.isEmpty {
            missing = "the page doesn\u{2019}t show \u{201C}\(item.shows)\u{201D} (\(now.context.prefix(80)))"
        }
        // A canvas (Figma, Miro...) shows its shapes to no text reader: say it could not be checked rather than guess.
        if item.expect == .judge, VisionPolicy.isCanvas(app: now.app, title: now.context) {
            return (nil, "a canvas, which the check can\u{2019}t read", nil)
        }
        // The rule could not see it: ask the check model, with the screen.
        guard planner.available || Keychain.hasGroqKey else {
            return item.expect == .judge ? (outcome.hasPrefix("done") ? true : false, outcome, nil) : (false, missing, nil)
        }
        let p = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? pid
        let screen = AX.snapshot(pid: p).map { Prompt.elements(Prompt.relevant($0.elements, task: item.step, limit: 40), limit: 40) } ?? ""
        let turn = Check.turn(request: text, task: item.step, before: before.text, now: now.text, screen: screen)
            + (missing.isEmpty ? "" : "A quick check found: \(missing).\n") + "What Swoop did for this task: \(st.done.suffix(6).joined(separator: "; "))\n"
        guard let (lines, via) = await planner.quick(system: Check.system, text: turn, maxTokens: 160) else {
            return (item.expect == .judge ? nil : false, missing.isEmpty ? "couldn\u{2019}t check" : missing, nil)
        }
        let v = Check.parse(lines)
        st.steps.append(["cmd": "Checked: \(item.step)", "ms": Timeline.ms(t0, Timeline.now()), "via": "\(via): \((v.ok == true ? "yes" : v.ok == false ? "no" : "?")) \(v.why)"])
        return (v.ok, v.why.isEmpty ? missing : v.why, v.found)
    }

    /// Open an app the way a person does: cmd+space, type its name, Return. Types only once Spotlight really has the
    /// keyboard (another launcher may own cmd+space); otherwise nil and the app is opened directly.
    func openWithSpotlight(_ app: String) async -> pid_t? {
        guard let url = AppIndex.shared.url(for: app), let bid = Bundle(url: url)?.bundleIdentifier else { return nil }
        executor.postKey(CGKeyCode(kVK_Space), flags: .maskCommand, pid: nil)
        var ready = false
        for _ in 0..<12 {
            try? await Task.sleep(nanoseconds: 40_000_000)
            if Agent.spotlightHasKeyboard() { ready = true; break }
        }
        guard ready else { Agent.spotlightStage = "Spotlight never had the keyboard"; return nil }
        try? await Task.sleep(nanoseconds: 160_000_000)   // the search box finishes opening
        executor.typeKeys(app, pid: nil)
        try? await Task.sleep(nanoseconds: 380_000_000)   // let the top hit settle on the app
        guard Agent.spotlightHasKeyboard() else { Agent.spotlightStage = "Spotlight closed while typing"; return nil }
        let typed: String = {
            guard let p = Agent.focusedAppPID(), let f = AX.focusedElement(pid: p) else { return "?" }
            return AX.string(AX.copy(f, kAXValueAttribute)) + " [" + AX.string(AX.copy(f, kAXRoleAttribute)) + "]"
        }()
        executor.postKey(CGKeyCode(kVK_Return), flags: [], pid: nil)
        // A cold start can take a few seconds; the keyboard moving to the app is the sign it is up.
        for _ in 0..<80 {
            try? await Task.sleep(nanoseconds: 50_000_000)
            if let p = Agent.focusedAppPID(), NSRunningApplication(processIdentifier: p)?.bundleIdentifier == bid { return p }
        }
        // Spotlight opened something else, or is still up: close it and let the app be opened directly.
        Agent.spotlightStage = "box had \u{201C}\(typed.prefix(40))\u{201D}; after Return the keyboard was in " + (Agent.focusedAppPID().flatMap { NSRunningApplication(processIdentifier: $0)?.localizedName } ?? "nothing")
        if Agent.spotlightHasKeyboard() { executor.postKey(CGKeyCode(kVK_Escape), flags: [], pid: nil) }
        return nil
    }
    nonisolated(unsafe) static var spotlightStage = ""

    /// The keyboard is in Spotlight's search (system-wide focus belongs to it).
    static func spotlightHasKeyboard() -> Bool {
        guard let pid = focusedAppPID() else { return false }
        return NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.apple.Spotlight"
    }

    /// The app that has the keyboard, read through Accessibility (current from any thread).
    static func focusedAppPID() -> pid_t? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(AXUIElementCreateSystemWide(), kAXFocusedApplicationAttribute as CFString, &v) == .success,
              let v, CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        var pid: pid_t = 0
        AXUIElementGetPid(v as! AXUIElement, &pid)
        return pid == 0 ? nil : pid
    }

    /// YouTube in the front browser: click its search bar, type, Return; for the latest, open the channel whose name was
    /// searched and its Videos tab (uploads newest first), else the newest-first results. false: nothing was done.
    func youTubeLikeAPerson(_ q: String, latest: Bool, _ st: RunState) async -> Bool {
        let pid = st.pid
        guard Sites.isBrowser(appName(pid)) else { return false }
        let browser = NSRunningApplication(processIdentifier: pid)?.bundleURL
        if !(" " + Norm.text(AX.context(pid: pid)) + " ").contains(" youtube ") {
            _ = executor.open("https://www.youtube.com", browser: browser)
        }
        // YouTube may still be loading (opened a moment ago): wait for it, and give its search bar a moment to appear.
        await waitForPage(pid)
        var found: (AXSnapshot, Element)?
        for _ in 0..<10 {
            if let s = AX.snapshot(pid: pid),
               let box = s.elements.first(where: { s.inWebArea($0.id) && $0.kind == .field && ($0.isSearch || $0.normLabel == "search" || $0.normPlaceholder == "search") }) {
                found = (s, box); break
            }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        guard let (s, box) = found else { return false }
        overlay.act("Search", at: box.center, rect: box.frame, style: .act, hold: 1.5)
        _ = executor.focus(node: box.id, snap: s, mode: st.mode)
        try? await Task.sleep(nanoseconds: 90_000_000)
        _ = executor.press(["cmd", "a"], pid: pid, mode: .background)
        executor.typeKeys(q, pid: pid)
        try? await Task.sleep(nanoseconds: 120_000_000)
        _ = executor.press(["return"], pid: pid, mode: .background)
        try? await Task.sleep(nanoseconds: 300_000_000)
        await waitForPage(pid)
        guard latest else { return true }
        // The results show the channel's newest uploads under "Latest from <channel>"; the video pick
        // that follows takes the first one there. Results draw in pieces, so give the shelf a moment to appear.
        for _ in 0..<8 {
            if let s = AX.snapshot(pid: pid), Shelf.heading(in: s.elements.filter { s.inWebArea($0.id) }, channel: q) != nil {
                st.steps.append(["cmd": "\u{201C}Latest from\u{201D} shelf on the results", "ms": 0, "via": "youtube-shelf"])
                return true
            }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        // No shelf: the channel itself (its name as a link in the results), then its Videos tab.
        let name = Norm.text(q)
        if let s2 = AX.snapshot(pid: pid),
           let ch = s2.elements.first(where: { s2.inWebArea($0.id) && $0.kind == .link && ($0.normLabel == name || $0.normLabel == "@" + name.replacingOccurrences(of: " ", with: "")) }) {
            overlay.act("Open \u{201C}\(ch.label)\u{201D}", at: ch.center, rect: ch.frame, style: .act, hold: 1.5)
            _ = executor.click(node: ch.id, snap: s2, count: 1, right: false, mode: st.mode)
            try? await Task.sleep(nanoseconds: 300_000_000)
            await waitForPage(pid)
            if let s3 = AX.snapshot(pid: pid),
               let tab = s3.elements.first(where: { s3.inWebArea($0.id) && ($0.kind == .tab || $0.kind == .link) && $0.normLabel == "videos" }) {
                overlay.act("Videos", at: tab.center, rect: tab.frame, style: .act, hold: 1.5)
                _ = executor.click(node: tab.id, snap: s3, count: 1, right: false, mode: st.mode)
                try? await Task.sleep(nanoseconds: 300_000_000)
                await waitForPage(pid)
                return true
            }
        }
        _ = executor.open("https://www.youtube.com/results?search_query=" + (q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? q) + "&sp=CAI%253D", browser: browser)
        await waitForPage(pid)
        return true
    }

    /// A design app's canvas zoom as a factor ("18%" is 0.18), from its zoom control.
    static func designZoom(_ pid: pid_t) -> CGFloat? {
        guard let s = AX.snapshot(pid: pid) else { return nil }
        for e in s.elements where e.normLabel.contains("zoom") || e.label.hasSuffix("%") {
            if let r = (e.label + " " + e.value).range(of: #"(\d{1,4})%"#, options: .regularExpression),
               let pct = Double((e.label + " " + e.value)[r].dropLast()), pct >= 1, pct <= 6400 { return CGFloat(pct / 100) }
        }
        return nil
    }

    /// Type exact W and H into the selected shape's size boxes (Figma: "W" / "H", or "Width" / "Height").
    func setDesignSize(_ w: Int, _ h: Int, _ st: RunState) async -> Bool {
        guard let s = AX.snapshot(pid: st.pid) else { return false }
        func box(_ names: [String]) -> Element? {
            s.elements.first { $0.kind == .field && (names.contains($0.normLabel) || names.contains($0.normPlaceholder)) }
        }
        guard let wb = box(["w", "width"]), let hb = box(["h", "height"]) else {
            // For finding the boxes next time: the editable controls on the right of the window (labels only).
            let right = s.windowFrame.map { $0.maxX - 320 } ?? 0
            let seen = s.elements.filter { $0.frame.minX >= right && ($0.kind == .field || $0.role.contains("Text") || $0.role.contains("Incrementor")) }
                .prefix(24).map { "\($0.role) \u{201C}\($0.label)\u{201D} ph=\u{201C}\($0.placeholder)\u{201D} @\(Int($0.frame.minX)),\(Int($0.frame.minY))" }
            st.steps.append(["cmd": "Size boxes not found", "ms": 0, "via": seen.joined(separator: " | ")])
            return false
        }
        for (b, v) in [(wb, w), (hb, h)] {
            _ = executor.focus(node: b.id, snap: s, mode: st.mode)
            try? await Task.sleep(nanoseconds: 80_000_000)
            _ = executor.press(["cmd", "a"], pid: st.pid, mode: .background)
            executor.typeKeys(String(v), pid: st.pid)
            _ = executor.press(["return"], pid: st.pid, mode: .background)
            try? await Task.sleep(nanoseconds: 120_000_000)
        }
        // Back to the canvas, so the next keys are not typed into a size box.
        _ = executor.press(["escape"], pid: st.pid, mode: .background)
        return true
    }

    /// A browser page still loading has almost nothing to read: wait (at most 4 s) until its links stop changing.
    func waitForPage(_ pid: pid_t) async {
        guard Sites.isBrowser(appName(pid)) else { return }
        let deadline = Date().addingTimeInterval(4)
        var last = -1
        while Date() < deadline {
            guard let s = AX.snapshot(pid: pid) else { try? await Task.sleep(nanoseconds: 200_000_000); continue }
            let n = s.elements.filter { $0.kind == .link && s.inWebArea($0.id) }.count
            if n >= 5 && n == last {
                lock.withLock { cached = s }
                return
            }
            last = n
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
    }

    /// "search for X" while a site with its own search is in front (YouTube, Amazon, ...): that site's search.
    func siteAware(_ steps: [Command]?, _ text: String, _ pid: pid_t) -> [Command]? {
        guard let steps, steps.count == 3, case .focus(.label("search", .search)) = steps[0], case .press(["return"]) = steps[2],
              Sites.isBrowser(appName(pid)) else { return steps }
        // The page's address, or just its title ("PewDiePie - YouTube"): the site's name as a whole word.
        let page = " " + Norm.text(AX.context(pid: pid)) + " "
        for (site, _) in InstantParser.siteSearch where site.count > 2 && !site.contains(" ") && page.contains(" " + site + " ") {
            if let better = parser.parse(text + " on " + site) { return better }
        }
        return steps
    }

    private func stepNote(_ goal: String, _ steps: [String], _ i: Int, failed: String?) -> String {
        var s = "The user asked: \u{201C}\(goal)\u{201D}. It was split into steps: " + steps.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "; ")
        s += ". Do step \(i + 1) only (\(steps[i])), then write done."
        if let failed { s += " A quick attempt at it stopped here: \(failed)." }
        return s
    }

    /// What the model should know beyond the window: what was asked just before (for "delete that", "the second one")
    /// and what is under the pointer (for "this").
    func contextNote(_ note: String?, _ st: RunState) -> String? {
        var parts: [String] = []
        if let note { parts.append(note) }
        if let mem = Memory.shared.text { parts.append("What the user asked Swoop to remember:\n" + mem) }
        if let owners = st.snap?.owners, owners.count > 1 {
            parts.append("Windows on screen (the element list covers all of them; acting on one brings its window forward):\n" + AX.describe(owners))
        }
        let earlier = lock.withLock { recent }
        if !earlier.isEmpty {
            parts.append("Earlier requests, oldest first (the user may refer to them):\n" + earlier.map { "- " + $0 }.joined(separator: "\n"))
        }
        // The tab, link, row or button under the mouse (not a scrap of text inside it): "this" means it.
        if let p = pointerNote() { parts.append(p) }
        if let text = selectedText(st.pid), !text.isEmpty { parts.append("Selected text: \u{201C}\(text.prefix(200))\u{201D}") }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    private func selectedText(_ pid: pid_t) -> String? {
        guard let f = AX.focusedElement(pid: pid) else { return nil }
        let s = AX.string(AX.copy(f, kAXSelectedTextAttribute))
        return s.isEmpty ? nil : s
    }

    /// Controls of one kind in reading order, for "the first link" / "the second result". In a web page, only the page's
    /// own links, and for results only those with a real title (not "Images", "Sign in" or a one-word nav link).
    static func byKind(_ hint: RoleHint, _ s: AXSnapshot, video: Bool = false, latest: Bool = false) -> [Element] {
        let nav: Set<String> = ["sign in", "images", "videos", "news", "maps", "shopping", "settings", "tools", "more", "feedback",
                                "privacy", "terms", "help", "all", "copilot", "chat", "search", "skip to content", "menu"]
        var c = s.elements.filter { e in
            guard e.enabled, e.frame.width > 4, e.frame.height > 4 else { return false }
            switch hint {
            case .link: return e.kind == .link && e.label.count >= 12 && !nav.contains(e.normLabel)
            case .tab: return e.kind == .tab
            case .button: return e.kind == .button
            default: return [.link, .row, .button, .tab].contains(e.kind) && !e.label.isEmpty
            }
        }
        let inPage = c.filter { s.inWebArea($0.id) }
        if !inPage.isEmpty { c = inPage }
        if video {
            // A video's link says how long, how old or how watched it is: "… 2 days ago 12:31", "1.2M views".
            let looks = c.filter { e in
                let l = e.label.lowercased()
                return l.contains(" views") || l.contains(" ago") || l.range(of: #"\b\d{1,2}:\d{2}\b"#, options: .regularExpression) != nil
                    || l.contains(" minutes") || l.contains(" seconds")
            }
            if looks.isEmpty {
                // A channel's Videos grid names videos by title only: long links below the page's own tabs.
                let tabs = s.elements.filter { $0.kind == .tab && s.inWebArea($0.id) }
                if let below = tabs.map(\.frame.maxY).max() {
                    c = c.filter { $0.frame.minY > below && $0.label.count >= 15 }
                } else {
                    c = []   // still loading: nothing, rather than some other link
                }
            } else {
                c = looks
            }
            // "Their latest video": the first one in the results' "Latest from <channel>" shelf.
            if latest, let shelf = latestShelf(s, videos: c), !shelf.isEmpty { shelfPicked = true; return shelf }
        }
        return c.sorted { a, b in
            let ra = Int(a.frame.minY / 12), rb = Int(b.frame.minY / 12)
            return ra != rb ? ra < rb : a.frame.minX < b.frame.minX
        }
    }

    /// The last video pick came from the "Latest from …" shelf (for the run log). Main-actor use only.
    nonisolated(unsafe) static var shelfPicked = false

    /// The videos of the "Latest from …" shelf on a YouTube results page, in order, or nil when there is no shelf.
    /// The shelf is the heading's own section of the page (its smallest enclosing group that holds videos below it).
    static func latestShelf(_ s: AXSnapshot, videos: [Element]) -> [Element]? {
        guard let h = Shelf.heading(in: s.elements.filter { s.inWebArea($0.id) }) else { return nil }
        var box: CGRect?
        if h.id < s.refs.count {
            var cur: AXUIElement? = AX.element(s.refs[h.id], kAXParentAttribute)
            for _ in 0..<7 {
                guard let c = cur else { break }
                if let f = AX.frame(c), f.height > h.frame.height * 2,
                   videos.contains(where: { $0.frame.midY > h.frame.minY && f.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }) {
                    box = f; break
                }
                cur = AX.element(c, kAXParentAttribute)
            }
        }
        let shelf = Shelf.videos(videos, heading: h, box: box)
        return shelf.isEmpty ? nil : shelf
    }

    /// The user asked for a send: "send it", "press enter", "submit".
    static func asksToSend(_ request: String) -> Bool {
        // "ask Claude …" is a question to send to the assistant.
        if InstantParser.askAssistant(request) != nil { return true }
        let w = Set(Norm.text(request).split(separator: " ").map(String.init))
        return !w.isDisjoint(with: ["send", "sent", "enter", "return", "submit", "post", "publish"])
    }

    static let messagingHints = ["teams", "slack", "outlook", "mail", "messages", "whatsapp", "telegram", "discord", "signal", "zoom", "webex",
                                 "skype", "wechat", "messenger", "linkedin", "gmail", "chatgpt", "claude", "gemini", "copilot", "chat"]

    /// Return here would send: a composer (not a search box) in a messaging app or page.
    func returnWouldSend(_ st: RunState, needFocus: Bool) -> Bool {
        let app = (NSRunningApplication(processIdentifier: st.pid)?.localizedName ?? "").lowercased()
        let ctx = (st.context ?? AX.context(pid: st.pid)).lowercased()
        guard Agent.messagingHints.contains(where: { app.contains($0) || ctx.contains($0) }) else { return false }
        guard needFocus else { return true }
        guard let f = AX.focusedElement(pid: st.pid), AX.isTextEntry(f) else { return false }
        let e = AX.describe(f, id: -1)
        if e.isSearch { return false }
        let words = Norm.text(e.label + " " + e.placeholder)
        return !(words.contains("search") || words.contains("find") || words.contains("subject"))
    }

    static let composeVerbs: Set<String> = ["write", "compose", "draft", "reply", "respond", "answer", "generate", "summarize", "summarise",
                                            "translate", "rewrite", "rephrase", "paraphrase", "fill", "describe", "explain"]
    static let filler: Set<String> = ["the", "a", "an", "to", "of", "and", "in", "on", "is", "it", "for", "with", "at", "my", "your"]

    /// Typed text comes from the request: most of its words were said, or the user asked for something to be written.
    static func textFromRequest(_ typed: String, request: String) -> Bool {
        let said = Norm.text(request).split(separator: " ").map(String.init)
        if !Set(said).isDisjoint(with: composeVerbs) { return true }
        let t = Norm.text(typed)
        if t.isEmpty { return false }
        let words = t.split(separator: " ").map(String.init)
        let long = words.filter { $0.count >= 2 && !filler.contains($0) }
        if long.isEmpty { return words.allSatisfy { said.contains($0) } }
        let found = long.filter { w in said.contains { $0 == w || ($0.count >= 4 && w.hasPrefix($0)) || (w.count >= 4 && $0.hasPrefix(w)) } }
        return Double(found.count) / Double(long.count) >= 0.5
    }

    /// Like a person would: bring Finder forward, start a search, type the words.
    func finderSearch(_ q: String, _ st: RunState) async throws {
        overlay.message("Searching Finder for \u{201C}\(q)\u{201D}", style: .info, hold: 3)
        let (out, pid) = executor.open("Finder")
        guard out.ok, let pid else {
            NSWorkspace.shared.showSearchResults(forQueryString: q)
            return
        }
        st.pid = pid
        for _ in 0..<20 where NSWorkspace.shared.frontmostApplication?.processIdentifier != pid {
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
        _ = executor.press(["cmd", "f"], pid: pid, mode: .background)
        var ready = false
        for _ in 0..<25 {
            try? await Task.sleep(nanoseconds: 40_000_000)
            if let f = AX.focusedElement(pid: pid), ["AXTextField", "AXSearchField"].contains(AX.string(AX.copy(f, kAXRoleAttribute))) { ready = true; break }
        }
        if ready { executor.typeKeys(q, pid: pid) } else { NSWorkspace.shared.showSearchResults(forQueryString: q) }
        st.snap = nil
        st.settling = true
    }

    /// Volume, playback, appearance, erasing: they need no window, so while another request is running they go at
    /// once, beside it, instead of waiting for it or stopping it.
    private func runAlongside(_ text: String, source: String) -> Bool {
        guard isBusy, let cmds = parser.parse(text), !cmds.isEmpty, cmds.allSatisfy(\.runsAlongside) else { return false }
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? getpid()
            let st = RunState(pid: pid, tl: Timeline(), token: CancelToken(), mode: self.config.mode)
            st.source = source
            st.task = text
            var outcome = "done"
            for c in cmds {
                do { try await self.execute(c, st) } catch { outcome = Agent.reason(error) }
            }
            RunLog.write(["text": text, "source": source, "path": "alongside", "outcome": outcome])
        }
        return true
    }

    /// Where "type ..." goes when no field is named.
    static func pickInput(_ s: AXSnapshot, recent: Element?) -> (Int, Element)? {
        if let r = recent, let e = s.element(r.id), e.frame == r.frame, e.kind == .field { return (r.id, e) }
        if let fid = s.focusedID, let e = s.element(fid), e.kind == .field, !e.isSecure { return (fid, e) }
        let window = s.windowFrame ?? .infinite
        // Skip names inside list and sidebar rows: those are inline rename boxes, not inputs.
        let candidates = s.elements.filter {
            $0.kind == .field && $0.enabled && !$0.isSecure && $0.frame.width >= 120 && $0.frame.height >= 14 && !s.insideRow($0.id)
        }
        func score(_ e: Element) -> Double {
            var v = 0.0
            if Risk.composer(e.label + " " + e.placeholder) { v += 100 }
            if e.isSearch { v -= 50 }
            if e.role == "AXTextArea" { v += 10 }
            v += min(20, Double(e.frame.width * e.frame.height) / 2000)
            if window != .infinite, window.height > 0 { v += 5 * Double((e.frame.midY - window.minY) / window.height) }   // compose boxes sit low
            return v
        }
        guard let best = candidates.max(by: { score($0) < score($1) }) else { return nil }
        return (best.id, best)
    }

    static func name(_ t: Target) -> String {
        switch t {
        case .label(let s, _): return "\u{201C}\(s)\u{201D}"
        case .nth(let s, _, let n): return "\u{201C}\(s)\u{201D} #\(n)"
        case .element(let id): return "#\(id)"
        case .point(let x, let y): return "(\(Int(x)), \(Int(y)))"
        case .pointer: return "the pointer"
        }
    }
}
