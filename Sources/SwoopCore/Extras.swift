import Foundation

/// Plain-English drawing, file and Mac-settings requests, understood without a model.
extension InstantParser {
    static let erasePhrases: Set<String> = [
        "erase the drawings", "erase drawings", "erase the drawing", "erase the screen", "clear the drawings", "clear drawings",
        "clear the screen", "clear the ink", "clear ink", "wipe the screen", "remove the drawings", "clean the screen",
        "clean up the screen", "get rid of the drawings", "erase your drawings", "remove the circle", "remove the arrow",
        "erase the circle", "erase the arrow",
    ]
    /// Could mean the drawings or the text being typed: decided at run time by whether anything is drawn.
    static let eraseOrClearPhrases: Set<String> = ["erase", "erase it", "erase that", "erase this", "erase everything", "wipe it", "rub it out",
                                                   "clear it", "clear that", "clear this", "clear everything", "clear all"]

    static let inkPrefixes: [(String, InkShape)] = [
        ("draw a circle around ", .circle), ("draw circle around ", .circle), ("put a circle around ", .circle), ("circle ", .circle),
        ("draw a line under ", .underline), ("underline ", .underline),
        ("draw an arrow to ", .arrow), ("draw an arrow at ", .arrow), ("draw an arrow pointing to ", .arrow), ("draw an arrow on ", .arrow),
        ("draw an arrow over ", .arrow), ("put an arrow at ", .arrow), ("draw an arrow near ", .arrow),
        ("draw arrow on ", .arrow), ("draw arrow to ", .arrow), ("draw arrow at ", .arrow), ("draw a arrow on ", .arrow),
        ("draw a arrow to ", .arrow), ("draw circle around ", .circle),
        ("put an arrow on ", .arrow), ("point an arrow at ", .arrow), ("arrow to ", .arrow),
        ("draw a box around ", .box), ("put a box around ", .box), ("box ", .box),
        ("mark ", .highlight), ("highlight ", .highlight),
    ]

    /// "circle the export button", "underline Send", "write hello on the screen", "erase that".
    static func inking(_ c: String) -> [Command]? {
        let key = Norm.text(c)
        if erasePhrases.contains(key) { return [.erase] }
        if eraseOrClearPhrases.contains(key) { return [.eraseOrClear] }
        // "erase hello", "erase the arrow": something drawn (text in a field is "delete the message" and the like).
        if let rest = Norm.drop(prefix: "erase ", from: key), !rest.isEmpty, rest.split(separator: " ").count <= 4 { return [.eraseOrClear] }
        for tail in [" on the screen", " on screen", " on my screen", " on the display"] {
            guard let head = Norm.drop(suffix: tail, from: c) else { continue }
            for v in ["write ", "scribble ", "draw the words ", "draw the word "] {
                if let t = Norm.drop(prefix: v, from: Norm.trim(head)) {
                    let text = Norm.unquote(Norm.trim(t))
                    if !text.isEmpty, text.split(separator: " ").count <= 8 { return [.ink(.write, .pointer, text: text, color: nil)] }
                }
            }
        }
        for (v, shape) in inkPrefixes {
            guard let rest = Norm.drop(prefix: v, from: c) else { continue }
            var r = Norm.trim(rest)
            var color: String?
            for name in InkColor.names {
                for tail in [" in \(name)", " with \(name)", " \(name)"] {
                    if let t = Norm.drop(suffix: tail, from: r) { r = Norm.trim(t); color = name }
                }
            }
            for tail in [" on the screen", " on screen", " for me"] { if let t = Norm.drop(suffix: tail, from: r) { r = Norm.trim(t) } }
            guard let (q, hint) = target(r), !q.hasPrefix("\u{0}"), q.split(separator: " ").count <= 5 else { return nil }
            return [.ink(shape, .label(q, hint), text: nil, color: color)]
        }
        return nil
    }

    // MARK: Files

    static let latestDownloadPhrases: Set<String> = [
        "open my latest download", "open the latest download", "open my last download", "open the last download",
        "open the most recent download", "open my most recent download", "open the newest download", "open my newest download",
        "open what i just downloaded", "open the file i just downloaded", "open the thing i just downloaded", "open last download",
        "open latest download",
    ]

    /// Words that say what kind of file it is ("the gamification deck").
    public static let fileKinds: [String: [String]] = [
        "file": [], "document": ["docx", "doc", "pages", "pdf", "txt", "rtf", "md"], "doc": ["docx", "doc", "pages"],
        "pdf": ["pdf"], "deck": ["pptx", "ppt", "key", "pdf"], "presentation": ["pptx", "ppt", "key"], "slides": ["pptx", "ppt", "key"],
        "spreadsheet": ["xlsx", "xls", "csv", "numbers"], "sheet": ["xlsx", "xls", "csv", "numbers"], "excel": ["xlsx", "xls", "csv"],
        "word": ["docx", "doc"], "image": ["png", "jpg", "jpeg", "heic", "gif", "webp", "svg"], "photo": ["png", "jpg", "jpeg", "heic"],
        "picture": ["png", "jpg", "jpeg", "heic"], "screenshot": ["png", "jpg"], "video": ["mov", "mp4", "m4v", "webm"],
        "recording": ["mov", "mp4", "m4a"], "folder": ["folder"], "zip": ["zip"], "figma": ["fig"], "keynote": ["key"],
        "powerpoint": ["pptx", "ppt"],
    ]

    /// "search finder for invoices", "find invoices in finder", "show the budget sheet in finder", "open the gamification deck".
    /// Endings that make a name a file, not a website ("prescription.png", "Q3 plan.pptx").
    public static let fileExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "heic", "webp", "tiff", "svg", "pdf", "doc", "docx", "pages",
                                              "txt", "rtf", "md", "ppt", "pptx", "key", "xls", "xlsx", "csv", "numbers", "fig", "sketch",
                                              "psd", "ai", "mov", "mp4", "mp3", "wav", "m4a", "zip", "dmg", "json", "riv", "lottie"]

    static func filing(_ c: String) -> [Command]? {
        let key = Norm.text(c)
        if latestDownloadPhrases.contains(key) { return [.files(.latestDownload, "")] }
        // "open prescription.png", "show me Q3 plan.pptx", or just "prescription.png from downloads": a file, never a site.
        var raw = Norm.trim(c)
        for tail in [" from downloads", " in downloads", " from my downloads", " in my downloads", " from the downloads folder",
                     " from desktop", " on the desktop", " on my desktop", " from my desktop", " in documents", " in my documents",
                     " from documents", " in finder"] {
            if let h = Norm.drop(suffix: tail, from: raw) { raw = Norm.trim(h); break }
        }
        for (v, action) in [("open the ", FileAction.open), ("open ", .open), ("show me ", .reveal), ("show ", .reveal), ("find ", .reveal),
                            ("where is ", .reveal), ("reveal ", .reveal), ("", .open)] {
            guard let r = v.isEmpty ? raw : Norm.drop(prefix: v, from: raw) else { continue }
            let name = Norm.unquote(Norm.trim(r))
            if let dot = name.lastIndex(of: "."), fileExtensions.contains(name[name.index(after: dot)...].lowercased()),
               !name.lowercased().hasPrefix("http"), name.split(separator: " ").count <= 8 {
                return [.files(action, name)]
            }
        }
        func clean(_ s: String) -> String? {
            let t = Norm.unquote(Norm.trim(s))
            return t.isEmpty || t.split(separator: " ").count > 8 ? nil : t
        }
        for v in ["search finder for ", "search in finder for ", "search my files for ", "search my mac for ", "search files for ",
                  "search the mac for ", "look in finder for ", "find files named ", "find files called ", "find files about ",
                  "find a file named ", "find a file called ", "find files with ", "search spotlight for ", "spotlight "] {
            if let r = Norm.drop(prefix: v, from: c), let q = clean(r) { return [.files(.search, q)] }
        }
        for tail in [" in finder", " on my mac", " in my files", " on this mac", " in spotlight"] {
            guard let head = Norm.drop(suffix: tail, from: c) else { continue }
            for v in ["search for ", "search ", "find ", "look for ", "look up "] {
                if let r = Norm.drop(prefix: v, from: head), let q = clean(r) { return [.files(.search, q)] }
            }
            for v in ["show me ", "show ", "reveal ", "open ", "where is ", "wheres ", "where's "] {
                if let r = Norm.drop(prefix: v, from: head), let q = clean(stripArticles(r)) { return [.files(.reveal, q)] }
            }
        }
        for v in ["find the file ", "where is the file ", "where's the file ", "wheres the file ", "show me the file ", "reveal the file "] {
            if let r = Norm.drop(prefix: v, from: c), let q = clean(r) { return [.files(.reveal, q)] }
        }
        for v in ["open the file ", "open file ", "open the document ", "open document "] {
            if let r = Norm.drop(prefix: v, from: c), let q = clean(r) { return [.files(.open, q)] }
        }
        // "open the budget spreadsheet", "open my resume pdf": the/my + a name + a kind of file.
        // ("open google slides" has no "the" or "my", so it stays the site; standard folders stay with open.)
        if let r = Norm.drop(prefix: "open ", from: c) {
            let words = Norm.text(r).split(separator: " ").map(String.init)
            let standard: Set<String> = ["downloads", "documents", "desktop", "applications", "pictures", "movies", "music", "home"]
            if words.count >= 3, ["the", "my", "that", "this", "our"].contains(words[0]), let last = words.last, fileKinds[last] != nil,
               !(last == "folder" && standard.contains(words[words.count - 2])),
               let q = clean(stripArticles(r)) { return [.files(.open, q)] }
            // "open homepage file", "open budget spreadsheet": words that only ever mean a file, even without "the".
            let sure: Set<String> = ["file", "document", "pdf", "docx", "pptx", "xlsx", "spreadsheet", "presentation", "deck", "screenshot",
                                     "png", "jpg", "jpeg"]
            if words.count >= 2, let last = words.last, sure.contains(last), let q = clean(stripArticles(r)) { return [.files(.open, q)] }
        }
        return nil
    }

    // MARK: Mac settings

    static let systemPhrases: [String: String] = {
        var m: [String: String] = [:]
        for p in ["dark mode", "turn on dark mode", "switch to dark mode", "enable dark mode", "go dark", "dark mode on",
                  "turn dark mode on", "use dark mode", "set dark mode", "make it dark mode", "change to dark mode"] { m[p] = "dark" }
        for p in ["light mode", "turn on light mode", "switch to light mode", "turn off dark mode", "disable dark mode", "dark mode off",
                  "turn dark mode off", "use light mode", "change to light mode", "set light mode"] { m[p] = "light" }
        for p in ["toggle dark mode", "switch appearance", "toggle appearance", "change appearance", "switch dark mode",
                  "flip dark mode"] { m[p] = "toggledark" }
        for p in ["lock the screen", "lock my screen", "lock screen", "lock my mac", "lock the mac", "lock the computer",
                  "lock my computer", "lock this mac", "lock the laptop", "lock my laptop"] { m[p] = "lock" }
        for p in ["take a screenshot", "screenshot", "take screenshot", "screenshot the screen", "take a screenshot of the screen",
                  "capture the screen", "take a screen shot", "screen shot", "screenshot my screen", "take a screenshot of my screen",
                  "grab a screenshot", "snap a screenshot"] { m[p] = "screenshot" }
        for p in ["screenshot an area", "screenshot a part of the screen", "take a screenshot of an area",
                  "take a screenshot of part of the screen", "screenshot part of the screen", "screenshot a region",
                  "capture part of the screen", "screenshot a selection", "take a partial screenshot", "screenshot a portion"] { m[p] = "screenshotarea" }
        for p in ["screenshot this window", "screenshot the window", "take a screenshot of this window",
                  "take a screenshot of the window", "capture this window", "capture the window"] { m[p] = "screenshotwindow" }
        for p in ["turn off the display", "turn off the screen", "sleep the display", "display off", "screen off",
                  "turn the screen off", "turn the display off", "sleep display", "put the display to sleep",
                  "put the screen to sleep"] { m[p] = "sleepdisplay" }
        return m
    }()

    static let paneAliases: [String: String] = [
        "bluetooth": "bluetooth", "wifi": "wifi", "wi fi": "wifi", "wireless": "wifi", "internet": "network", "network": "network",
        "sound": "sound", "audio": "sound", "volume": "sound", "display": "displays", "displays": "displays", "monitor": "displays",
        "battery": "battery", "power": "battery", "keyboard": "keyboard", "trackpad": "trackpad", "mouse": "mouse",
        "notification": "notifications", "notifications": "notifications", "focus": "focus", "do not disturb": "focus",
        "wallpaper": "wallpaper", "background": "wallpaper", "desktop": "dock", "dock": "dock", "desktop and dock": "dock",
        "appearance": "appearance", "general": "general", "software update": "softwareupdate", "updates": "softwareupdate",
        "update": "softwareupdate", "printer": "printers", "printers": "printers", "printers and scanners": "printers",
    ]

    /// "dark mode", "lock my screen", "take a screenshot", "open bluetooth settings".
    static func systemCommand(_ c: String) -> [Command]? {
        let key = Norm.text(c)
        if let s = systemPhrases[key] { return [.system(s)] }
        var r = key
        for v in ["open the ", "open ", "go to the ", "go to ", "show me the ", "show me ", "show the ", "show ", "take me to the ", "take me to "] {
            if let t = Norm.drop(prefix: v, from: r) { r = t; break }
        }
        for tail in [" settings", " preferences", " setting", " prefs"] {
            if let head = Norm.drop(suffix: tail, from: r), let pane = paneAliases[Norm.trim(head)] { return [.system("settings:" + pane)] }
        }
        return nil
    }
}

// MARK: - Everyday requests

extension InstantParser {
    static let clearTextObjects: Set<String> = [
        "message", "the message", "this message", "my message", "text", "the text", "this text", "that text", "all the text",
        "sentence", "the sentence", "this sentence", "that sentence", "the line", "this line", "the words", "what i typed",
        "what i wrote", "everything i typed", "everything i wrote", "what you typed", "what you wrote", "the search",
        "search", "the search box", "the search field", "the search bar", "the field", "this field", "the box", "the typing",
        "my typing", "the reply", "my reply", "the comment", "the input", "it all", "all of it",
    ]
    static let quietPhrases: Set<String> = [
        "dont speak", "do not speak", "stop speaking", "stop talking", "dont talk", "do not talk", "be quiet", "quiet",
        "shut up", "no voice", "mute yourself", "dont talk back", "do not talk back", "no talking", "stop talking back",
        "i dont want you to speak", "i dont want you to talk", "i do not want you to speak", "dont reply out loud",
        "no need to speak", "you dont need to speak", "stop your voice", "turn off your voice", "turn your voice off",
    ]
    static let talkPhrases: Set<String> = [
        "talk to me", "speak to me", "talk back", "you can speak", "you can talk", "turn on your voice", "turn your voice on",
        "speak again", "talk again", "start talking", "reply out loud", "speak your answers",
    ]
    static let aboutPhrases: [String: String] = [
        "what ai are you using": "model", "which ai are you using": "model", "what model are you using": "model",
        "which model are you using": "model", "what model is this": "model", "what ai is this": "model",
        "what model are you": "model", "which model are you": "model", "what ai are you": "model", "which ai are you": "model",
        "what are you running on": "model", "who are you": "who", "what are you": "who", "what can you do": "help",
        "help": "help", "what can i say": "help", "how do i use you": "help",
        "listen to me": "listening", "can you hear me": "listening", "are you listening": "listening", "hear me": "listening",
        "do you hear me": "listening", "are you there": "listening", "you there": "listening",
        "can you hear me now": "listening", "swoop can you hear me": "listening", "are you awake": "listening", "you awake": "listening",
        "hello": "hello", "hi": "hello", "hey": "hello", "hello swoop": "hello", "hi swoop": "hello", "hey swoop": "hello",
        "hey there": "hello", "hi there": "hello", "hello there": "hello", "good morning": "hello", "good afternoon": "hello",
        "good evening": "hello", "yo swoop": "hello",
        "thank you": "thanks", "thanks": "thanks", "thank you swoop": "thanks", "thanks swoop": "thanks", "thanks a lot": "thanks",
        "thank you so much": "thanks",
        "good job": "praise", "nice work": "praise", "well done": "praise", "great job": "praise",
        "that was quick": "praise", "you re fast": "praise", "nice one": "praise",
        "how are you": "howareyou", "how are you doing": "howareyou", "how s it going": "howareyou", "what s up": "howareyou",
        "testing": "test", "testing testing": "test", "mic check": "test", "test test": "test", "one two three": "test",
        "testing one two three": "test",
    ]
    static let pointerWords = ["hovering", "pointing at", "pointing to", "pointing on", "under my mouse", "under the mouse",
                               "under my cursor", "under the cursor", "under my pointer", "under the pointer", "where my mouse is",
                               "where the mouse is", "where my cursor is", "where the cursor is", "my mouse is on", "my cursor is on"]
    static let folders: [String: String] = [
        "downloads": "downloads", "download": "downloads", "download folder": "downloads", "downloads folder": "downloads",
        "documents": "documents", "document": "documents", "documents folder": "documents", "document folder": "documents",
        "desktop": "desktop", "desktop folder": "desktop", "applications": "applications", "applications folder": "applications",
        "apps folder": "applications", "home": "home", "home folder": "home", "recents": "recents", "recent": "recents",
        "recent files": "recents", "icloud drive": "icloud", "icloud": "icloud",
    ]
    static let tabCounts: [String: Int] = ["a": 1, "one": 1, "another": 1, "1": 1, "two": 2, "2": 2, "to": 2, "too": 2, "three": 3, "3": 3,
                                         "four": 4, "4": 4, "five": 5, "5": 5, "a couple of": 2, "couple of": 2]

    func everyday(_ c: String) -> [Command]? {
        let key = Norm.text(c)
        if key.isEmpty { return nil }

        // "go back to Claude", "switch back to Teams": that app.
        for v in ["go back to ", "switch back to ", "back to ", "return to ", "take me back to ", "go to ", "jump to ", "jump back to "] {
            if let rest = Norm.drop(prefix: v, from: key), let a = resolveApp(InstantParser.stripArticles(rest)) { return [.open(a)] }
        }
        // "close this", "close it": the window or tab in front.
        if ["close this", "close it", "close this window", "close the window", "close this tab", "close the tab", "close that"].contains(key) {
            return [.press(["cmd", "w"])]
        }
        // Swoop's voice and questions about Swoop.
        if InstantParser.quietPhrases.contains(key) { return [.setting("talk", "off")] }
        if InstantParser.talkPhrases.contains(key) { return [.setting("talk", "voice")] }
        if let topic = InstantParser.aboutPhrases[key] { return [.about(topic)] }

        // "delete the message", "erase the sentence", "clear the search": empty the field. Never Return, never a send.
        for v in ["delete ", "erase ", "clear ", "remove ", "wipe ", "clear out ", "empty "] {
            if let rest = Norm.drop(prefix: v, from: key), InstantParser.clearTextObjects.contains(Norm.trim(rest)) { return [.clearText(nil)] }
        }

        // "select the thing I'm hovering on", "click what's under my mouse", "open the one I'm pointing at".
        if InstantParser.pointerWords.contains(where: { key.contains($0) }) {
            let first = key.split(separator: " ").first.map(String.init) ?? ""
            if ["click", "select", "press", "tap", "choose", "pick", "hit"].contains(first) { return [.click(.pointer, count: 1, right: false)] }
            if first == "open" || first == "double" { return [.click(.pointer, count: 2, right: false)] }
            if first == "right" { return [.click(.pointer, count: 1, right: true)] }
            if ["circle", "underline", "highlight", "mark"].contains(first) {
                return [.ink(first == "underline" ? .underline : first == "circle" ? .circle : .highlight, .pointer, text: nil, color: nil)]
            }
        }
        if ["click here", "click this", "click that", "select this", "select that", "select this one", "click this one", "click it",
            "press this", "tap this", "tap here"].contains(key) { return [.click(.pointer, count: 1, right: false)] }

        // Folders, in Finder: "go to downloads", "open my documents".
        for v in ["go to my ", "go to the ", "go to ", "open my ", "open the ", "open ", "show my ", "show me my ", "show me the ", "take me to my ",
                  "take me to the ", "take me to ", "switch to ", "navigate to "] {
            if let rest = Norm.drop(prefix: v, from: key), let f = InstantParser.folders[Norm.trim(rest)] { return [.folder(f)] }
        }
        for p in ["find my latest download", "show my latest download", "where is my latest download", "find my last download",
                  "show my last download", "where is my last download", "find the latest download", "show the latest download",
                  "find what i just downloaded", "show what i just downloaded", "where is what i just downloaded",
                  "find my most recent download", "show me my latest download", "show me the latest download"] where key == p {
            return [.files(.revealLatestDownload, "")]
        }

        // "the left Microsoft Edge", "on the right Edge window": which window a request is about.
        func side(_ s: String) -> (String?, Bool)? {
            var t = s
            for p in ["on the ", "in the ", "the ", "on ", "in "] { if let r = Norm.drop(prefix: p, from: t) { t = r; break } }
            guard let first = t.split(separator: " ").first.map(String.init), first == "left" || first == "right" else { return nil }
            var rest = Norm.trim(String(t.dropFirst(first.count)))
            for tail in [" window", " one", " side"] { if let r = Norm.drop(suffix: tail, from: rest) { rest = Norm.trim(r) } }
            if rest.isEmpty || rest == "window" { return (nil, first == "left") }
            guard let a = resolveApp(rest) else { return nil }
            return (a, first == "left")
        }
        // "select the left Microsoft Edge", "switch to the right window".
        for v in ["select ", "focus ", "focus on ", "use ", "go to ", "switch to ", "click on ", "click ", "bring up ", "activate "] {
            if let r = Norm.drop(prefix: v, from: key), let (app, left) = side(r) { return [.focusWindow(app, left)] }
        }
        // "close all the tabs (on Microsoft Edge)": every tab of the front window, counted, never guessed. Speech hears "close"
        // as "cose"/"clothes" and "tabs" as "times"/"tops".
        do {
            var k = key
            for slip in ["cose ", "clothes ", "clos ", "closed "] where k.hasPrefix(slip) { k = "close " + k.dropFirst(slip.count) }
            for (heard, meant) in [(" times", " tabs"), (" tops", " tabs"), (" taps", " tabs"), (" tabes", " tabs")] where k.hasSuffix(heard) || k.contains(heard + " ") {
                k = k.replacingOccurrences(of: heard, with: meant)
            }
            var app: String?
            for sep in [" on ", " in ", " of "] {
                if let r = k.range(of: sep, options: .backwards), let a = resolveApp(InstantParser.stripArticles(String(k[r.upperBound...]))) {
                    app = a; k = String(k[..<r.lowerBound]); break
                }
            }
            if ["close all the tabs", "close all tabs", "close all my tabs", "close every tab", "close all of the tabs", "close all open tabs",
                "close all the open tabs", "close the tabs", "close all these tabs", "close all those tabs"].contains(k) {
                return [.closeAllTabs(app)]
            }
            // "close the Microsoft Edge tab", "close Microsoft Edge tab": that app's tab in front.
            if k.hasPrefix("close "), k.hasSuffix(" tab") {
                let mid = InstantParser.stripArticles(String(k.dropFirst(6).dropLast(4)))
                if !mid.isEmpty, let a = resolveApp(mid) { return [.open(a), .press(["cmd", "w"])] }
            }
        }
        // "close the first three tabs (on the left Edge)", "close the last two tabs".
        do {
            var body = key, place: (String?, Bool)?
            if let r = body.range(of: " on the ") ?? body.range(of: " in the ") {
                if let s = side(String(body[r.lowerBound...]).trimmingCharacters(in: .whitespaces)) { place = s; body = String(body[..<r.lowerBound]) }
            }
            let w = body.split(separator: " ").map(String.init)
            if w.count >= 3, w[0] == "close", w.last == "tabs" || w.last == "tab" {
                var i = 1
                if i < w.count, w[i] == "the" { i += 1 }
                var last = false
                if i < w.count, w[i] == "first" || w[i] == "last" { last = w[i] == "last"; i += 1 }
                let n = i < w.count - 1 ? (InstantParser.tabCounts[w[i]] ?? Int(w[i]) ?? Arith.number([w[i]]).map { Int($0) }) : 1
                if let n, n >= 1, n <= 12, i >= 2 || w.count == 3 {
                    var out: [Command] = place.map { [.focusWindow($0.0, $0.1)] } ?? []
                    for _ in 0..<n { out += [.press(["cmd", last ? "9" : "1"]), .press(["cmd", "w"])] }
                    return out
                }
            }
        }
        // "open to Microsoft Edge" (two heard as to), "open two Edge": two windows of it, side by side.
        for v in ["open to ", "open two ", "open too "] {
            if let r = Norm.drop(prefix: v, from: key), let a = resolveApp(r) { return [.windows(.sideBySide(a))] }
        }
        // Tabs: "open two new tabs", "open another tab", "open 3 edge tabs" (speech often hears "two" as "to").
        let w = key.split(separator: " ").map(String.init)
        // "open two tabs of/in/on Microsoft Edge": the app's name after the tabs.
        if w.count >= 4, ["open", "add", "create", "make"].contains(w[0]), let t = w.firstIndex(where: { $0 == "tab" || $0 == "tabs" }), t <= 3,
           t + 2 < w.count, ["of", "in", "on"].contains(w[t + 1]), let a = resolveApp(w[(t + 2)...].joined(separator: " ")) {
            let n = t >= 2 ? (InstantParser.tabCounts[w[1]] ?? 1) : 1
            if n >= 1 && n <= 6 { return [.open(a)] + Array(repeating: Command.press(["cmd", "t"]), count: n) }
        }
        if w.count >= 2, ["open", "add", "create", "make", "new"].contains(w[0]), w.last == "tab" || w.last == "tabs" {
            var i = 1
            var n = 1
            if i < w.count, let k = InstantParser.tabCounts[w[i]] { n = k; i += 1 }
            var app: String?
            var middle = Array(w[i..<(w.count - 1)]).filter { !["new", "more", "browser", "blank", "empty"].contains($0) }
            if middle.first == "of" { middle.removeFirst() }
            if !middle.isEmpty { app = middle.joined(separator: " ") }
            if n >= 1 && n <= 6, middle.count <= 3 {
                var out: [Command] = []
                if let app {
                    guard let a = resolveApp(app) else { return nil }
                    out.append(.open(a))
                }
                out += Array(repeating: Command.press(["cmd", "t"]), count: n)
                return out
            }
        }

        // Windows.
        for v in ["minimise", "minimize", "minimise this", "minimize this", "minimise this window", "minimize this window",
                  "minimise the window", "minimize the window", "minimise it", "minimize it", "minimise the current window",
                  "minimize the current window"] where key == v { return [.windows(.minimize)] }
        for v in ["minimise this app", "minimize this app", "minimise this application", "minimize this application",
                  "minimise the app", "minimize the app", "minimise the application", "minimize the application",
                  "hide this app", "hide this application", "hide the app", "hide it", "hide this", "hide", "hide this window"] where key == v {
            return [.windows(.hide(nil))]
        }
        for v in ["hide ", "minimise ", "minimize "] {
            if let rest = Norm.drop(prefix: v, from: key), let a = resolveApp(InstantParser.stripArticles(rest)) { return [.windows(.hide(a))] }
        }
        for v in ["maximise the first window", "maximize the first window", "maximise this window", "maximize this window",
                  "maximise the window", "maximize the window", "maximise it", "maximize it", "maximise the current window",
                  "maximize the current window", "make it bigger", "make the window bigger", "make this window bigger",
                  "make it full size", "make the window full size"] where key == v {
            return [.windows(.maximize)]
        }
        // "maximise the left window", "make the right one full screen".
        for (v, left) in [("maximise the left window", true), ("maximize the left window", true), ("maximise the right window", false),
                          ("maximize the right window", false), ("maximise the left one", true), ("maximize the left one", true),
                          ("maximise the right one", false), ("maximize the right one", false), ("make the left window bigger", true),
                          ("make the right window bigger", false), ("make the left one full screen", true), ("make the right one full screen", false),
                          ("maximise the second window", false), ("maximize the second window", false)] where key == v {
            return [.windows(.maximizeSide(left))]
        }
        // "make two separate windows for edge", "two edge windows", "open edge in two separate windows".
        if key.contains("two") && (key.contains("windows") || key.contains("window")) && !key.contains("side by side") {
            var app: String?
            for sep in [" for ", " of ", " in "] {
                if let r = key.range(of: sep, options: .backwards) {
                    let tail = String(key[r.upperBound...])
                    if let a = resolveApp(InstantParser.stripArticles(tail)) { app = a; break }
                }
            }
            if app == nil {
                for word in ["edge", "chrome", "safari", "finder", "teams", "figma", "arc", "firefox"] where key.contains(word) {
                    app = resolveApp(word); if app != nil { break }
                }
            }
            if ["make", "open", "create", "two", "give", "get"].contains(where: { key.hasPrefix($0) }) { return [.windows(.sideBySide(app))] }
        }
        return nil
    }
}
