import Foundation

/// Everyday chores Skydive is known for, as instant phrases: Finder housekeeping, Apple Shortcuts, handing a question
/// to ChatGPT or Claude, how fast Swoop acts, and watching for something to happen.
extension InstantParser {
    // MARK: Finder

    /// File kinds by what people call them. Screenshots and screen recordings go by their name, the rest by extension.
    public static let choreKinds: [(name: String, folder: String, exts: Set<String>)] = [
        ("screenshots", "Screenshots", []),
        ("screen recordings", "Screen Recordings", []),
        ("pdfs", "PDFs", ["pdf"]),
        ("images", "Images", ["jpg", "jpeg", "png", "heic", "gif", "webp", "tiff", "tif", "bmp", "svg", "avif"]),
        ("videos", "Videos", ["mov", "mp4", "m4v", "avi", "mkv", "webm"]),
        ("documents", "Documents", ["doc", "docx", "pages", "txt", "rtf", "md", "odt"]),
        ("spreadsheets", "Spreadsheets", ["xls", "xlsx", "numbers", "csv", "tsv"]),
        ("presentations", "Presentations", ["ppt", "pptx", "key", "potx"]),
        ("audio", "Audio", ["mp3", "wav", "m4a", "aiff", "aif", "flac", "aac"]),
        ("archives", "Archives", ["zip", "dmg", "rar", "7z", "tar", "gz", "pkg"]),
        ("design files", "Design Files", ["fig", "sketch", "psd", "ai", "xd", "aep", "riv", "lottie"]),
    ]
    static let kindWords: [String: String] = [
        "pdf": "pdfs", "pdfs": "pdfs", "image": "images", "images": "images", "photo": "images", "photos": "images", "picture": "images",
        "pictures": "images", "pngs": "images", "jpgs": "images", "screenshot": "screenshots", "screenshots": "screenshots",
        "screen recording": "screen recordings", "screen recordings": "screen recordings", "video": "videos", "videos": "videos",
        "movies": "videos", "document": "documents", "documents": "documents", "docs": "documents", "word files": "documents",
        "spreadsheet": "spreadsheets", "spreadsheets": "spreadsheets", "sheets": "spreadsheets", "excel files": "spreadsheets",
        "presentation": "presentations", "presentations": "presentations", "decks": "presentations", "slides": "presentations",
        "powerpoints": "presentations", "audio": "audio", "audio files": "audio", "music": "audio", "songs": "audio",
        "zip files": "archives", "zips": "archives", "archives": "archives", "installers": "archives", "dmgs": "archives",
        "design files": "design files", "figma files": "design files",
    ]
    static let chorePlaces: [String: String] = [
        "desktop": "desktop", "my desktop": "desktop", "the desktop": "desktop", "downloads": "downloads", "my downloads": "downloads",
        "the downloads": "downloads", "downloads folder": "downloads", "the downloads folder": "downloads", "my downloads folder": "downloads",
        "documents": "documents", "my documents": "documents", "the documents folder": "documents", "home": "home", "my home folder": "home",
        "here": "here", "this folder": "here", "in here": "here",
    ]

    /// Where, from the end of a phrase: "… on my desktop", "… in downloads", "… here". Returns the rest and the place.
    static func trailingPlace(_ s: String) -> (String, String?) {
        for lead in [" on ", " in ", " into ", " inside ", " from ", " at "] {
            if let r = s.range(of: lead, options: .backwards) {
                let tail = String(s[r.upperBound...])
                if let p = chorePlaces[tail] { return (String(s[..<r.lowerBound]), p) }
            }
        }
        if s.hasSuffix(" here") { return (String(s.dropLast(5)), "here") }
        return (s, nil)
    }

    static func names(_ list: String) -> [String] {
        list.replacingOccurrences(of: " and ", with: ", ").split(separator: ",")
            .map { Norm.trim(String($0)).trimmingCharacters(in: CharacterSet(charactersIn: "\"\u{201C}\u{201D}'")) }
            .filter { !$0.isEmpty && $0.count <= 60 }
    }

    /// "make a folder called Invoices on my desktop", "make Invoices, Photos and Notes folders", "move the PDFs in downloads
    /// into Invoices", "tidy up my desktop", "sort my downloads by type".
    static func finderChores(_ raw: String) -> [Command]? {
        let s = Norm.trim(raw).trimmingCharacters(in: CharacterSet(charactersIn: ".!?"))
        let low = s.lowercased()
        // Tidy a folder by kind.
        for lead in ["tidy up ", "tidy ", "clean up ", "organize ", "organise ", "sort out ", "sort "] where low.hasPrefix(lead) {
            var rest = String(low.dropFirst(lead.count))
            for tail in [" by type", " by kind", " into folders", " by file type", " into folders by type"] where rest.hasSuffix(tail) { rest = String(rest.dropLast(tail.count)) }
            for pre in ["the files on ", "the files in ", "the files ", "files on ", "files in "] where rest.hasPrefix(pre) { rest = String(rest.dropFirst(pre.count)) }
            if let p = chorePlaces[rest] { return [.fileOp("tidy", p, [])] }
        }
        // New folders.
        for lead in ["make a new folder called ", "make a folder called ", "make a folder named ", "create a folder called ", "create a folder named ",
                     "create a new folder called ", "new folder called ", "new folder named ", "make a new folder named ", "add a folder called "] where low.hasPrefix(lead) {
            let (rest, place) = trailingPlace(String(s.dropFirst(lead.count)))
            let n = names(rest)
            if !n.isEmpty { return [.fileOp("mkdir", place ?? "", Array(n.prefix(1)))] }
        }
        for lead in ["make folders called ", "make folders named ", "create folders called ", "create folders named ", "make folders ", "create folders "] where low.hasPrefix(lead) {
            let (rest, place) = trailingPlace(String(s.dropFirst(lead.count)))
            let n = names(rest)
            if !n.isEmpty { return [.fileOp("mkdir", place ?? "", Array(n.prefix(12)))] }
        }
        // "make Invoices, Photos and Notes folders (on my desktop)".
        if low.hasPrefix("make ") || low.hasPrefix("create ") {
            let body = String(s.dropFirst(low.hasPrefix("make ") ? 5 : 7))
            let (rest, place) = trailingPlace(body)
            for tail in [" folders", " folder"] where rest.lowercased().hasSuffix(tail) {
                let n = names(String(rest.dropLast(tail.count)))
                if !n.isEmpty, !n.contains(where: { ["a", "a new", "new", "the", "some"].contains($0.lowercased()) }) {
                    return [.fileOp("mkdir", place ?? "", Array(n.prefix(12)))]
                }
            }
        }
        // Move files of a kind into a folder: "move the PDFs in downloads into Invoices", "put my screenshots into a Screenshots folder".
        for lead in ["move all the ", "move all my ", "move all ", "move the ", "move my ", "put all the ", "put the ", "put my ", "put all my "] where low.hasPrefix(lead) {
            let body = String(s.dropFirst(lead.count))
            guard let to = body.range(of: " into ", options: [.caseInsensitive, .backwards]) ?? body.range(of: " to ", options: [.caseInsensitive, .backwards]) else { continue }
            let what = String(body[..<to.lowerBound]).lowercased()
            var dest = Norm.trim(String(body[to.upperBound...]))
            for pre in ["a folder called ", "a folder named ", "a new folder called ", "the folder called ", "the ", "a new ", "a ", "my "] where dest.lowercased().hasPrefix(pre) {
                dest = String(dest.dropFirst(pre.count))
            }
            if dest.lowercased().hasSuffix(" folder") { dest = String(dest.dropLast(7)) }
            dest = dest.trimmingCharacters(in: CharacterSet(charactersIn: "\"\u{201C}\u{201D}' "))
            let (kindPart, place) = trailingPlace(what)
            var kind = kindPart
            for pre in ["files that are ", "the "] where kind.hasPrefix(pre) { kind = String(kind.dropFirst(pre.count)) }
            if kind.hasSuffix(" files"), kindWords[kind] == nil { kind = String(kind.dropLast(6)) }
            if let k = kindWords[kind], !dest.isEmpty, dest.count <= 60, chorePlaces[dest.lowercased()] == nil {
                return [.fileOp("move", place ?? "", [k, dest])]
            }
        }
        return nil
    }

    // MARK: Shortcuts, assistants, pace, watching

    /// "run my Morning shortcut", "run the shortcut called Log water".
    static func shortcutRun(_ raw: String) -> [Command]? {
        let s = Norm.trim(raw).trimmingCharacters(in: CharacterSet(charactersIn: ".!?"))
        let low = s.lowercased()
        for lead in ["run the shortcut called ", "run the shortcut named ", "run shortcut ", "run the shortcut ", "start the shortcut "] where low.hasPrefix(lead) {
            let name = Norm.trim(String(s.dropFirst(lead.count))).trimmingCharacters(in: CharacterSet(charactersIn: "\"\u{201C}\u{201D}"))
            if !name.isEmpty { return [.shortcut(name)] }
        }
        for lead in ["run my ", "run the ", "start my ", "run "] where low.hasPrefix(lead) && low.hasSuffix(" shortcut") {
            let name = Norm.trim(String(s.dropFirst(lead.count).dropLast(9)))
            if !name.isEmpty, name.split(separator: " ").count <= 6 { return [.shortcut(name)] }
        }
        return nil
    }

    static let assistants: [String: String] = ["chatgpt": "ChatGPT", "chat gpt": "ChatGPT", "claude": "Claude", "gemini": "Gemini",
                                                "copilot": "Copilot", "perplexity": "Perplexity"]

    /// "ask ChatGPT for three names for a coffee shop", "ask Claude how to center a div": the assistant, then the question.
    public static func askAssistant(_ raw: String) -> [Command]? {
        let s = Norm.trim(raw)
        let low = s.lowercased()
        guard low.hasPrefix("ask ") else { return nil }
        for (key, app) in assistants.sorted(by: { $0.key.count > $1.key.count }) where low.hasPrefix("ask " + key + " ") {
            var q = String(s.dropFirst(4 + key.count + 1))
            for pre in ["to ", "about ", "for ", ": ", "- "] where q.lowercased().hasPrefix(pre) { q = String(q.dropFirst(pre.count)) }
            q = Norm.trim(q)
            guard q.split(separator: " ").count >= 2 else { return nil }
            return [.ask(app, q)]
        }
        return nil
    }

    /// "go slower" / "be more deliberate", "normal speed", "go faster": how quickly Swoop moves between steps.
    static func paceSetting(_ raw: String) -> [Command]? {
        let k = Norm.text(raw)
        if ["go slower", "slow down", "be more deliberate", "deliberate mode", "act slowly", "go slow", "slower please", "take it slow",
            "slow mode", "deliberate speed", "work slower", "work slowly"].contains(k) { return [.setting("pace", "deliberate")] }
        if ["normal speed", "balanced speed", "regular speed", "go normal speed", "balanced mode", "medium speed"].contains(k) { return [.setting("pace", "balanced")] }
        if ["go faster", "speed up", "full speed", "fast mode", "go fast", "faster please", "work faster", "max speed"].contains(k) { return [.setting("pace", "fast")] }
        return nil
    }

    /// "tell me when Mira replies", "let me know when the export is done", "watch for a message from Sara", "stop watching".
    static func watchFor(_ raw: String) -> [Command]? {
        let k = Norm.text(raw)
        if ["stop watching", "stop looking out", "cancel the watch", "stop the watch", "never mind the watch", "stop keeping an eye out"].contains(k) {
            return [.watch("")]
        }
        let s = Norm.trim(raw).trimmingCharacters(in: CharacterSet(charactersIn: ".!?"))
        let low = s.lowercased()
        for lead in ["tell me when ", "let me know when ", "notify me when ", "ping me when ", "alert me when ", "watch for ", "keep an eye out for ",
                     "keep a lookout for ", "keep an eye on ", "look out for ", "wait for ", "watch out for "] where low.hasPrefix(lead) {
            let what = Norm.trim(String(s.dropFirst(lead.count)))
            if what.split(separator: " ").count >= 1, what.count <= 120 { return [.watch(what)] }
        }
        return nil
    }

    /// The words a watch looks for: "Mira replies" → "mira"; "a message from Sara" → "sara"; "the export is done" → "export done".
    public static func watchWords(_ what: String) -> [String] {
        let drop: Set<String> = ["a", "an", "the", "my", "me", "i", "is", "are", "gets", "get", "when", "if", "it", "new", "message", "messages",
                                 "from", "replies", "reply", "responds", "answers", "texts", "writes", "comes", "come", "in", "up", "shows",
                                 "appears", "arrives", "back", "to", "on", "of", "something", "anything", "for", "someone", "any", "has",
                                 "have", "there", "s", "chat", "email", "mail"]
        let w = Norm.text(what).split(separator: " ").map(String.init).filter { !drop.contains($0) }
        return Array(w.prefix(4))
    }

    /// A watch for any new message ("keep a lookout for messages", "tell me when I get a message").
    public static func watchesMessages(_ what: String) -> Bool {
        let w = Set(Norm.text(what).split(separator: " ").map(String.init))
        return !w.isDisjoint(with: ["message", "messages", "reply", "replies", "dm", "dms", "email", "emails", "mail", "chat", "chats", "text", "texts", "responds", "answers"])
    }

    // MARK: What the mouse points at

    /// "close this tab", "open this", "copy this": the thing under the mouse pointer.
    static func hoverCommand(_ raw: String) -> [Command]? {
        let k = Norm.text(raw)
        let map: [String: String] = [
            "close this tab": "close", "close that tab": "close",
            "open this": "open", "open that": "open", "open this one": "open", "open this file": "open", "open that file": "open",
            "open this link": "open", "open that link": "open", "play this": "open", "play this one": "open",
            "copy this": "copy", "copy that": "copy", "copy this text": "copy", "copy what i m pointing at": "copy",
            "select this": "select", "select that": "select", "pick this": "select", "pick this one": "select", "choose this": "select",
        ]
        if let a = map[k] { return [.hovered(a)] }
        return nil
    }

    /// A question about what the pointer is on: "what is this", "how much is that", "what does this button do".
    public static func pointsAtSomething(_ question: String) -> Bool {
        let w = " " + Norm.text(question) + " "
        return [" this ", " that ", " here ", " hovering ", " pointing ", " under my mouse ", " under the cursor ", " my cursor ", " my mouse "].contains { w.contains($0) }
    }
}

