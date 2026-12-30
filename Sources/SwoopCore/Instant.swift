import Foundation

/// The no-model path: a small English grammar that turns most everyday requests into commands
/// in microseconds. Targets stay as labels; the Accessibility tree resolves them at run time.
/// Anything outside the grammar returns nil and goes to the model.
public final class InstantParser {
    /// Returns the canonical app name when a phrase names an installed or running app.
    public var resolveApp: (String) -> String? = { _ in nil }
    /// The app in front (Calculator takes the rest of a sum and "clear everything").
    public var frontApp: () -> String = { "" }
    var lastScroll: (dir: ScrollDir, lines: Int, at: Double)?
    public static let repeatWindow = 15.0

    public init() {}

    static let politePrefixes = ["please ", "can you ", "could you ", "would you ", "will you ", "hey swoop ", "swoop ", "soup ", "hey soup ",
                                 "ok ", "okay ", "now ", "just ", "and ", "i want to ", "i'd like to ", "let's ", "lets ",
                                 // Spoken lead-ins: "then play youtube on the right", "you actually search for ...".
                                 "then ", "and then ", "also ", "after that ", "actually ", "you should ", "you can ",
                                 "you need to ", "you have to ", "you actually ", "you ", "i need you to ", "i want you to "]
    static let politeSuffixes = [" please", " for me"]
    static let questionWords: Set<String> = ["what", "whats", "how", "why", "where", "who", "when", "which", "is", "are", "does", "do", "should", "explain", "tell", "summarize", "summarise", "describe"]

    static let shortcuts: [String: [String]] = [
        "new tab": ["cmd", "t"], "open a new tab": ["cmd", "t"], "open new tab": ["cmd", "t"],
        "close tab": ["cmd", "w"], "close this tab": ["cmd", "w"], "close the tab": ["cmd", "w"], "close": ["cmd", "w"],
        "close window": ["cmd", "w"], "close this window": ["cmd", "w"],
        "new window": ["cmd", "n"], "next tab": ["ctrl", "tab"],
        "previous tab": ["ctrl", "shift", "tab"], "prev tab": ["ctrl", "shift", "tab"], "last tab": ["ctrl", "shift", "tab"],
        "go back": ["cmd", "["], "back": ["cmd", "["], "go forward": ["cmd", "]"], "forward": ["cmd", "]"],
        "reload": ["cmd", "r"], "refresh": ["cmd", "r"], "reload page": ["cmd", "r"], "refresh page": ["cmd", "r"],
        "reload the page": ["cmd", "r"], "refresh the page": ["cmd", "r"],
        "zoom in": ["cmd", "="], "zoom out": ["cmd", "-"], "actual size": ["cmd", "0"], "reset zoom": ["cmd", "0"],
        "undo": ["cmd", "z"], "undo that": ["cmd", "z"], "redo": ["shift", "cmd", "z"],
        "copy": ["cmd", "c"], "copy that": ["cmd", "c"], "copy it": ["cmd", "c"],
        "paste": ["cmd", "v"], "paste it": ["cmd", "v"], "paste that": ["cmd", "v"], "cut": ["cmd", "x"],
        "select all": ["cmd", "a"], "save": ["cmd", "s"], "save it": ["cmd", "s"], "save file": ["cmd", "s"],
        "find": ["cmd", "f"], "find on page": ["cmd", "f"], "open find": ["cmd", "f"],
        "address bar": ["cmd", "l"], "go to address bar": ["cmd", "l"], "focus address bar": ["cmd", "l"],
        "go to the address bar": ["cmd", "l"], "url bar": ["cmd", "l"],
        "reopen tab": ["shift", "cmd", "t"], "reopen closed tab": ["shift", "cmd", "t"], "reopen last tab": ["shift", "cmd", "t"],
        "full screen": ["ctrl", "cmd", "f"], "fullscreen": ["ctrl", "cmd", "f"], "exit full screen": ["ctrl", "cmd", "f"],
        "minimize": ["cmd", "m"], "minimise": ["cmd", "m"], "hide": ["cmd", "h"], "hide this": ["cmd", "h"],
        "quit": ["cmd", "q"], "quit app": ["cmd", "q"], "quit this app": ["cmd", "q"],
        "enter": ["return"], "hit enter": ["return"], "press enter": ["return"], "return": ["return"],
        "escape": ["escape"], "page up": ["pageup"], "page down": ["pagedown"],
        "scroll to top": ["cmd", "up"], "scroll to the top": ["cmd", "up"], "go to top": ["cmd", "up"], "top": ["cmd", "up"],
        "scroll to bottom": ["cmd", "down"], "scroll to the bottom": ["cmd", "down"], "go to bottom": ["cmd", "down"], "bottom": ["cmd", "down"],
        "settings": ["cmd", ","], "preferences": ["cmd", ","], "open settings for this app": ["cmd", ","],
        "new": ["cmd", "n"], "new document": ["cmd", "n"], "new file": ["cmd", "n"], "new note": ["cmd", "n"],
        "bold": ["cmd", "b"], "italic": ["cmd", "i"], "underline": ["cmd", "u"], "print": ["cmd", "p"],
    ]

    public static let newMessagePhrases: Set<String> = {
        var s: Set<String> = ["compose", "compose email", "compose mail", "compose message", "new email", "new mail", "new message",
                              "new e mail", "new draft"]
        for verb in ["type", "write", "compose", "start", "create", "draft", "open", "make", "begin"] {
            for obj in ["a new email", "new email", "an email", "a new mail", "new mail", "a mail", "a new message", "new message",
                        "a message", "a new e mail", "an e mail", "a draft", "a new draft", "email", "mail"] {
                // "open mail" is the Mail app, "open email" an email in the list: only writing verbs take a bare noun.
                if ["email", "mail"].contains(obj), !["write", "compose", "draft", "type"].contains(verb) { continue }
                s.insert(verb + " " + obj)
            }
        }
        return s
    }()
    public static let discardPhrases: Set<String> = {
        var s: Set<String> = ["discard", "discard it", "discard this", "discard that", "discard changes", "discard draft",
                              "throw it away", "scrap it", "scrap this"]
        // "delete this email" usually means a received one, so only the words that clearly mean a draft go here.
        let draftOnly: Set<String> = ["delete", "trash"]
        for verb in ["discard", "scrap", "cancel", "throw away", "get rid of", "delete", "trash"] {
            for det in ["the", "this", "that", "an", "a", "my"] {
                for obj in ["email", "mail", "e mail", "draft", "message", "reply", "new email", "new message", "email draft"]
                where !draftOnly.contains(verb) || obj.hasSuffix("draft") {
                    s.insert("\(verb) \(det) \(obj)")
                }
            }
        }
        for obj in ["email", "mail", "draft", "message", "reply"] { s.insert("discard \(obj)") }
        s.insert("delete draft")
        return s
    }()

    static let verbs: Set<String> = ["open", "click", "tap", "press", "hit", "type", "write", "search", "scroll", "go", "close", "discard",
                                     "select", "find", "new", "switch", "focus", "enter", "zoom", "reload", "refresh", "copy",
                                     "paste", "undo", "save", "launch", "look", "double", "right", "choose", "pick", "check",
                                     "uncheck", "toggle", "google", "quit", "minimize", "jump", "show", "bring",
                                     // Not instant verbs, but they start a new clause, so the request goes to the model.
                                     "turn", "set", "make", "change", "send", "reply", "delete", "move", "put", "add",
                                     "remove", "create", "fill", "read", "tell", "write", "email", "message", "book",
                                     "circle", "underline", "erase", "highlight", "lock", "take", "play", "pause", "use"]

    // MARK: - Memory and recap

    static let memoryListPhrases: Set<String> = [
        "what do you remember", "what do you know about me", "what have you remembered", "show your memory", "show me your memory",
        "what is in your memory", "whats in your memory", "show me what you remember", "what did i ask you to remember", "list your memory",
    ]
    static let memoryResetPhrases: Set<String> = [
        "forget everything", "reset your memory", "clear your memory", "erase your memory", "wipe your memory", "delete your memory",
        "reset memory", "clear memory", "forget everything you know", "forget all of it",
    ]
    static let recapPhrases: Set<String> = [
        "what did you do", "what did you just do", "what have you done", "what did you do there", "what did you just do there",
        "what was that", "recap", "what happened",
    ]

    /// "remember that my manager is Priya", "what do you remember", "forget about Priya", "forget everything",
    /// "what did you do". The note keeps the words as said.
    static func memoryCommand(_ s: String) -> [Command]? {
        let key = Norm.text(s)
        if memoryListPhrases.contains(key) { return [.memory("list", "")] }
        if memoryResetPhrases.contains(key) { return [.memory("reset", "")] }
        if recapPhrases.contains(key) { return [.recap] }
        let raw = s.trimmingCharacters(in: .whitespacesAndNewlines)
        func drop(_ prefixes: [String]) -> String? {
            for p in prefixes where raw.lowercased().hasPrefix(p) {
                let rest = String(raw.dropFirst(p.count)).trimmingCharacters(in: CharacterSet(charactersIn: " ,.:").union(.whitespaces))
                if !rest.isEmpty { return rest }
            }
            return nil
        }
        if let rest = drop(["please remember that ", "please remember ", "remember that ", "remember this: ", "remember ", "keep in mind that ", "keep in mind "]) {
            return [.memory("add", rest)]
        }
        if let rest = drop(["forget that ", "forget about ", "forget "]) { return [.memory("forget", rest)] }
        return nil
    }

    // MARK: - Entry

    public func parse(_ raw: String, now: Double = ProcessInfo.processInfo.systemUptime) -> [Command]? {
        let s = InstantParser.clean(raw)
        if s.isEmpty { return nil }
        if let pointing = InstantParser.pointing(s) { return pointing }
        if let topic = InstantParser.aboutPhrases[Norm.text(s)] { return [.about(topic)] }
        if let m = InstantParser.memoryCommand(s) { return m }
        if let w = InstantParser.notes(s) ?? InstantParser.stickies(s) ?? InstantParser.screenShare(s) { return w }
        if let h = InstantParser.hoverCommand(s) { return h }
        let figmaFront = frontApp().lowercased().contains("figma")
        if resolveApp("figma") != nil || figmaFront, let f = InstantParser.figmaNew(s, figmaFront: figmaFront) { return f }
        if figmaFront, let f = InstantParser.figjam(s) { return f }
        // "you'll see FigJam on the right, click on it": click it.
        if let thing = InstantParser.seeThenClick(s) { return parse("click " + thing) }
        // "play the first song" (or "video", as people say) with Spotify in front: the first song on the page.
        if frontApp() == "Spotify", ["play the first song", "play the first one", "play the first video", "play the first track",
                                     "play the first result", "play the top result", "play the first", "play it", "play that"].contains(Norm.text(s)) {
            return [.playSong("")]
        }
        if let c = InstantParser.finderChores(s) ?? InstantParser.shortcutRun(s) ?? InstantParser.askAssistant(s)
            ?? InstantParser.paceSetting(s) ?? InstantParser.watchFor(s) { return c }
        // A sum ("how much is 10 into 2", "10 x 2 in calculator"; in Calculator also "into two equals", "clear").
        if let sum = Arith.parse(s, calculatorFront: frontApp() == "Calculator") {
            return (sum.inCalculator && frontApp() != "Calculator" ? [.open("Calculator")] : []) + [.calc(sum.keys, sum.display)]
        }
        let first = s.split(separator: " ").first.map { Norm.text(String($0)) } ?? ""
        if InstantParser.questionWords.contains(first) { return nil }
        var out: [Command] = []
        for clause in InstantParser.clauses(s) {
            guard let cmds = parseClause(clause, now: now) else { return nil }
            out += cmds
        }
        return out.isEmpty ? nil : out
    }

    /// What to search Spotify for: "the song Starboy on Spotify" is "Starboy"; "something by Drake" is "Drake".
    public static func songQuery(_ raw: String) -> String {
        var s = Norm.trim(raw)
        for tail in [" on spotify", " in spotify", " from spotify", " on the spotify app", " for me", " please"] {
            if let r = Norm.drop(suffix: tail, from: s) { s = Norm.trim(r) }
        }
        for lead in ["the song called ", "a song called ", "the track called ", "the song ", "a song ", "song ", "the track ", "track ",
                     "something by ", "some songs by ", "some ", "music by ", "a track by ", "a song by ", "songs by "] {
            if let r = Norm.drop(prefix: lead, from: s) { s = Norm.trim(r); break }
        }
        return s.trimmingCharacters(in: CharacterSet(charactersIn: "\"\u{201C}\u{201D}"))
    }

    public static func clean(_ raw: String) -> String {
        var s = Norm.trim(raw)
        // "FigJam", as speech hears it.
        for (heard, meant) in [("fig jam", "FigJam"), ("Fig Jam", "FigJam"), ("Fig jam", "FigJam"), ("big jam", "FigJam"), ("fit jam", "FigJam"),
                               ("figure jam", "FigJam"), ("new exam file", "new FigJam file"), ("new fake file", "new FigJam file"),
                               ("new fig file", "new FigJam file"), ("new exam board", "new FigJam board"), ("new fake board", "new FigJam board")] {
            s = s.replacingOccurrences(of: heard, with: meant, options: .caseInsensitive)
        }
        // "Draw" heard as "join", "Joe", "jaw" or "John" before a shape ("Join arrow on the search box").
        for slip in ["join ", "joe ", "jaw ", "john ", "dro ", "drew "] {
            if let rest = Norm.drop(prefix: slip, from: s) {
                let next = Norm.text(rest).split(separator: " ").map(String.init)
                let shape = next.first(where: { !["a", "an", "the"].contains($0) }) ?? ""
                if ["arrow", "circle", "rectangle", "box", "line", "frame", "square", "ellipse"].contains(shape) { s = "draw " + rest; break }
            }
        }
        // "Pause the video Pause the video": a phrase heard twice is one request.
        let w = s.split(separator: " ")
        if w.count >= 2, w.count % 2 == 0, Norm.text(w[..<(w.count / 2)].joined(separator: " ")) == Norm.text(w[(w.count / 2)...].joined(separator: " ")) {
            s = w[..<(w.count / 2)].joined(separator: " ")
        }
        while let last = s.last, ".!?,;:".contains(last) { s.removeLast(); s = Norm.trim(s) }
        var changed = true
        while changed {
            changed = false
            for p in politePrefixes { if let r = Norm.drop(prefix: p, from: s) { s = Norm.trim(r); changed = true } }
            for p in politeSuffixes { if let r = Norm.drop(suffix: p, from: s) { s = Norm.trim(r); changed = true } }
            if let f = s.first, ",".contains(f) { s.removeFirst(); s = Norm.trim(s); changed = true }
        }
        // A stray word or two before the request ("Perfect, can you open up calculator please"): start at "can you".
        // A place said first ("On the left Edge, can you close the first three tabs"): the place goes to the end.
        let lower = s.lowercased()
        for m in [" can you ", " could you ", " would you ", " will you ", " please "] {
            if let r = lower.range(of: m) {
                let beforeText = String(lower[..<r.lowerBound]).trimmingCharacters(in: CharacterSet(charactersIn: " ,"))
                let before = beforeText.split(separator: " ").count
                let after = String(s[r.upperBound...])
                if after.split(separator: " ").count >= 2 {
                    if ["on the left", "on the right", "in the left", "in the right"].contains(where: beforeText.hasPrefix), before <= 6 {
                        s = Norm.trim(after) + " " + beforeText; break
                    }
                    if before <= 2 { s = Norm.trim(after); break }
                }
            }
        }
        // "open up Calculator" means open it.
        if let r = Norm.drop(prefix: "open up ", from: s) { s = "open " + Norm.trim(r) }
        return s
    }

    /// "open safari, then new tab and search for cats" -> three clauses. "and" splits only before a verb.
    public static func clauses(_ s: String) -> [String] {
        // "type hello and send it": the send is its own command even inside a type clause.
        for tail in [", and send it", " and send it", " then send it", " and send", " then send", " and hit send", " and hit enter",
                     " and press enter", " and press return", " and send the message", " and send the email"] {
            if let head = Norm.drop(suffix: tail, from: s), !Norm.trim(head).isEmpty {
                return clauses(Norm.trim(head)) + ["send it"]
            }
        }
        var parts = [s]
        for sep in [", and then ", " and then ", ", then ", " then ", "; ", ". "] {
            parts = parts.flatMap { p -> [String] in
                p.components(separatedBy: sep).map(Norm.trim).filter { !$0.isEmpty }
            }
        }
        // Split on " and " / ", " only when the next word is a command verb and we are not inside a type clause.
        var out: [String] = []
        for p in parts {
            var rest = p
            var pieces: [String] = []
            while true {
                let lower = rest.lowercased()
                if lower.hasPrefix("type ") || lower.hasPrefix("write ") { break }
                var cut: Range<String.Index>?
                for sep in [" and ", ", "] {
                    var searchStart = rest.startIndex
                    while let r = rest.range(of: sep, options: .caseInsensitive, range: searchStart..<rest.endIndex) {
                        let next = rest[r.upperBound...].split(separator: " ").first.map { $0.lowercased() } ?? ""
                        if verbs.contains(next) { if cut == nil || r.lowerBound < cut!.lowerBound { cut = r }; break }
                        searchStart = r.upperBound
                    }
                }
                guard let c = cut else { break }
                pieces.append(Norm.trim(String(rest[..<c.lowerBound])))
                rest = Norm.trim(String(rest[c.upperBound...]))
            }
            pieces.append(rest)
            out += pieces.filter { !$0.isEmpty }
        }
        return out
    }

    // MARK: - Clauses

    func parseClause(_ clause: String, now: Double) -> [Command]? {
        let c = InstantParser.clean(clause)
        let lower = c.lowercased()
        let key = Norm.text(c)

        if let n = InstantParser.choice(key) { return [.choose(n)] }
        // Everyday requests that used to reach the model or misfire: clearing text, the thing under the pointer,
        // tabs and windows, folders, Swoop's own voice.
        if let e = everyday(c) { return e }
        // Drawing on the screen, files and Mac settings, before shortcuts ("find", "settings") and shapes ("draw a circle").
        if let ink = InstantParser.inking(c) { return ink }
        if let sys = InstantParser.systemCommand(c) { return sys }
        if let files = InstantParser.filing(c) { return files }
        if let chord = InstantParser.shortcuts[key] { return [.press(chord)] }
        // "type a new email", "compose a message": a blank draft is one shortcut, no model needed.
        if InstantParser.newMessagePhrases.contains(key) { return [.press(["cmd", "n"])] }
        // "discard this email", "delete the draft": the composer's Discard button.
        if InstantParser.discardPhrases.contains(key) { return [.click(.label("discard", .button), count: 1, right: false)] }
        if let m = InstantParser.media(key) { return [m] }
        // "close apple music", "quit spotify": quit that app.
        for v in ["quit ", "close ", "exit ", "kill "] {
            if let rest = Norm.drop(prefix: v, from: key), !rest.isEmpty, !["tab", "this tab", "the tab", "window", "this window", "it", "this"].contains(rest),
               let app = resolveApp(InstantParser.stripArticles(rest)) { return [.quit(app)] }
        }
        // "play the first", "play the second one" (often cut off before "video"): that video, never a Spotify search.
        if let rest = Norm.drop(prefix: "play ", from: c) {
            let r = Norm.text(rest).replacingOccurrences(of: " one", with: "")
            if let n = InstantParser.ordinals[r.replacingOccurrences(of: "the ", with: "")] {
                return [.click(.nth("\u{1}video", .link, n), count: 1, right: false)]
            }
        }
        // "play the first video", "play the second song": the nth one on screen.
        if let rest = Norm.drop(prefix: "play ", from: c), InstantParser.ordinal(rest).1 != nil, let cmds = click(rest, count: 1, right: false),
           case .click(.nth(let tag, _, _), _, _)? = cmds.first, tag.isEmpty || tag.hasPrefix("\u{1}") { return cmds }
        // "play the latest PewDiePie video", "play MrBeast on YouTube": a video, so YouTube, then the first one.
        if let rest = Norm.drop(prefix: "play ", from: c) {
            let k = Norm.text(rest)
            let words = k.split(separator: " ").map(String.init)
            // "play that video" is the one on screen, not a search for "that video".
            let subject = words.filter { !["the", "a", "that", "this", "it", "video", "videos", "one", "on", "youtube", "from"].contains($0) }
            if (words.contains("video") || words.contains("videos") || k.hasSuffix(" on youtube") || k.hasSuffix(" from youtube")) && !subject.isEmpty,
               let search = parse("search for " + rest + (k.contains("youtube") ? "" : " on youtube")), case .open? = search.first {
                return search + [.click(.nth("\u{1}video", .link, 1), count: 1, right: false)]
            }
        }
        // "play we feel it (on spotify)", "play the song Starboy": Spotify's search, then that song's own Play button.
        if let rest = Norm.drop(prefix: "play ", from: c), !["music", "pause", "it", "this", "that", "the music", "something"].contains(Norm.text(rest)),
           !Norm.text(rest).split(separator: " ").contains(where: { $0 == "left" || $0 == "right" }) {
            let song = InstantParser.songQuery(rest)
            if !song.isEmpty, song.split(separator: " ").count <= 10, resolveApp("spotify") != nil { return [.playSong(song)] }
        }
        if let w = windowLayout(key) { return [.windows(w)] }
        let numeric = InstantParser.digits(key)
        // "hundred by hundred rectangle": a size and a shape alone mean draw it.
        let nw = numeric.split(separator: " ").map(String.init)
        if nw.count <= 7, let last = nw.last, let s = InstantParser.shapes[last], let size = InstantParser.size(numeric),
           !nw.contains(where: { ["where", "is", "which", "what"].contains($0) }) {
            return [.draw("\(s) \(size.0)x\(size.1)")]
        }
        if let shape = InstantParser.shape(numeric) {
            // "draw a 100x100 frame", "a hundred by hundred rectangle", "a 80 pixel circle": the size goes with the shape.
            if let size = InstantParser.size(numeric) { return [.draw("\(shape) \(size.0)x\(size.1)")] }
            return [.draw(shape)]
        }
        if InstantParser.sendPhrases.contains(key) { return [.click(.label("send", .button), count: 1, right: false)] }
        if let cmds = scroll(key, now: now) { return cmds }

        // press / hit + chord, else a click on a label ("press send").
        for v in ["press ", "hit ", "push "] {
            if let rest = Norm.drop(prefix: v, from: c) {
                if let chord = Keys.parse(rest) { return [.press(chord)] }
                return click(rest, count: 1, right: false)
            }
        }

        // type / write / enter <text> [into <field>]
        for v in ["type in ", "type ", "write ", "enter ", "input ", "dictate "] {
            if let rest = Norm.drop(prefix: v, from: c) { return type(rest) }
        }

        if let cmds = search(c, lower: lower) { return cmds }

        // Clicks.
        let clickVerbs: [(String, Int, Bool)] = [
            ("double click on ", 2, false), ("double-click on ", 2, false), ("double click ", 2, false), ("double-click ", 2, false),
            ("right click on ", 1, true), ("right-click on ", 1, true), ("right click ", 1, true), ("right-click ", 1, true),
            ("click on ", 1, false), ("click ", 1, false), ("tap on ", 1, false), ("tap ", 1, false),
            ("select ", 1, false), ("choose ", 1, false), ("pick ", 1, false),
            ("check ", 1, false), ("uncheck ", 1, false), ("toggle ", 1, false),
        ]
        for (v, n, right) in clickVerbs {
            if let rest = Norm.drop(prefix: v, from: c) {
                if v.hasPrefix("select ") || v.hasPrefix("choose ") {
                    // "select the name field" focuses; "select all" is a shortcut handled above.
                    if let (q, hint) = InstantParser.target(rest), hint == .field || hint == .search {
                        return [.focus(.label(q, hint))]
                    }
                }
                if v.hasPrefix("check") || v.hasPrefix("uncheck") || v.hasPrefix("toggle") {
                    guard let (q, _) = InstantParser.target(rest) else { return nil }
                    return [.click(.label(q, .checkbox), count: 1, right: false)]
                }
                return click(rest, count: n, right: right)
            }
        }
        if ["click", "click here", "click it", "click there", "tap"].contains(key) { return [.click(.pointer, count: 1, right: false)] }
        if ["double click", "double click here", "double click it"].contains(key) { return [.click(.pointer, count: 2, right: false)] }
        if ["right click", "right click here", "right click it"].contains(key) { return [.click(.pointer, count: 1, right: true)] }

        // Focus a field.
        for v in ["go to the ", "go to ", "focus on the ", "focus on ", "focus the ", "focus ", "jump to ", "move to "] {
            if let rest = Norm.drop(prefix: v, from: c) {
                if let (q, hint) = InstantParser.target(rest), hint == .field || hint == .search { return [.focus(.label(q, hint))] }
                if let url = InstantParser.url(rest) { return [.open(url)] }
                if let app = resolveApp(rest) { return [.open(app)] }
                if v.hasPrefix("focus"), let (q, hint) = InstantParser.target(rest), !q.hasPrefix("\u{0}") { return [.focus(.label(q, hint))] }
                return nil
            }
        }

        // Open an app, a site, or (inside the app) a named tab or item.
        for v in ["open up ", "open ", "launch ", "start ", "switch to ", "bring up ", "show me ", "show "] {
            if let rest = Norm.drop(prefix: v, from: c) {
                // "open YouTube on Microsoft Edge": that browser, then the site in it.
                for sep in [" on ", " in ", " using ", " with "] {
                    if let r = rest.range(of: sep, options: [.caseInsensitive, .backwards]) {
                        let site = Norm.text(InstantParser.stripArticles(String(rest[..<r.lowerBound])))
                        var tail = InstantParser.stripArticles(String(rest[r.upperBound...]))
                        // "on Microsoft" (the rest cut off) or "on Google": the browser whose name starts that way.
                        let t = Norm.text(tail)
                        if let full = ["microsoft edge", "google chrome", "mozilla firefox", "brave browser"].first(where: { $0.hasPrefix(t + " ") }) { tail = full }
                        if let br = resolveApp(tail), Sites.isBrowser(br), let u = Sites.known[site] ?? InstantParser.url(site) {
                            return [.open(br), .open(u)]
                        }
                    }
                }
                if let url = InstantParser.url(rest) { return [.open(url)] }
                let name = InstantParser.stripArticles(rest)
                if let app = resolveApp(name) { return [.open(app)] }
                // A well-known site by name ("open youtube", "open groq") when no app has that name.
                if v.hasPrefix("open"), let site = Sites.known[Norm.text(name)] { return [.open(site)] }
                if v == "switch to " || v == "launch " || v == "start " { return nil }
                // "open the first link" is a click on the first link; "open Brock" (nothing by that name) is decided at run time.
                if InstantParser.ordinal(rest).1 != nil { return click(rest, count: 1, right: false) }
                if let (q, hint) = InstantParser.target(rest) {
                    return hint == .any ? [.openThing(q)] : [.click(.label(q, hint), count: 1, right: false)]
                }
                return nil
            }
        }
        return nil
    }

    /// "where is the export button", "show me where settings is", "point to Send": Guide, no action.
    static func pointing(_ s: String) -> [Command]? {
        var rest: String?
        for v in ["show me where the ", "show me where ", "where is the ", "where is ", "where's the ", "where's ", "wheres the ",
                  "wheres ", "where are the ", "where are ", "point to the ", "point to ", "point at the ", "point at ",
                  "highlight the ", "highlight ", "which one is ", "where do i find the ", "where do i find ", "where can i find the ",
                  "where can i find "] {
            if let r = Norm.drop(prefix: v, from: s) { rest = r; break }
        }
        guard var r = rest.map(Norm.trim), !r.isEmpty else { return nil }
        for tail in [" is", " are", " located", " on this page", " on the screen", " on screen", " here"] {
            if let t = Norm.drop(suffix: tail, from: r) { r = Norm.trim(t) }
        }
        guard let (q, hint) = target(r), !q.hasPrefix("\u{0}"), q.split(separator: " ").count <= 5 else { return nil }
        return [.point(.label(q, hint), nil)]
    }

    static let shapes: [String: String] = ["rectangle": "rectangle", "box": "rectangle", "square": "square", "circle": "circle",
                                           "ellipse": "ellipse", "oval": "ellipse", "line": "line", "arrow": "arrow", "frame": "frame"]

    /// Spoken numbers as digits: "a hundred by two hundred and fifty" -> "100 by 250".
    public static func digits(_ key: String) -> String {
        let ones: [String: Int] = ["zero": 0, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9,
                                   "ten": 10, "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16,
                                   "seventeen": 17, "eighteen": 18, "nineteen": 19]
        let tens: [String: Int] = ["twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90]
        let w = key.split(separator: " ").map(String.init)
        var out: [String] = []
        var i = 0
        while i < w.count {
            var n: Int?
            var j = i
            var cur = 0
            var any = false
            // "a hundred", "one hundred and fifty", "two fifty" (two hundred fifty), "seventy five"
            if w[j] == "a", j + 1 < w.count, ["hundred", "thousand"].contains(w[j + 1]) { cur = 1; j += 1; any = true }
            while j < w.count {
                let t = w[j]
                if let v = ones[t] { cur += v; any = true; j += 1 }
                else if let v = tens[t] { cur += v; any = true; j += 1 }
                else if t == "hundred" { cur = max(cur, 1) * 100; any = true; j += 1 }      // "by hundred": a hundred
                else if t == "thousand" { cur = max(cur, 1) * 1000; any = true; j += 1 }
                else if t == "and", any, j + 1 < w.count, ones[w[j + 1]] != nil || tens[w[j + 1]] != nil { j += 1 }
                else { break }
            }
            if any, j > i { n = cur }
            if let n { out.append(String(n)); i = j } else { out.append(w[i]); i += 1 }
        }
        return out.joined(separator: " ")
    }

    /// "100x100", "200 by 120", "300 x 50", "80 pixel" (one number: a square size).
    public static func size(_ key: String) -> (Int, Int)? {
        if let m = key.range(of: #"(\d{1,5})\s*(x|by|into|\*)\s*(\d{1,5})"#, options: .regularExpression) {
            let nums = key[m].split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
            if nums.count == 2, nums[0] > 0, nums[1] > 0 { return (nums[0], nums[1]) }
        }
        if let m = key.range(of: #"(\d{1,5})\s*(px|pixel|pixels|point|points)?\s+(square|circle|frame|rectangle|box)"#, options: .regularExpression),
           let n = key[m].split(whereSeparator: { !$0.isNumber }).compactMap({ Int($0) }).first, n > 0 { return (n, n) }
        return nil
    }

    /// "draw a rectangle", "make a circle", "add a frame"
    static func shape(_ key: String) -> String? {
        // "draw a rectangle", and also "find an empty space and draw rectangle"
        let w = key.split(separator: " ").map(String.init)
        let verbs: Set<String> = ["draw", "create", "make", "add", "insert", "put"]
        let fillers: Set<String> = ["a", "an", "the", "new", "me", "big", "small", "simple", "quick", "by", "x", "px", "pixel", "pixels"]
        for (i, word) in w.enumerated() where verbs.contains(word) {
            var j = i + 1
            // Skip little words and a size in front of the shape ("a 100x100 frame", "a 200 by 120 rectangle").
            while j < w.count && (fillers.contains(w[j]) || w[j].allSatisfy(\.isNumber) || w[j].range(of: #"^\d+x\d+$"#, options: .regularExpression) != nil) { j += 1 }
            // "draw an arrow to the button" points at something on screen; it is not a shape to draw.
            // "draw an arrow to/on the button", "a circle around it": a mark on the screen, not a shape to draw.
            // A rectangle "on Figma" is still a shape.
            if j < w.count, let s = shapes[w[j]] {
                let next = j + 1 < w.count ? w[j + 1] : ""
                if ["to", "at", "around", "under", "toward", "towards"].contains(next) { return nil }
                if ["arrow", "circle"].contains(s) && ["on", "over", "near", "the"].contains(next) { return nil }
                return s
            }
        }
        return nil
    }

    /// Names in a phrase that are apps or well-known sites, longest match first.
    struct Named { let start: Int; let end: Int; let text: String; let app: String?; let site: String?
        var isBrowser: Bool { app.map(Sites.isBrowser) ?? false } }

    func names(in words: [String]) -> [Named] {
        var out: [Named] = []
        var i = 0
        let skip: Set<String> = ["the", "a", "an", "on", "in", "of", "to", "and", "open", "put", "left", "right", "side", "tab", "tabs",
                                 "window", "windows", "that", "i", "my", "half", "screen", "this", "it", "with", "one", "other", "vice", "versa", "or"]
        while i < words.count {
            var matched = false
            for n in stride(from: min(3, words.count - i), through: 1, by: -1) {
                let slice = words[i..<(i + n)]
                if n == 1 && skip.contains(slice.first!) { break }
                let text = slice.joined(separator: " ")
                let site = Sites.url(text), app = resolveApp(text)
                if site != nil || app != nil {
                    out.append(Named(start: i, end: i + n, text: text, app: app, site: site))
                    i += n; matched = true; break
                }
            }
            if !matched { i += 1 }
        }
        return out
    }

    /// "two edge windows side by side", "put safari on the left and teams on the right", "snap left", "maximize".
    func windowLayout(_ key: String) -> Layout? {
        let k = " " + key + " "
        if ["maximize", "maximise", "maximize window", "maximize this window", "fill the screen", "make it bigger", "make the window bigger",
            "full width", "make it full width", "zoom window"].contains(key) { return .maximize }
        let lefts = ["snap left", "move window left", "window left", "left half", "put this window on the left", "move this window to the left",
                     "put it on the left", "move it to the left", "tile left", "move to the left half"]
        let rights = ["snap right", "move window right", "window right", "right half", "put this window on the right", "move this window to the right",
                      "put it on the right", "move it to the right", "tile right", "move to the right half"]
        if lefts.contains(key) { return .left }
        if rights.contains(key) { return .right }
        // "spotify on the left and youtube on the right (in edge)", even said the long way round.
        let words = key.split(separator: " ").map(String.init)
        if let li = words.firstIndex(of: "left"), let ri = words.firstIndex(of: "right") {
            let found = names(in: words)
            // A browser is the container only when two other names are given ("spotify left, youtube right, in edge");
            // otherwise it is one of the two ("safari on the left and teams on the right").
            let containers = found.filter { $0.isBrowser && $0.site == nil }
            let useContainer = found.count - containers.count >= 2 && !containers.isEmpty
            let browser = useContainer ? containers.first?.app : nil
            let content = useContainer ? found.filter { !($0.isBrowser && $0.site == nil) } : found
            let (lo, hi) = li < ri ? (li, ri) : (ri, li)
            let first = content.last(where: { $0.end <= lo }) ?? content.first(where: { $0.start > lo && $0.end <= hi })
            let second = content.last(where: { $0.end <= hi && $0.start >= (first?.end ?? 0) && $0.start != first?.start })
                ?? content.first(where: { $0.start > hi })
            if let a = first, let b = second {
                return li < ri ? .split(a.text, b.text, browser) : .split(b.text, a.text, browser)
            }
        }
        // "put spotify on the left", "search for spotify on the right"
        if words.contains("left") != words.contains("right") {
            let found = names(in: words)
            let allowed: Set<String> = ["put", "move", "place", "snap", "open", "show", "search", "for", "on", "the", "to", "side", "half",
                                        "window", "tab", "of", "screen", "my", "left", "right", "it", "please", "play", "bring", "keep",
                                        "have", "then", "and", "in", "opened", "pull", "up"]
            if found.count == 1, let n = found.first {
                let others = words.enumerated().filter { $0.offset < n.start || $0.offset >= n.end }.map(\.element)
                if others.allSatisfy(allowed.contains) { return .side(n.text, words.contains("left")) }
            }
        }
        // "open edge in two windows"
        if (k.contains(" two windows ") || k.contains(" 2 windows ")), let n = names(in: words).first(where: { $0.app != nil }) {
            return .sideBySide(n.app)
        }
        if k.contains(" side by side ") || k.contains(" side-by-side ") || k.contains(" split screen ") || k.contains(" next to each other ") {
            if let r = key.range(of: "split screen with ") {
                let rest = String(key[r.upperBound...]).components(separatedBy: " and ")
                if rest.count == 2, let a = resolveApp(rest[0]), let b = resolveApp(rest[1]) { return .split(a, b, nil) }
            }
            var words = key.replacingOccurrences(of: "side-by-side", with: "side by side").split(separator: " ").map(String.init)
            words.removeAll { ["two", "2", "windows", "window", "side", "by", "for", "of", "in", "make", "put", "open", "show",
                               "the", "my", "next", "to", "each", "other", "split", "screen", "please", "with", "and", "tabs"].contains($0) }
            if words.isEmpty { return .sideBySide(nil) }
            if let app = resolveApp(words.joined(separator: " ")) { return .sideBySide(app) }
            for n in stride(from: min(3, words.count), through: 1, by: -1) {
                for i in 0...(words.count - n) {
                    if let app = resolveApp(words[i..<(i + n)].joined(separator: " ")) { return .sideBySide(app) }
                }
            }
            return .sideBySide(nil)
        }
        return nil
    }

    /// "send it": press the Send button (Return in a message box if there is none).
    static let ordinals: [String: Int] = ["first": 1, "1st": 1, "second": 2, "2nd": 2, "third": 3, "3rd": 3, "fourth": 4, "4th": 4,
                                          "fifth": 5, "5th": 5, "sixth": 6, "6th": 6, "seventh": 7, "eighth": 8, "ninth": 9, "tenth": 10, "last": -1]
    static let numbers: [String: Int] = ["one": 1, "two": 2, "to": 2, "too": 2, "three": 3, "four": 4, "for": 4, "five": 5, "six": 6,
                                         "seven": 7, "eight": 8, "nine": 9, "ten": 10]

    /// "two", "number 2", "the second one", "the last one": an answer to "which one?".
    public static func choice(_ key: String) -> Int? {
        var w = key.split(separator: " ").map(String.init)
        let hadNumberWord = w.contains("number")
        w.removeAll { ["the", "one", "number", "no", "please", "that", "option", "item"].contains($0) }
        if w.isEmpty, key.split(separator: " ").contains("one") && key.split(separator: " ").count <= 2 && key.hasPrefix("number") { return 1 }
        guard w.count == 1, let word = w.first else { return nil }
        if let n = Int(word), (1...20).contains(n) { return n }
        if let n = numbers[word], !["to", "too", "for"].contains(word) || hadNumberWord { return n }
        if let n = ordinals[word] { return n }
        return nil
    }

    /// "the second designing with ai" / "designing with ai number 3" -> ("designing with ai", 2)
    static func ordinal(_ raw: String) -> (String, Int?) {
        var t = Norm.trim(raw)
        for a in ["the ", "that "] { if let r = Norm.drop(prefix: a, from: t) { t = r } }
        let words = t.split(separator: " ").map(String.init)
        if let first = words.first?.lowercased(), let n = ordinals[first], words.count > 1 {
            var rest = words.dropFirst().joined(separator: " ")
            if let r = Norm.drop(suffix: " one", from: rest) { rest = r }
            if Norm.text(rest) == "one" || rest.isEmpty { return (raw, nil) }
            return (rest, n)
        }
        if words.count >= 3, ["number", "no"].contains(words[words.count - 2].lowercased()) {
            let last = words.last!.lowercased()
            if let n = Int(last) ?? numbers[last] { return (words.dropLast(2).joined(separator: " "), n) }
        }
        return (raw, nil)
    }

    public static let sendPhrases: Set<String> = ["send", "send it", "send this", "send that", "send the message", "send message",
                                                  "send the email", "send email", "hit send", "click send", "press send", "send it now", "okay send it", "yes send it"]

    /// Volume, brightness and playback: hardware-key events, no app involved.
    static func media(_ key: String) -> Command? {
        let more = key.contains("a lot") || key.contains("way")
        let little = key.contains("a bit") || key.contains("a little") || key.contains("slightly")
        let n = more ? 5 : (little ? 1 : 2)
        let words = Set(key.split(separator: " ").map(String.init))
        let vol = words.contains("volume") || words.contains("sound")
        let bright = words.contains("brightness") || words.contains("screen") && (words.contains("brighter") || words.contains("dimmer"))
        if ["louder", "a bit louder", "a little louder", "make it louder"].contains(key) { return .media("volumeup", n) }
        if ["quieter", "softer", "a bit quieter", "a little quieter", "make it quieter"].contains(key) { return .media("volumedown", n) }
        if ["mute", "unmute", "mute the sound", "unmute the sound", "mute sound", "mute it", "unmute it", "silence", "silence it"].contains(key) { return .media("mute", 1) }
        let ordered = key.split(separator: " ").map(String.init)
        if let first = ordered.first, first == "mute" || first == "unmute", ordered.count <= 5,
           !words.isDisjoint(with: ["audio", "sound", "volume", "system", "mac", "computer", "speakers", "everything", "all"]) { return .media("mute", 1) }
        // "pause" only pauses and "play" only plays (the key itself toggles): Swoop checks whether anything is playing.
        if ["pause", "pause music", "pause the music", "pause the video", "pause video", "stop the video", "pause it", "pause the song",
            "stop the music", "pause youtube", "pause this", "pause this video", "stop", "stop playing"].contains(key) { return .media("pause", 1) }
        if ["play", "resume", "play music", "resume music", "play the video", "resume the video", "play video", "play it", "resume it",
            "play the song", "resume the song", "play youtube video", "play this video", "play that video", "unpause",
            "unpause the video"].contains(key) { return .media("resume", 1) }
        if ["play pause", "toggle play", "play or pause"].contains(key) { return .media("play", 1) }
        if ["next track", "next song", "skip", "skip song", "skip this song", "skip track"].contains(key) { return .media("next", 1) }
        if ["previous track", "previous song", "last song", "go back a song"].contains(key) { return .media("previous", 1) }
        if ["brighter", "make the screen brighter", "screen brighter"].contains(key) { return .media("brightnessup", n) }
        if ["dimmer", "darker", "dim the screen", "make the screen dimmer", "screen dimmer"].contains(key) { return .media("brightnessdown", n) }
        guard vol || bright, words.count <= 7 else { return nil }
        let up = words.contains("up") || words.contains("increase") || words.contains("raise") || words.contains("higher") || words.contains("louder")
        let down = words.contains("down") || words.contains("decrease") || words.contains("lower") || words.contains("reduce") || words.contains("quieter")
        guard up != down else { return nil }
        if vol { return .media(up ? "volumeup" : "volumedown", n) }
        return .media(up ? "brightnessup" : "brightnessdown", n)
    }

    // MARK: - Pieces

    func scroll(_ key: String, now: Double) -> [Command]? {
        let words = key.split(separator: " ").map(String.init)
        if ["again", "more", "a little more", "a bit more", "keep going", "keep scrolling", "once more", "one more time", "further"].contains(key),
           let last = lastScroll, now - last.at < InstantParser.repeatWindow {
            let n = key.contains("little") || key.contains("bit") ? max(1, last.lines / 2) : last.lines
            lastScroll = (last.dir, n, now)
            return [.scroll(last.dir, n)]
        }
        guard words.first == "scroll" || (words.first == "go" && words.count >= 2 && ["up", "down"].contains(words[1]) && words.count <= 4) else { return nil }
        var dir: ScrollDir?
        var lines = 5
        let numbers: [String: Int] = ["one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "ten": 10, "a": 1]
        for (i, w) in words.enumerated() {
            if let d = ScrollDir(rawValue: w) { dir = d }
            if let n = Int(w) { lines = min(200, n * 3) }
            if let n = numbers[w], i + 1 < words.count, ["page", "pages", "screen", "screens"].contains(words[i + 1]) { lines = n * 25 }
            if let n = numbers[w], n > 1, i + 1 < words.count, ["times", "notches"].contains(words[i + 1]) { lines = n * 3 }
        }
        if key.contains("a lot") || key.contains("way") { lines = 25 }
        if key.contains("a bit") || key.contains("a little") || key.contains("slightly") { lines = 2 }
        if key.contains("page") && !words.contains(where: { numbers[$0] != nil || Int($0) != nil }) { lines = 25 }
        if key.contains("half") { lines = 12 }
        // "scroll" with extra non-scroll words ("scroll down to the pricing section") is a model task.
        let allowed: Set<String> = ["scroll", "go", "up", "down", "left", "right", "a", "lot", "bit", "little", "more", "page", "pages",
                                    "screen", "screens", "half", "way", "slightly", "by", "times", "notches", "lines", "of",
                                    "one", "two", "three", "four", "five", "six", "ten", "the", "full", "whole"]
        guard words.allSatisfy({ allowed.contains($0) || Int($0) != nil }) else { return nil }
        let d = dir ?? .down
        lastScroll = (d, lines, now)
        return [.scroll(d, lines)]
    }

    /// Sites with their own search, for "search for X on <site>".
    public static let siteSearch: [(String, String)] = [
        ("youtube", "https://www.youtube.com/results?search_query="), ("you tube", "https://www.youtube.com/results?search_query="),
        ("google", "https://www.google.com/search?q="), ("bing", "https://www.bing.com/search?q="),
        ("wikipedia", "https://en.wikipedia.org/w/index.php?search="), ("amazon", "https://www.amazon.com/s?k="),
        ("github", "https://github.com/search?q="), ("reddit", "https://www.reddit.com/search/?q="),
        ("linkedin", "https://www.linkedin.com/search/results/all/?keywords="), ("spotify", "https://open.spotify.com/search/"),
        ("google maps", "https://www.google.com/maps/search/"), ("maps", "https://www.google.com/maps/search/"),
        ("netflix", "https://www.netflix.com/search?q="), ("pinterest", "https://www.pinterest.com/search/pins/?q="),
        ("x", "https://x.com/search?q="), ("twitter", "https://x.com/search?q="), ("instagram", "https://www.instagram.com/explore/search/keyword/?q="),
    ]

    /// Words a sentence cut off by a pause tends to end on.
    static func trimDangling(_ s: String) -> String {
        var w = Norm.trim(s).split(separator: " ").map(String.init)
        let dangling: Set<String> = ["on", "in", "at", "for", "to", "with", "and", "from", "the", "a", "an", "of", "by", "then"]
        while let last = w.last, dangling.contains(last.lowercased()), w.count > 1 { w.removeLast() }
        return w.joined(separator: " ")
    }

    /// "the first link", "the second result": the nth thing of a kind, whatever it is called.
    static let kinds: [String: RoleHint] = ["link": .link, "result": .link, "search result": .link, "article": .link, "video": .link,
                                            "story": .link, "post": .link, "tab": .tab, "button": .button, "item": .any, "row": .any,
                                            "email": .any, "mail": .any, "message": .any, "chat": .any, "conversation": .any, "file": .any,
                                            "option": .any, "entry": .any, "song": .any, "track": .any]

    func click(_ rest: String, count: Int, right: Bool) -> [Command]? {
        let (stripped, n) = InstantParser.ordinal(rest)
        if let n, let hint = InstantParser.kinds[Norm.text(stripped)] {
            // Videos and songs are picked by what they look like (views, "ago", a duration), not just by being links.
            let kind = Norm.text(stripped)
            let tag = ["video", "song", "track"].contains(kind) ? "\u{1}video" : ""
            return [.click(.nth(tag, hint, n), count: count, right: right)]
        }
        guard let (q, hint) = InstantParser.target(stripped) else { return nil }
        if let n, !q.hasPrefix("\u{0}") { return [.click(.nth(q, hint, n), count: count, right: right)] }
        if q == "\u{0}pointer" { return [.click(.pointer, count: count, right: right)] }
        if hint == .field || hint == .search { return [.focus(.label(q, hint))] }
        return [.click(.label(q, hint), count: count, right: right)]
    }

    /// Phrases that describe something to write rather than the words to type.
    static let composeStarts = ["a message", "message to", "messages to", "an email", "email to", "a mail", "an e mail", "a reply", "reply to",
                                "a text", "a note to", "a response", "an answer", "a comment", "a post", "a tweet", "something",
                                "a summary", "a short", "a quick", "a nice", "a polite", "a thank", "my "]

    /// "a new email to Sam", "the reply to Mira", "an update for the team": something to compose, not words to type.
    static func describesWriting(_ s: String) -> Bool {
        let w = Norm.text(s).split(separator: " ").map(String.init)
        guard let first = w.first, ["a", "an", "the", "my", "some", "new", "quick", "short", "another"].contains(first) else { return false }
        let nouns: Set<String> = ["email", "mail", "message", "note", "reply", "text", "letter", "response", "post", "comment", "tweet",
                                  "draft", "update", "summary", "answer", "invite", "invitation", "memo", "dm", "chat"]
        return w.prefix(5).contains(where: nouns.contains)
    }

    func type(_ rest: String) -> [Command]? {
        let r = Norm.trim(rest)
        if r.isEmpty { return nil }
        // Quoted text is always literal; otherwise "type a message to Maya" is a request to compose.
        let quoted = r.first == "\"" || r.first == "\u{201C}" || r.first == "'"
        if !quoted, InstantParser.composeStarts.contains(where: { Norm.text(r).hasPrefix(Norm.text($0)) }) { return nil }
        if !quoted, InstantParser.describesWriting(r) { return nil }
        // "type hello into the name field" / "type hello in the search box"
        for sep in [" into the ", " into ", " in the "] {
            if let range = r.range(of: sep, options: [.caseInsensitive, .backwards]) {
                let tail = String(r[range.upperBound...])
                let text = Norm.unquote(String(r[..<range.lowerBound]))
                if let (q, hint) = InstantParser.target("the " + tail), hint == .field || hint == .search || sep.hasPrefix(" into"), !text.isEmpty {
                    let h: RoleHint = hint == .any ? .field : hint
                    return [.type(text, into: .label(q, h))]
                }
            }
        }
        return [.type(Norm.unquote(r), into: nil)]
    }

    func search(_ c: String, lower: String) -> [Command]? {
        // "google cats", "search google for cats"
        for v in ["google for ", "google ", "search google for ", "search the web for ", "search the internet for ", "look up online "] {
            if let q = Norm.drop(prefix: v, from: c) {
                let text = Norm.unquote(q)
                guard !text.isEmpty, let enc = text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else { return nil }
                return [.open("https://www.google.com/search?q=" + enc)]
            }
        }
        for v in ["search youtube for ", "youtube "] where !(v == "youtube " && ["on ", "in ", "using "].contains(where: { Norm.drop(prefix: "youtube " + $0, from: c) != nil })) {
            if let q = Norm.drop(prefix: v, from: c) {
                let text = Norm.unquote(q)
                guard !text.isEmpty, let enc = text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else { return nil }
                return [.open("https://www.youtube.com/results?search_query=" + enc)]
            }
        }
        var rest: String?
        var searchVerb = ""
        for v in ["search for ", "search ", "look up ", "look for ", "find me ", "find "] {
            if let r = Norm.drop(prefix: v, from: c) { rest = r; searchVerb = v; break }
        }
        guard var q = rest.map(Norm.trim), !q.isEmpty else { return nil }
        // "search for David Dobrik on YouTube": that site's own search, not the browser's.
        for (site, url) in InstantParser.siteSearch {
            for sep in [" on ", " in ", " inside ", " within ", " at ", " from ", " using "] {
                if let r = Norm.drop(suffix: sep + site, from: q) ?? Norm.drop(suffix: sep + site + " com", from: q) ?? Norm.drop(suffix: sep + site + ".com", from: q) {
                    let text = InstantParser.trimDangling(Norm.unquote(r))
                    guard !text.isEmpty, let enc = text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else { return nil }
                    if site == "spotify", resolveApp("spotify") != nil, let e = text.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) {
                        return [.open("spotify:search:" + e)]
                    }
                    // "the latest PewDiePie video": YouTube's own newest-first order.
                    if site.contains("tube") {
                        let words = Norm.text(text).split(separator: " ").map(String.init)
                        let newest: Set<String> = ["latest", "newest", "recent", "new", "most"]
                        if words.contains(where: { ["latest", "newest", "recent"].contains($0) }) {
                            let core = text.split(separator: " ").filter { w in
                                let n = Norm.text(String(w)); return !newest.contains(n) && !["the", "video", "videos", "upload", "uploads"].contains(n)
                            }.joined(separator: " ")
                            if !core.isEmpty, let e = core.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
                                return [.open(url + e + "&sp=CAI%253D")]
                            }
                        }
                    }
                    return [.open(url + enc)]
                }
            }
        }
        // A pause cut it short ("search for David Dobrik on"): leave the dangling word out of the search.
        q = InstantParser.trimDangling(q)
        if q.isEmpty { return nil }
        var steps: [Command] = []
        // "... on this page" -> the app's find bar.
        for tail in [" on this page", " on the page", " on page", " in this page", " in the page"] {
            if let r = Norm.drop(suffix: tail, from: q) {
                let text = Norm.unquote(r)
                return text.isEmpty ? nil : [.press(["cmd", "f"]), .type(text, into: nil), .press(["return"])]
            }
        }
        // "... in Directory" -> open the app first.
        if let range = q.range(of: " in ", options: [.caseInsensitive, .backwards]) {
            let appPart = String(q[range.upperBound...])
            if let app = resolveApp(InstantParser.stripArticles(appPart)) {
                steps.append(.open(app))
                q = String(q[..<range.lowerBound])
            } else if !["this", "here", "it"].contains(Norm.text(appPart)) {
                return nil  // "find the cheapest flight in March" is a model task
            } else {
                q = String(q[..<range.lowerBound])
            }
        }
        let text = Norm.unquote(q)
        guard !text.isEmpty, text.split(separator: " ").count <= 8 else { return nil }
        // "find the email from Sam about the invoice" needs judgment; "search for the latest PewDiePie video" is a search.
        if !searchVerb.hasPrefix("search"), let first = text.split(separator: " ").first, ["the", "a", "an", "my"].contains(first.lowercased()),
           text.split(separator: " ").count > 3 {
            return nil  // "find the email from Sam about the invoice" needs judgment
        }
        steps += [.focus(.label("search", .search)), .type(text, into: nil), .press(["return"])]
        return steps
    }

    // MARK: - Helpers

    static func stripArticles(_ s: String) -> String {
        var t = Norm.trim(s)
        var changed = true
        while changed {
            changed = false
            for a in ["the ", "a ", "an ", "my ", "on ", "this ", "that "] {
                if let r = Norm.drop(prefix: a, from: t) { t = Norm.trim(r); changed = true }
            }
        }
        return t
    }

    /// "the send button" -> ("send", .button). "it" -> pointer sentinel.
    static let appTails = ["figma", "youtube", "teams", "microsoft teams", "edge", "microsoft edge", "chrome", "safari", "outlook", "slack",
                           "spotify", "finder", "the page", "this page", "the screen", "my screen", "the website", "this website", "the app", "this app"]

    static func target(_ raw: String) -> (String, RoleHint)? {
        var t = Norm.unquote(stripArticles(raw))
        // "the rectangle tool on Figma": the app is where to look, not part of the control's name.
        for tail in appTails {
            for sep in [" on ", " in ", " inside "] { if let r = Norm.drop(suffix: sep + tail, from: t), !Norm.trim(r).isEmpty { t = Norm.trim(r) } }
        }
        let lower = Norm.text(t)
        // "draw an arrow to the" (cut off): a little word alone names nothing.
        if ["the", "a", "an", "to", "of", "on", "in", "for", "with", "at", "my", "your", "and"].contains(lower) || lower.isEmpty { return nil }
        if ["here", "there", "it", "that", "this"].contains(lower) { return ("\u{0}pointer", .any) }
        if ["search", "search field", "search bar", "search box", "search input", "searchbar", "search field box"].contains(lower) {
            return ("search", .search)
        }
        let suffixes: [(String, RoleHint)] = [
            (" text field", .field), (" text box", .field), (" textbox", .field), (" field", .field), (" box", .field),
            (" input", .field), (" bar", .field),
            (" button", .button), (" icon", .button), (" link", .link), (" tab", .tab), (" menu item", .menu), (" menu", .menu),
            (" checkbox", .checkbox), (" check box", .checkbox), (" switch", .checkbox), (" toggle", .checkbox), (" option", .any),
        ]
        var hint = RoleHint.any
        for (sfx, h) in suffixes {
            if let r = Norm.drop(suffix: sfx, from: t), !Norm.trim(r).isEmpty { t = Norm.trim(r); hint = h; break }
        }
        t = Norm.unquote(t)
        if Norm.text(t).contains("search") && (hint == .field) { hint = .search }
        // A long phrase is a description, not a control name: leave it to the model.
        if t.split(separator: " ").count > 6 { return nil }
        // "the cross", "the x": the close (or clear) button.
        if ["x", "cross", "x mark", "cross mark", "close"].contains(Norm.text(t)) { return ("close", .button) }
        // One letter is a mishearing far more often than a control's name ("select O").
        if Norm.text(t).count < 2 { return nil }
        // "open to H": "to"/"too" at the start is a misheard number or a leftover word, not part of a name.
        if let first = Norm.text(t).split(separator: " ").first, ["to", "too"].contains(first) { return nil }
        return t.isEmpty ? nil : (t, hint)
    }

    /// "youtube.com", "youtube dot com", "https://x.y/z" -> URL string.
    public static func url(_ raw: String) -> String? {
        var t = Norm.trim(stripArticles(raw)).lowercased()
        t = t.replacingOccurrences(of: " dot ", with: ".")
        if t.hasPrefix("http://") || t.hasPrefix("https://") { return t.contains(" ") ? nil : t }
        if t.hasPrefix("mailto:") { return t.replacingOccurrences(of: " ", with: "%20") }
        guard !t.contains(" "), t.contains(".") else { return nil }
        let host = t.split(separator: "/").first.map(String.init) ?? t
        let parts = host.split(separator: ".")
        guard parts.count >= 2, let tld = parts.last, tld.count >= 2, tld.allSatisfy({ $0.isLetter }),
              parts.allSatisfy({ !$0.isEmpty }) else { return nil }
        return "https://" + t
    }
}
