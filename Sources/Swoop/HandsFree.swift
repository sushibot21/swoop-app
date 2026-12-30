import AppKit
import SwoopCore

/// Hands-free listening: double-tap Option, then just talk. Swoop acts while you are still speaking:
/// a clause you have moved past ("open Safari, then ...") runs at once; a short self-contained command
/// runs after a brief steady moment; free text ("type ...", "search for ...") runs after a short pause.
/// "Stop" cancels what is running; "stop listening" (or double-tap Option, or Esc twice) ends it.
final class HandsFree {
    private weak var app: AppDelegate?
    private(set) var active = false
    private(set) var connecting = false            // turning on: waiting for the local Gemma
    private var lastVisionWarm = Date()            // the last time Gemma's hold was refreshed
    private var executed = 0            // closed clauses already run in this segment
    private var earlyClause: String?    // run early; the sentence may still go on and change its meaning
    private var lastText = ""
    private var earlyWork: DispatchWorkItem?
    private var pauseWork: DispatchWorkItem?
    private var heardInSegment = false
    private var segmentStarted = Date()
    private var lastHeard = Date()
    private var keepAlive: Timer?
    private var deafened = false        // heard while Swoop was talking out loud: probably its own voice
    private var groqChain: Task<Void, Never>?   // phrases sent to Groq, run in the order they were said
    private var lastCommitted: (text: String, at: Date)?   // the request before, to join a phrase that carries it on
    private var saidBefore: String?                         // description said just before a request ("at the bottom there's a blue bar")
    private var lastIgnored: (text: String, at: Date)?      // the last phrase that was not a request, kept for "open that"
    private var lastCallHint = Date.distantPast             // the last "say Swoop, … first" hint
    private var doneInSegment: [String] = []   // with Groq: clauses already run from the live words, while still talking
    private var heldBack = false                // a clause needed the model: the rest waits for the pause, to keep the order
    private var segmentCommits = 0

    /// Whisper on Groq hears whole phrases: requests run at each pause, in order, from Groq's text.
    var groqOn: Bool { (app?.config.transcriber == "groq") && Keychain.hasGroqKey }
    private var speechObserver: NSObjectProtocol?

    static let earlyDelay = 0.26        // steady this long: a complete short command runs
    static let freeTextPause = 0.95     // silent this long: a request only the model understands runs
    static let stopWords: Set<String> = ["stop", "cancel", "stop it", "never mind", "nevermind", "wait", "hold on", "abort"]
    static let sleepWords: Set<String> = ["stop listening", "go to sleep", "thats all", "that is all", "goodbye swoop", "bye swoop", "swoop stop listening"]
    static let guardNote = "Heard while listening hands-free, so it may be conversation that is not meant for you. If it is not a request to operate this Mac, write done and nothing else."

    /// For the simulator: when each clause was handed to the agent.
    private(set) var commits: [(text: String, at: Date)] = []

    init(app: AppDelegate) { self.app = app }

    /// Diagnostics only: listen to fed transcripts instead of the microphone.
    func simulateStart() { active = true; reset(); commits = [] }
    func simulateHeard(_ text: String) { heard(text) }

    /// The chip's stop button: listening off, including while it is still connecting (loading Gemma).
    func stopEverything() {
        DebugLog.note("stop", "chip stop: active \(active) connecting \(connecting)")
        if connecting {
            connecting = false
            app?.island.setConnecting(false)
            if let app, app.config.handsFreeOn { app.config.handsFreeOn = false; app.config.save() }
        }
        if active { stop() }
    }

    func toggle() {
        // Turned off again while still connecting: never mind.
        if connecting { connecting = false; app?.island.setConnecting(false); return }
        active ? stop() : start()
    }

    /// Turning on: with "keep Gemma loaded", the pill says Connecting until the local Gemma is up (Ollama started quietly
    /// if needed), then listening begins. At most 20 s; without it, looks use Groq only and Swoop says so.
    func start() {
        guard let app, !active, !connecting else { return }
        guard Listener.authorized else {
            Listener.requestPermissions { ok in
                if !ok { app.overlay.message("Allow Microphone and Speech Recognition for Swoop", style: .warn, hold: 4) }
            }
            return
        }
        guard app.config.keepVision, app.config.screenshots != "never" else { begin(); return }
        connecting = true
        app.island.setConnecting(true)
        Task { [weak self] in
            let ok = await withTaskGroup(of: Bool.self) { g -> Bool in
                g.addTask { await Planner.warmVision(keep: true) }
                g.addTask { try? await Task.sleep(nanoseconds: 20_000_000_000); return false }
                let first = await g.next() ?? false
                g.cancelAll()
                return first
            }
            await MainActor.run {
                guard let self, self.connecting else { return }
                self.connecting = false
                app.island.setConnecting(false)
                if !ok { app.overlay.message("Gemma didn\u{2019}t start", detail: "looking at the screen uses Groq only for now", style: .warn, hold: 3) }
                self.begin()
            }
        }
    }

    private func begin() {
        guard let app, !active else { return }
        guard Listener.authorized else {
            Listener.requestPermissions { ok in
                if !ok { app.overlay.message("Allow Microphone and Speech Recognition for Swoop", style: .warn, hold: 4) }
            }
            return
        }
        app.listener.captureAudio = groqOn
        app.listener.onContinuous = { [weak self] t in self?.heard(t) }
        app.listener.onSegmentEnded = { [weak self] in self?.segmentEnded() }
        do {
            try app.listener.startContinuous(context: app.agent.vocabulary)
        } catch {
            app.overlay.message("Microphone unavailable", detail: error.localizedDescription, style: .warn)
            return
        }
        active = true
        reset()
        app.agent.prefetch()
        app.island.setListening(true)
        if !app.config.handsFreeOn { app.config.handsFreeOn = true; app.config.save() }
        app.overlay.message("Listening hands-free", detail: "Just talk \u{00B7} double-tap \u{2325} to stop", style: .listen, hold: 2.5)
        app.setStatusIcon(listening: false)
        HandsFree.chime(start: true, on: app.config.sounds)
        keepAlive = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.tick() }
        if speechObserver == nil {
            // Swoop's own voice through the speakers reaches the microphone: drop what was heard while it talked.
            speechObserver = NotificationCenter.default.addObserver(forName: Speaker.ended, object: nil, queue: .main) { [weak self] _ in
                guard let self, self.active, self.deafened else { return }
                self.deafened = false
                self.rollover()
            }
        }
    }

    /// A soft sound when listening starts (the closing sound played backwards) or stops ("Bottle").
    static func chime(start: Bool, on: Bool) {
        guard on else { return }
        Sounds.play(start ? .start : .stop)
    }

    func stop(silent: Bool = false) {
        guard let app, active else { return }
        active = false
        CallAudio.shared.stop()
        // Off: the local Gemma goes too, freeing its memory.
        if app.config.keepVision { Planner.releaseVision() }
        cancelTimers()
        keepAlive?.invalidate(); keepAlive = nil
        app.listener.stopContinuous()
        app.setStatusIcon(listening: false)
        app.island.setListening(false)
        if app.config.handsFreeOn { app.config.handsFreeOn = false; app.config.save() }
        HandsFree.chime(start: false, on: app.config.sounds && !silent)
        if !silent { app.overlay.message("Stopped listening", style: .stopped, hold: 1.5) }
    }

    private func reset() {
        executed = 0
        doneInSegment = []
        heldBack = false
        segmentCommits = 0
        earlyClause = nil
        lastText = ""
        heardInSegment = false
        segmentStarted = Date()
    }

    private func cancelTimers() {
        earlyWork?.cancel(); earlyWork = nil
        pauseWork?.cancel(); pauseWork = nil
    }

    private func rollover() {
        cancelTimers()
        if app?.listener.continuous == true {
            app?.listener.rollover(context: app?.agent.vocabulary)
            app?.agent.refreshVocabulary()   // the next segment hears today's on-screen names
        }
        reset()
    }

    /// Each partial transcript of the current segment.
    private func heard(_ text: String) {
        guard active, let app else { return }
        DebugLog.heard(text)
        if Speaker.shared.recentlySpoke {
            if Speaker.shared.echoRisk {
                // Through the speakers: this is most likely Swoop hearing itself. Ignore it; the segment is reset when it stops.
                deafened = true
                cancelTimers()
                return
            }
            // Headphones: the user is talking over Swoop, so Swoop stops talking and listens.
            if text.split(separator: " ").count >= 2 { Speaker.shared.stop() }
        }
        lastHeard = Date()
        if !heardInSegment { heardInSegment = true; app.agent.prefetch() }
        lastText = text
        let clauses = InstantParser.clauses(InstantParser.clean(text)).flatMap { HandsFree.splitRunOn($0, parser: app.agent.parser) }
        guard let open = clauses.last else { return }

        // Clauses already followed by "then" / "and <verb>" are final: run them now (with Groq, at the pause instead).
        let closed = Array(clauses.dropLast())
        if !groqOn, closed.count > executed {
            for c in closed[executed...] {
                if let e = earlyClause, Norm.text(HandsFree.stripConnectors(c)) == Norm.text(e) { earlyClause = nil; continue }
                commit(c)
            }
            executed = closed.count
        } else if groqOn, closed.count > executed {
            // A part of the sentence you have moved on from runs now, while you keep talking ("open YouTube
            // on Edge, search for ..."). Only Swoop's own commands run this early; once a part needs the model, the rest
            // waits for the pause so everything still happens in the order said.
            for c in closed[executed...] {
                let t = HandsFree.followUp(HandsFree.stripConnectors(c), after: doneInSegment.last)
                // A vague "open <something>" waits for the pause and Groq's words (it once clicked text in a chat).
                let cmds = app.agent.parser.parse(t)
                // Names and search words are where live recognition slips ("PewDiePie" heard as "beautify by"):
                // those parts wait for the pause and Groq's words; structure (open an app or site, windows) runs now.
                let vague = (cmds ?? []).contains(where: HandsFree.carriesWords)
                if !heldBack, !t.isEmpty, cmds != nil, !vague {
                    commit(t)
                    doneInSegment.append(t)
                } else if t.split(separator: " ").count <= 2 && !HandsFree.soundsLikeRequest(t) {
                    // A leftover scrap of the last part ("Edge" after "open YouTube on Microsoft"): not a request of
                    // its own, so it does not hold back the parts after it.
                    continue
                } else {
                    heldBack = true
                }
            }
            executed = closed.count
        }

        let key = Norm.text(open)
        if HandsFree.sleepWords.contains(key) { stop(); return }
        if HandsFree.stopWords.contains(key) {
            app.agent.stop()
            rollover()
            return
        }
        app.overlay.hearing(open)

        cancelTimers()
        if earlyClause == nil && !groqOn {
            let e = DispatchWorkItem { [weak self] in self?.early(open) }
            earlyWork = e
            DispatchQueue.main.asyncAfter(deadline: .now() + HandsFree.earlyDelay, execute: e)
        }
        let p = DispatchWorkItem { [weak self] in self?.pause(open) }
        pauseWork = p
        // A recognised command can go sooner; a free-form request gets a little longer so it is not cut off.
        let known = app.agent.parser.parse(HandsFree.stripConnectors(open)) != nil
        // A free-form request costs a model call and can type and send things, so a cut-off one ("create a few") is worse
        // than a moment's wait.
        DispatchQueue.main.asyncAfter(deadline: .now() + (known ? 0.45 : HandsFree.freeTextPause), execute: p)
    }

    /// Steady for a moment: run it now if it is complete and cannot grow into something else.
    private func early(_ open: String) {
        guard active, earlyClause == nil, let app, let cmds = app.agent.parser.parse(open), safeEarly(cmds, clause: open) else { return }
        commit(open)
        earlyClause = HandsFree.stripConnectors(open)
    }

    /// "select a", "send it to the": a sentence that stops on a little word is not finished; wait a moment more.
    static let unfinishedEndings: Set<String> = ["a", "an", "the", "to", "of", "on", "in", "for", "with", "my", "this", "that",
                                                 "at", "into", "from", "and", "or", "then", "is", "are", "your", "our", "their",
                                                 "few", "some", "couple", "more", "about", "like", "by", "as", "but", "so", "if",
                                                 "because", "than", "very", "really", "all", "any", "each", "every", "his", "her",
                                                 "its", "saying", "says", "called", "named", "titled", "which", "who", "where", "what"]
    private var extensions = 0

    /// A pause: run what was said.
    private func pause(_ open: String) {
        guard active else { return }
        if let last = Norm.text(open).split(separator: " ").last.map(String.init), HandsFree.unfinishedEndings.contains(last), extensions < (groqOn ? 3 : 2) {
            extensions += 1
            let p = DispatchWorkItem { [weak self] in self?.pause(open) }
            pauseWork = p
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7, execute: p)
            return
        }
        extensions = 0
        if groqOn, let app {
            // The whole phrase goes to Whisper; the Mac's own words are the fallback if Groq is slow or fails.
            let audio = app.listener.segmentAudio()
            let fallback = lastText
            let done = doneInSegment
            let vocab = app.agent.vocabulary.prefix(80).joined(separator: ", ")
            let prev = groqChain
            groqChain = Task.detached(priority: .userInitiated) { [weak self] in
                await prev?.value
                let text = await Groq.transcribe(audio, prompt: "Commands to a Mac: " + vocab) ?? fallback
                await MainActor.run { self?.runPhrase(text, done: done) }
            }
            rollover()
            return
        }
        let text = HandsFree.stripConnectors(open)
        if let e = earlyClause, let app {
            if Norm.text(text) == Norm.text(e) || text.isEmpty { rollover(); return }   // nothing more was said
            let before = app.agent.parser.parse(e), after = app.agent.parser.parse(text)
            // "... on the right" then "... on the right side": same request, already done.
            if before != nil && before == after { rollover(); return }
            // The sentence went on to mean something else ("open spotify ... on the left in edge"):
            // once the early step has finished, take it back, then do the whole thing.
            let isRequest = after != nil || HandsFree.soundsLikeRequest(text)
            if isRequest {
                commits.append((text, Date()))
                app.agent.enqueueRevision(undo: e, then: text, note: after == nil ? HandsFree.guardNote : nil)
            }
            rollover()
            return
        }
        if !text.isEmpty {
            if app?.agent.parser.parse(text) != nil { commit(text) }
            else if app?.agent.notesOn != true, HandsFree.soundsLikeRequest(text) { commit(text, modelGuard: true) }
            else if app?.agent.noteIfTaking(text) == true {
                RunLog.write(["text": String(text.prefix(60)), "source": "handsfree", "outcome": "noted"])
            }
            else if text.split(separator: " ").count >= 2 {
                app?.overlay.message("\u{201C}\(text.prefix(40))\u{201D}", detail: "not a request, ignored", style: .info, hold: 1.5)
                // Local log only, so a missed command can be found later.
                RunLog.write(["text": String(text.prefix(60)), "source": "handsfree", "outcome": "ignored: not a request"])
            }
        }
        rollover()
    }

    /// A whole phrase (from Groq): each request in it goes on the list, in order.
    private func runPhrase(_ full: String, done: [String] = []) {
        guard active, let app else { return }
        var phrase = full
        if !done.isEmpty {
            // The first parts already ran while you were talking: only the rest is left (in Groq's better words).
            let parts = InstantParser.clauses(InstantParser.clean(full)).flatMap { HandsFree.splitRunOn($0, parser: app.agent.parser) }
                .map(HandsFree.stripConnectors).filter { !$0.isEmpty }
            // Find the parts that ran by what they say (other speech may have come first), and keep what follows.
            var lastMatch = -1
            for d in done {
                if let j = parts.indices.first(where: { $0 > lastMatch && Norm.similarity(Norm.text(parts[$0]), Norm.text(d)) >= 0.6 }) { lastMatch = j }
            }
            let rest = lastMatch >= 0 ? Array(parts[(lastMatch + 1)...]) : Array(parts.dropFirst(min(done.count, parts.count)))
            let kept = HandsFree.dropChatter(rest, parser: app.agent.parser)
            guard !kept.isEmpty else { return }
            phrase = kept.map { HandsFree.followUp($0, after: done.last) }.joined(separator: " and ")
        } else {
            // Speech before the request (someone nearby, "yeah he's got it"): start at the first part that is a request.
            let parts = InstantParser.clauses(InstantParser.clean(full)).flatMap { HandsFree.splitRunOn($0, parser: app.agent.parser) }
                .map(HandsFree.stripConnectors).filter { !$0.isEmpty }
            let kept = HandsFree.dropChatter(parts, parser: app.agent.parser)
            if !kept.isEmpty && kept.count < parts.count {
                phrase = kept.joined(separator: " and ")
                // What came before is often the where and what ("at the very bottom you'll see a blue bar"): the model gets it.
                let before = parts.prefix(parts.count - kept.count).joined(separator: ", ")
                if before.split(separator: " ").count >= 4 { saidBefore = before }
            }
        }
        // Local log only: what Groq heard, what had already run while talking, and what is left to do.
        RunLog.write(["text": String(full.prefix(120)), "source": "handsfree", "outcome": "phrase",
                      "done": done, "left": String(phrase.prefix(120))])
        let key = Norm.text(phrase)
        if HandsFree.sleepWords.contains(key) { stop(); return }
        if HandsFree.stopWords.contains(key) { app.agent.stop(); return }
        app.overlay.hearing(phrase)
        // A phrase that carries on the one before after a pause ("search for X on" ... "YouTube", "open two windows"
        // ... "on the right side"): do the whole sentence instead.
        if let prev = lastCommitted, Date().timeIntervalSince(prev.at) < 8 {
            let prevLast = Norm.text(prev.text).split(separator: " ").last.map(String.init) ?? ""
            let words = Norm.text(phrase).split(separator: " ")
            let standalone = app.agent.parser.parse(HandsFree.stripConnectors(phrase)) != nil || HandsFree.soundsLikeRequest(phrase)
            let carriesOn = ["on", "in", "at", "to", "for", "with", "from", "into", "onto", "and"].contains(words.first.map(String.init) ?? "")
            // Only a request that was really left hanging ("search for X on") takes the next phrase; "erase that" was complete.
            let hanging: Set<String> = ["on", "in", "for", "to", "with", "from", "at", "of", "the", "a", "an", "and", "into", "by", "then",
                                        "microsoft", "google", "adobe", "apple", "visual", "amazon"]
            let prevComplete = app.agent.parser.parse(prev.text) != nil && !hanging.contains(prevLast)
            if !prevComplete && (hanging.contains(prevLast) || (carriesOn && !standalone && words.count <= 8)) {
                let joined = prev.text + " " + HandsFree.stripConnectors(phrase)
                if app.agent.parser.parse(joined) != nil || HandsFree.soundsLikeRequest(joined) {
                    commits.append((joined, Date()))
                    lastCommitted = (joined, Date())
                    app.agent.enqueueRevision(undo: prev.text, then: joined, note: app.agent.parser.parse(joined) == nil ? HandsFree.guardNote : nil)
                    return
                }
            }
        }
        // Just an app's name right after "open YouTube" ("... Microsoft Edge"): that site, in that app.
        if let prev = lastCommitted, Date().timeIntervalSince(prev.at) < 8 {
            var bare = Norm.text(HandsFree.stripConnectors(phrase))
            for a in ["the ", "in ", "on ", "using ", "with "] { if let r = Norm.drop(prefix: a, from: bare) { bare = r } }
            if bare.split(separator: " ").count <= 3, app.agent.parser.parse(bare) == nil, let a = app.agent.parser.resolveApp(bare) {
                let joined = prev.text + " in " + a
                commits.append((joined, Date()))
                lastCommitted = (joined, Date())
                if app.agent.parser.parse(joined) != nil, Norm.text(prev.text).hasPrefix("open") {
                    app.agent.enqueueRevision(undo: prev.text, then: joined, note: nil)
                } else {
                    app.agent.enqueue("open " + a, source: "handsfree")
                }
                return
            }
        }
        let byName = HandsFree.addressed(phrase)
        // Several requests that depend on each other ("open YouTube, search for the latest PewDiePie video and play
        // it"): the whole sentence goes in as one, to be planned step by step.
        let clauses = InstantParser.clauses(InstantParser.clean(phrase)).map(HandsFree.stripConnectors).filter { !$0.isEmpty }
        let busyAudio = !byName && (Mic.outputPlaying() || Mic.otherAppUsesMic())
        // Taking notes: only Swoop's own commands and "Swoop, ..." act; the rest of the talk is written down.
        let noting = app.agent.notesOn && !byName
        if !busyAudio, !noting, clauses.count >= 2, Plan.isCompound(phrase, parser: app.agent.parser), byName || clauses.contains(where: HandsFree.soundsLikeRequest) {
            commit(HandsFree.stripConnectors(phrase), addressed: byName)
            return
        }
        for t in clauses {
            if app.agent.parser.parse(t) != nil { commit(t) }
            else if byName || (!noting && (HandsFree.soundsLikeRequest(t) || HandsFree.asksForSkill(t))) { commit(t, modelGuard: !byName, addressed: byName) }
            else if app.agent.noteIfTaking(t) { RunLog.write(["text": String(t.prefix(60)), "source": "handsfree", "outcome": "noted"]) }
            else if t.split(separator: " ").count >= 2 {
                RunLog.write(["text": String(t.prefix(60)), "source": "handsfree", "outcome": "ignored: not a request"])
                // Maybe the where and what for the next request ("In Finder you'll see prescription.png" ... "open that").
                lastIgnored = (t, Date())
            }
        }
    }

    private func segmentEnded() {
        guard active else { return }
        if let p = pauseWork { p.perform() } else { rollover() }
    }

    /// Renew the segment during long silences, well before the recognizer's own limits.
    private func tick() {
        guard active else { CallAudio.shared.stop(); return }
        // On a call with "On calls: everything I say": listen to the meeting app's sound, to tell the caller's voice
        // from yours. Off again when the call ends.
        if let app, app.config.callListening == "everything", Mic.otherAppUsesMic() { CallAudio.shared.watch(Mic.lastMicUsers) }
        else if CallAudio.shared.running { CallAudio.shared.stop() }
        // "Keep Gemma loaded": refresh its hold every 20 minutes while listening, so a quiet hour never unloads it.
        if let app, app.config.keepVision, app.config.screenshots != "never", Date().timeIntervalSince(lastVisionWarm) > 1200 {
            lastVisionWarm = Date()
            Task.detached { _ = await Planner.warmVision(keep: true) }
        }
        if Date().timeIntervalSince(segmentStarted) > 45, Date().timeIntervalSince(lastHeard) > 1.5, pauseWork == nil || pauseWork!.isCancelled {
            rollover()
        }
    }

    /// "open YouTube on Edge search for X": the live words have no commas, but the first part is a whole command and the
    /// next word starts another one, so it is split there and the first part can run at once.
    static func splitRunOn(_ clause: String, parser: InstantParser) -> [String] {
        let strong: Set<String> = ["open", "search", "play", "click", "go", "scroll", "close", "select", "find", "send", "pause", "type",
                                   "show", "switch", "turn", "put", "minimise", "minimize", "maximise", "maximize", "launch"]
        var parts: [String] = []
        var rest = clause
        outer: while true {
            let w = rest.split(separator: " ").map(String.init)
            guard w.count >= 3, !["type", "write"].contains(w[0].lowercased()) else { break }
            for i in 2..<w.count where strong.contains(w[i].lowercased()) {
                let head = w[..<i].joined(separator: " ")
                if parser.parse(head) != nil {
                    parts.append(head)
                    rest = w[i...].joined(separator: " ")
                    continue outer
                }
            }
            break
        }
        parts.append(rest)
        return parts
    }

    /// Leading parts that are not requests (other speech, half words) are dropped.
    static func dropChatter(_ parts: [String], parser: InstantParser) -> [String] {
        var p = parts
        while let f = p.first, parser.parse(f) == nil, !soundsLikeRequest(f) { p.removeFirst() }
        return p
    }

    /// Safe to act on even if a video said it: nothing typed, sent or clicked by name.
    static func safeWhilePlaying(_ c: Command) -> Bool {
        switch c {
        case .media, .windows, .ink, .erase, .eraseOrClear, .folder, .scroll, .setting, .about, .draw, .point, .quit, .calc: return true
        case .open: return true                                // apps, sites, and searches on a site
        case .click(.nth, _, _): return true                   // "the first video", "the second result"
        case .files(let a, _): return a != .search || true
        case .system(let s): return s != "lock" && s != "sleepdisplay"
        case .press(let keys): return keys == ["cmd", "t"] || keys == ["cmd", "w"] || keys == ["cmd", "m"]
        default: return false                                  // type, send, click by name, open-something, model
        }
    }

    /// Commands that carry names or search words, which live recognition often gets wrong.
    static func carriesWords(_ c: Command) -> Bool {
        switch c {
        case .openThing, .type, .setValue, .files: return true
        case .click(.label, _, _), .focus(.label): return true
        case .open(let u): return u.contains("?") || u.contains("search")
        default: return false
        }
    }

    /// "play it" right after a search means the first result, not the play/pause key.
    static func followUp(_ clause: String, after prev: String?) -> String {
        guard let prev, Norm.text(prev).contains("search") else { return clause }
        let k = Norm.text(clause)
        let video = ["play it", "play that", "play this", "play the video", "play the latest one", "play the latest", "watch it", "play the latest video",
                     "play that video", "play the newest one", "start it", "start the video"]
        let result = ["open it", "open that", "open the first one", "click it", "open the first", "click the first one", "go to it"]
        if video.contains(k) { return "play the first video" }
        if result.contains(k) { return Norm.text(prev).contains("youtube") ? "play the first video" : "click the first result" }
        return clause
    }

    /// Said to Swoop by name ("Swoop, play the latest PewDiePie video"): yours even while a video is talking.
    static func addressed(_ text: String) -> Bool {
        let k = Norm.text(text)
        // "Swoop" is often heard as "soup", "swap" or "scoop".
        let names = ["swoop", "soup", "swap", "scoop", "swoope", "swoops", "sup swoop"]
        let leads = ["", "hey ", "ok ", "okay ", "hi ", "yo "]
        return leads.contains { l in names.contains { n in k == l + n || k.hasPrefix(l + n + " ") } }
    }

    private func commit(_ clause: String, modelGuard: Bool = false, addressed: Bool = false) {
        guard let app else { return }
        DebugLog.note("commit", clause)
        var text = HandsFree.stripConnectors(clause)
        // "play it" a moment after a search (even said as its own phrase): the first video or result.
        if let prev = lastCommitted, Date().timeIntervalSince(prev.at) < 20 { text = HandsFree.followUp(text, after: prev.text) }
        guard !text.isEmpty else { return }
        if let li = lastIgnored, Date().timeIntervalSince(li.at) < 25 {
            // "open that" / "open it" right after naming a file ("you'll see prescription.png"): that file.
            let k = Norm.text(text)
            if ["open that", "open it", "open this", "open that file", "open it up", "show that", "show it", "show me that"].contains(k),
               let file = li.text.split(separator: " ").map(String.init).last(where: { w in
                   guard let dot = w.lastIndex(of: ".") else { return false }
                   return InstantParser.fileExtensions.contains(w[w.index(after: dot)...].lowercased().trimmingCharacters(in: .punctuationCharacters))
               }) {
                text = (k.hasPrefix("show") ? "show me " : "open ") + file.trimmingCharacters(in: CharacterSet(charactersIn: ",;:!?\"'"))
            } else if saidBefore == nil {
                saidBefore = li.text
            }
            lastIgnored = nil
        }
        // "search for", "open the", "click on": cut off by a pause, nothing to act on yet.
        let w = Norm.text(text).split(separator: " ").map(String.init)
        let little: Set<String> = ["the", "a", "an", "to", "of", "on", "in", "for", "with", "at", "my", "your", "and", "or", "into", "from"]
        if app.agent.parser.parse(text) == nil, let last = w.last,
           (w.count <= 2 && (HandsFree.unfinishedEndings.contains(last) || (w.count == 1 && HandsFree.requestVerbs.contains(last)))) || little.contains(last) {
            RunLog.write(["text": text, "source": "handsfree", "outcome": "ignored: cut off"])
            return
        }
        // "Open Microsoft" ... "Edge": a company's name is half an app's name. Wait for the rest (the next phrase joins it).
        let vendors: Set<String> = ["microsoft", "google", "adobe", "apple", "visual", "amazon"]
        if let last = w.last, vendors.contains(last), w.count <= 3, ["open", "go", "switch", "launch", "start"].contains(w.first ?? "") {
            RunLog.write(["text": text, "source": "handsfree", "outcome": "waiting: the name was cut off"])
            lastCommitted = (text, Date())
            return
        }
        // The microphone hears everything: sound from the speakers (music, a video) and your own words on a call.
        // Then only "Swoop, ..." runs, plus pause, stop, volume and mute while something plays.
        let byName = addressed || HandsFree.addressed(clause)
        // On a call with "On calls: everything I say": no "Swoop, …" needed, but a phrase said while the other person
        // was talking (it came out of the meeting app and into the mic) is theirs, not yours.
        let callEverything = !byName && app.config.callListening == "everything" && Mic.otherAppUsesMic()
        if callEverything {
            let words = Norm.text(text).split(separator: " ").count
            let share = CallAudio.shared.callerShare(last: max(1.4, Double(words) * 0.36) + 0.4)
            if share > 0.35 {
                DebugLog.note("ignored", "the caller\u{2019}s voice (\(Int(share * 100))% of the phrase): \u{201C}\(text.prefix(60))\u{201D}")
                RunLog.write(["text": String(text.prefix(60)), "source": "handsfree", "outcome": "ignored: the other person on the call was talking"])
                return
            }
            if app.agent.parser.parse(text) == nil, app.agent.noteIfTaking(text) {
                RunLog.write(["text": String(text.prefix(60)), "source": "handsfree", "outcome": "noted (on a call)"])
                return
            }
        }
        if !byName && !callEverything {
            let onCall = Mic.otherAppUsesMic()
            let playing = Mic.outputPlaying()
            if onCall || playing {
                let cmds = app.agent.parser.parse(text) ?? []
                // Loosened (the user's choice): clear, harmless commands still run while a video plays; typing, sending,
                // clicking a button by its name and anything for the model wait for "Swoop, ...". Never on a call.
                let words = Norm.text(text).split(separator: " ").count
                // A plain search (search box, the words, Return) is as harmless as opening a site.
                let isSearch = cmds.count == 3 && { if case .focus(.label("search", .search)) = cmds[0] { return true }; return false }()
                    && { if case .press(["return"]) = cmds[2] { return true }; return false }()
                let clear = !cmds.isEmpty && words <= 12 && (isSearch || cmds.allSatisfy(HandsFree.safeWhilePlaying))
                if onCall || !clear {
                    // Taking notes in a meeting: what you say goes into the note instead.
                    if cmds.isEmpty, app.agent.noteIfTaking(text) {
                        RunLog.write(["text": String(text.prefix(60)), "source": "handsfree", "outcome": "noted (on a call)"])
                        return
                    }
                    // A Swoop command said on a call: say why nothing happened, quietly and not too often.
                    if !cmds.isEmpty, Date().timeIntervalSince(lastCallHint) > 20 {
                        lastCallHint = Date()
                        app.overlay.message(onCall ? "On a call: say \u{201C}Swoop, \u{2026}\u{201D} first" : "Sound is playing: say \u{201C}Swoop, \u{2026}\u{201D} first",
                                            detail: "\u{201C}Swoop, \(text.prefix(40))\u{201D}", style: .info, hold: 3)
                    }
                    RunLog.write(["text": String(text.prefix(60)), "source": "handsfree",
                                  "outcome": onCall ? "ignored: \(Mic.lastMicUsers.joined(separator: ", ")) is using the microphone (a call?); say \u{201C}Swoop, \u{2026}\u{201D}"
                                                    : "ignored: sound is playing through the speakers; say \u{201C}Swoop, \u{2026}\u{201D}"])
                    return
                }
            }
        }
        if app.agent.parser.parse(text) == nil && !byName {
            // Free text goes to a model that can type and click. A video or call playing through the speakers talks
            // too, so then only Swoop's own commands run; and a long rambling phrase is conversation, not a request.
            let words = Norm.text(text).split(separator: " ").count
            let why: String? = !callEverything && Mic.outputPlaying() && !Speaker.shared.isSpeaking ? "ignored: sound is playing through the speakers; say \u{201C}Swoop, \u{2026}\u{201D} for anything else"
                : (words > 34 ? "ignored: too long to be a request" : nil)
            if let why {
                if app.agent.noteIfTaking(text) { RunLog.write(["text": String(text.prefix(60)), "source": "handsfree", "outcome": "noted"]); return }
                RunLog.write(["text": String(text.prefix(60)), "source": "handsfree", "outcome": why])
                return
            }
        }
        commits.append((text, Date()))
        lastCommitted = (text, Date())
        // Only the first part of a sentence is checked against what was on screen when it was said: later parts follow
        // the screen the earlier ones made.
        let chained = lastCommitted.map { Date().timeIntervalSince($0.at) < 15 } ?? false
        let ctx = segmentCommits == 0 && !chained ? app.agent.targetPID().map { AX.context(pid: $0) } : nil
        segmentCommits += 1
        var note = modelGuard ? HandsFree.guardNote : nil
        if let said = saidBefore {
            note = [note, "Said just before this request (it may say where or what): \u{201C}\(said.prefix(240))\u{201D}"].compactMap { $0 }.joined(separator: "\n")
            saidBefore = nil
        }
        app.agent.enqueue(text, source: "handsfree", note: note, expectedContext: ctx)
    }

    /// Commands that cannot become something else if the user keeps talking.
    private func safeEarly(_ cmds: [Command], clause: String) -> Bool {
        guard let app else { return false }
        for c in cmds {
            switch c {
            case .press, .media, .choose, .windows:
                continue
            case .scroll:
                // "scroll" alone might still become "scroll up".
                let w = Set(Norm.text(clause).split(separator: " ").map(String.init))
                if w.contains("up") || w.contains("down") || w.contains("left") || w.contains("right") { continue }
                return false
            case .open(let name):
                // "open safari" is complete; "open visual" might still become "Visual Studio Code".
                if Norm.text(clause).hasSuffix(Norm.text(name)) { continue }
                return false
            case .click(.label(let q, _), _, _), .point(.label(let q, _), _):
                if app.agent.exactlyOneControl(named: q) { continue }
                return false
            default:
                return false
            }
        }
        return true
    }

    static let requestVerbs: Set<String> = [
        "discard", "dismiss", "exit", "kill", "hit", "push", "enter", "google", "jump", "focus", "navigate", "visit", "browse",
        "maximise", "minimise", "snooze", "respond", "answer", "submit", "confirm", "approve", "reject", "deny", "allow", "block",
        "unblock", "follow", "unfollow", "subscribe", "unsubscribe", "lock", "unlock", "sort", "filter", "collapse", "expand",
        "split", "arrange", "tile", "snap", "place", "center", "centre", "lower", "raise", "increase", "decrease", "skip", "next",
        "previous", "back", "repeat", "shuffle", "bookmark", "favorite", "favourite", "remind", "record", "capture", "screenshot",
        "post", "tweet", "publish", "trash", "erase", "drop", "replace", "fix", "correct", "ask", "ping", "dm", "dial", "leave",
        "end", "hang", "view", "preview", "watch", "listen", "locate", "fetch", "grab", "pull", "deselect", "unmark", "scrap",
        "cancel", "double",
        "open", "close", "click", "tap", "press", "type", "write", "send", "reply", "search", "find", "look", "show", "go", "scroll",
        "select", "choose", "pick", "draw", "make", "create", "add", "remove", "delete", "move", "drag", "copy", "paste", "cut", "undo",
        "redo", "save", "rename", "set", "turn", "change", "play", "pause", "stop", "start", "call", "email", "text", "message", "book",
        "schedule", "join", "mute", "unmute", "zoom", "switch", "put", "insert", "fill", "check", "uncheck", "toggle", "enable", "disable",
        "help", "tell", "read", "summarize", "summarise", "explain", "translate", "format", "share", "upload", "download", "attach", "sign",
        "log", "refresh", "reload", "minimize", "maximize", "hide", "quit", "launch", "run", "edit", "highlight", "bold", "underline",
        "align", "resize", "crop", "rotate", "duplicate", "export", "import", "print", "mark", "archive", "flag", "forward", "accept",
        "decline", "invite", "assign", "comment", "react", "like", "pin", "unpin", "star", "give", "get", "take", "bring", "use", "apply",
        "clear", "empty", "reset", "update", "install", "connect", "draft", "compose", "new", "swoop", "please", "can", "could", "would"]
    static let questionStarts: Set<String> = ["what", "whats", "where", "wheres", "how", "why", "who", "when", "which", "is", "are",
                                              "do", "does", "did", "should", "i"]

    /// Hands-free hears everything: only speech that sounds like a request or a question goes to the model.
    static func soundsLikeRequest(_ text: String) -> Bool {
        var w = Norm.text(text).split(separator: " ").map(String.init)
        // "okay now discard it", "can you please open mail", "I want to delete the draft": the request is after the filler.
        var polite = false
        var changed = true
        while changed, !w.isEmpty {
            changed = false
            for lead in leadIns {
                let lw = lead.split(separator: " ").map(String.init)
                if w.count > lw.count, Array(w.prefix(lw.count)) == lw {
                    w.removeFirst(lw.count); changed = true
                    if politeLeadIns.contains(lead) { polite = true }
                }
            }
        }
        guard let first = w.first else { return false }
        if requestVerbs.contains(first) { return polite || w.count >= 2 || first == "discard" }
        if questionStarts.contains(first) { return w.count >= 3 }
        return false
    }

    /// Words people put before a request. The polite ones make even a one-word request count ("please discard").
    static let politeLeadIns: Set<String> = ["can you", "could you", "would you", "will you", "please", "swoop", "hey swoop",
                                             "i want to", "i want you to", "i need to", "i need you to", "i would like to", "id like to",
                                             "id like you to", "go ahead and", "lets", "let us"]
    static let leadIns: [String] = ["okay", "ok", "alright", "all right", "now", "so", "and", "then", "also", "next", "just", "hey",
                                    "um", "uh", "yeah", "yes", "great", "cool", "actually"] + politeLeadIns.sorted { $0.count > $1.count }

    static func stripConnectors(_ s: String) -> String {
        var t = InstantParser.clean(s)
        var changed = true
        while changed {
            changed = false
            for tail in [" and then", " then", " and", " also", " um", " uh"] {
                if let r = Norm.drop(suffix: tail, from: t) { t = Norm.trim(r); changed = true }
            }
            for head in ["um ", "uh ", "so ", "okay so ", "and "] {
                if let r = Norm.drop(prefix: head, from: t) { t = Norm.trim(r); changed = true }
            }
        }
        return t
    }
}
