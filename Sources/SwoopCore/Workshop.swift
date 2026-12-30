import Foundation

/// What a design workshop needs from a voice agent: sticky notes on a FigJam board, notes taken while people talk, and
/// sharing the screen in a meeting.
extension InstantParser {
    /// "add a sticky saying user research first", "add stickies: onboarding, pricing and support", "sticky note: ideas".
    static func stickies(_ raw: String) -> [Command]? {
        let key = Norm.text(raw)
        // An empty sticky, open for typing ("make a post it here": where the mouse is).
        let here = key.hasSuffix(" here") || key.hasSuffix(" over here") || key.hasSuffix(" right here")
        var bare = key
        for t in [" right here", " over here", " here", " on the board", " please"] where bare.hasSuffix(t) { bare = String(bare.dropLast(t.count)) }
        let empties = ["add a sticky note", "add a sticky", "make a sticky note", "make a sticky", "bring a sticky note", "bring a sticky",
                       "put a sticky note", "put a sticky", "new sticky note", "new sticky", "create a sticky note", "create a sticky",
                       "make a post it", "add a post it", "put a post it", "bring a post it", "new post it", "a post it", "post it",
                       "a sticky note", "sticky note", "make a post it note", "add a post it note", "add another sticky", "another sticky note",
                       "one more sticky", "add one more sticky note"]
        if empties.contains(bare) { return [here ? .stickyHere("") : .sticky([""])] }
        // "write user research on the sticky": the words go into the sticky being written.
        for tail in [" on the sticky note", " on the sticky", " on this sticky", " on the post it", " inside of it", " inside it", " in it", " on it",
                     " in the sticky note", " in the sticky", " inside the sticky note", " inside the sticky", " in there", " inside of the sticky note"] {
            for lead in ["write ", "type ", "put "] where key.hasPrefix(lead) && key.hasSuffix(tail) {
                let words = Norm.trim(String(Norm.trim(raw).dropFirst(lead.count).dropLast(tail.count)))
                return words.isEmpty ? [.about("whatToWrite")] : [.type(words, into: nil)]
            }
        }
        if ["write on the sticky note", "write on the sticky", "write on it", "type on the sticky note", "write something on it"].contains(key) {
            return [.about("whatToWrite")]
        }
        // "stickies: A, B" and "sticky note: ideas": the colon after the opening words reads as a space.
        var s = Norm.trim(raw)
        if let c = s.firstIndex(of: ":"), s.distance(from: s.startIndex, to: c) < 28 { s.replaceSubrange(c...c, with: " ") }
        s = s.replacingOccurrences(of: "  ", with: " ")
        let low = s.lowercased()
        let leads = ["add a sticky note saying ", "add a sticky note that says ", "add a sticky note with ", "add a sticky note for ",
                     "add a sticky note ", "add a sticky saying ", "add a sticky that says ", "add a sticky with ", "add a sticky for ",
                     "add a sticky ", "add sticky notes ", "add stickies ", "add sticky ", "put a sticky saying ", "put a sticky note saying ",
                     "put up a sticky saying ", "make a sticky saying ", "make a sticky note saying ", "create a sticky saying ",
                     "create a sticky note saying ", "new sticky ", "sticky note ", "sticky ", "stickies "]
        for lead in leads where low.hasPrefix(lead) {
            var rest = String(s.dropFirst(lead.count)).trimmingCharacters(in: CharacterSet(charactersIn: " :,.-\u{2014}"))
            for w in ["saying ", "that says ", "with ", "for ", "for: "] where rest.lowercased().hasPrefix(w) { rest = String(rest.dropFirst(w.count)) }
            rest = rest.trimmingCharacters(in: CharacterSet(charactersIn: " :\"\u{201C}\u{201D}"))
            for tail in [" on the board", " on the figjam", " in figjam", " on figjam", " to the board"] where rest.lowercased().hasSuffix(tail) {
                rest = String(rest.dropLast(tail.count))
            }
            guard !rest.isEmpty else { return nil }
            // Several at once: "stickies: A, B and C" (only the plural form splits; one sticky keeps its commas).
            let plural = lead.contains("stickies") || lead.contains("sticky notes")
            let parts = plural ? rest.replacingOccurrences(of: " and ", with: ", ").split(separator: ",").map { Norm.trim(String($0)) }.filter { !$0.isEmpty } : [rest]
            return [.sticky(Array(parts.prefix(12)))]
        }
        return nil
    }

    static let noteStartPhrases: Set<String> = ["start taking notes", "take notes", "take notes for me", "start notes", "start a note",
                                                "start note taking", "begin taking notes", "note mode", "take meeting notes",
                                                "start taking meeting notes", "take notes of this", "take notes of this meeting"]
    static let noteStopPhrases: Set<String> = ["stop taking notes", "stop notes", "stop note taking", "end notes", "stop the notes",
                                               "that s all for notes", "done taking notes", "finish notes", "stop taking meeting notes"]
    static let noteShowPhrases: Set<String> = ["show my notes", "open my notes", "show the notes", "open the notes", "show notes",
                                               "open notes from today", "show me my notes", "show me the notes"]

    /// "take a note that we pick option B", "note down: budget is 40k", start/stop taking notes, show my notes.
    static func notes(_ raw: String) -> [Command]? {
        let key = Norm.text(raw)
        if noteStartPhrases.contains(key) { return [.note("start", "")] }
        if noteStopPhrases.contains(key) { return [.note("stop", "")] }
        if noteShowPhrases.contains(key) { return [.note("show", "")] }
        var s = Norm.trim(raw)
        if let c = s.firstIndex(of: ":"), s.distance(from: s.startIndex, to: c) < 22 { s.replaceSubrange(c...c, with: " ") }
        s = s.replacingOccurrences(of: "  ", with: " ")
        let low = s.lowercased()
        for lead in ["take a note that ", "take a note saying ", "take a note: ", "take a note ", "make a note that ", "make a note: ",
                     "make a note ", "note that ", "note down that ", "note down: ", "note down ", "jot down that ", "jot down ",
                     "write down that ", "write down: ", "write down ", "add to my notes that ", "add to my notes: ", "add to my notes ",
                     "add to the notes ", "put in my notes ", "note: "] where low.hasPrefix(lead) {
            let rest = String(s.dropFirst(lead.count)).trimmingCharacters(in: CharacterSet(charactersIn: " :,\"\u{201C}\u{201D}"))
            if !rest.isEmpty { return [.note("add", rest)] }
        }
        return nil
    }

    /// "share my screen", "share this window", "share my Figma window", "present my screen", "stop sharing".
    static func screenShare(_ raw: String) -> [Command]? {
        let key = Norm.text(raw)
        if ["stop sharing", "stop sharing my screen", "stop sharing the screen", "stop presenting", "stop the share",
            "stop screen sharing", "end the share", "end screen share", "unshare", "stop sharing screen"].contains(key) {
            return [.share("stop")]
        }
        let screen: Set<String> = ["share my screen", "share the screen", "share screen", "share my whole screen", "share my entire screen",
                                   "share the whole screen", "share the entire screen", "present my screen", "start sharing my screen",
                                   "start screen sharing", "screen share", "start sharing", "share my desktop", "present"]
        if screen.contains(key) { return [.share("screen")] }
        if ["share this window", "share my window", "share the window", "present this window", "share this app"].contains(key) { return [.share("window")] }
        for lead in ["share my ", "share the ", "present my ", "present the ", "share "] where key.hasPrefix(lead) {
            var rest = String(key.dropFirst(lead.count))
            for tail in [" window", " app", " screen", " file", " deck", " board"] where rest.hasSuffix(tail) { rest = String(rest.dropLast(tail.count)) }
            let words = rest.split(separator: " ")
            // "share my Figma window", "present the deck in Keynote" stay short; longer is a sentence, not a share.
            if !rest.isEmpty, words.count <= 3, !["it", "this", "that", "link", "a link", "the link", "location", "file"].contains(rest) { return [.share(rest)] }
        }
        return nil
    }

    /// "make a new FigJam file", "new FigJam board", "make a new file" (with Figma in front): Figma's own New buttons.
    static func figmaNew(_ raw: String, figmaFront: Bool) -> [Command]? {
        var k = Norm.text(raw)
        for lead in ["can you ", "please ", "could you ", "and "] where k.hasPrefix(lead) { k = String(k.dropFirst(lead.count)) }
        let verbs = ["make a new ", "create a new ", "open a new ", "start a new ", "new ", "make a ", "create a ", "start a "]
        for v in verbs where k.hasPrefix(v) {
            let rest = String(k.dropFirst(v.count))
            for (kind, names) in [("figjam", ["figjam file", "figjam board", "figjam", "board", "whiteboard"]),
                                  ("slides", ["slides file", "slides deck", "slide deck", "figma slides", "slides"]),
                                  ("design", ["design file", "figma file", "file", "design"])] {
                for n in names where rest == n || rest == n + " in figma" || rest == n + " on figma" {
                    // Plain "new file" / "board" / "slides" only mean Figma's when Figma is in front.
                    if !(n.contains("figjam") || n.contains("figma") || rest.hasSuffix("figma")) && !figmaFront { continue }
                    return [.figmaNew(kind)]
                }
            }
        }
        return nil
    }

    /// "on the right side you'll see FigJam, click on it", "there's a Share button, press it": click the thing named.
    static func seeThenClick(_ raw: String) -> String? {
        let k = Norm.text(raw)
        for tail in [" click on it", " click it", " click on that", " click that", " press it", " press that", " tap it", " tap on it", " open it", " select it"] where k.hasSuffix(tail) {
            let body = String(k.dropLast(tail.count))
            for marker in [" you ll see ", " you will see ", " you see ", " you can see ", " there s a ", " there is a ", " there s ", " there is ", " see "] {
                let padded = " " + body + " "
                guard let r = padded.range(of: marker, options: .backwards) else { continue }
                var thing = String(padded[r.upperBound...]).trimmingCharacters(in: .whitespaces)
                for t in [" on the right", " on the left", " at the top", " at the bottom", " on top", " button", " and", " so"] where thing.hasSuffix(t) {
                    thing = String(thing.dropLast(t.count))
                }
                for a in ["the ", "a ", "an "] where thing.hasPrefix(a) { thing = String(thing.dropFirst(a.count)) }
                if !thing.isEmpty, thing.split(separator: " ").count <= 5 { return thing }
            }
        }
        return nil
    }

    // MARK: FigJam's tools

    /// FigJam's toolbar by what people call each tool.
    public static let figjamTools: [String: String] = [
        "select": "select tool", "select tool": "select tool", "pointer": "select tool", "move tool": "select tool", "cursor": "select tool",
        "hand": "hand tool", "hand tool": "hand tool", "pan": "hand tool",
        "marker": "marker", "pen": "marker", "highlighter": "marker", "drawing tool": "marker", "draw tool": "marker", "eraser": "marker",
        "sticky": "sticky note", "sticky note": "sticky note", "post it": "sticky note",
        "shapes": "shapes and connectors", "shape": "shapes and connectors", "shape tool": "shapes and connectors", "connector": "shapes and connectors",
        "connectors": "shapes and connectors", "lines": "shapes and connectors",
        "text": "text", "text tool": "text", "section": "section", "section tool": "section", "table": "table", "spec": "spec",
        "stamp": "stamp", "stamps": "stamp", "comment": "comment", "comments": "comment", "actions": "actions",
        "widgets": "widgets", "stickers": "widgets", "templates": "widgets",
    ]
    public static let figjamShapes: [String: String] = [
        "square": "Square", "rectangle": "Square", "box": "Square", "circle": "Ellipse", "ellipse": "Ellipse", "oval": "Ellipse",
        "diamond": "Diamond", "triangle": "Triangle", "upside down triangle": "Downward-pointing triangle",
        "rounded rectangle": "Rounded rectangle", "pill": "Rounded rectangle", "cylinder": "Cylinder", "database": "Cylinder",
    ]
    public static let figjamStamps: [String: String] = [
        "thumbs up": "Thumbs up", "thumbs down": "Thumbs down", "like": "Thumbs up", "star": "Star", "heart": "Heart",
        "question": "Question", "question mark": "Question", "dot": "Dot", "plus one": "Plus one", "+1": "Plus one", "profile": "Profile",
    ]

    /// FigJam by voice, with Figma in front: pick a tool, add a shape, text, section or table, connect two things,
    /// stamp or comment on something.
    static func figjam(_ raw: String) -> [Command]? {
        var k = Norm.text(raw)
        for lead in ["can you ", "please ", "could you ", "now "] where k.hasPrefix(lead) { k = String(k.dropFirst(lead.count)) }
        let words = Norm.trim(raw)
        func after(_ lead: String) -> String? { k.hasPrefix(lead) ? Norm.trim(String(k.dropFirst(lead.count))) : nil }
        func text(_ marker: [String]) -> String? {
            // The words as said (keeps capitals): after "saying" / "that says" / "called" / "with".
            let low = words.lowercased()
            for m in marker { if let r = low.range(of: m) { let t = Norm.trim(String(words[r.upperBound...])).trimmingCharacters(in: CharacterSet(charactersIn: "\"\u{201C}\u{201D}.")); if !t.isEmpty { return t } } }
            return nil
        }
        // Pick a tool: "use the marker", "select the hand tool", "switch to the stamp tool".
        for v in ["use the ", "use ", "select the ", "pick the ", "grab the ", "switch to the ", "take the ", "open the ", "choose the "] {
            if var rest = after(v) {
                for t in [" tool"] where rest.hasSuffix(t) && figjamTools[rest] == nil { rest = String(rest.dropLast(t.count)) }
                if let tool = figjamTools[rest] { return [.figjam("tool", [tool])] }
            }
        }
        // Shapes: "add a circle", "draw a diamond saying decide", "make a square that says start".
        for v in ["add a ", "add an ", "draw a ", "draw an ", "make a ", "make an ", "create a ", "create an ", "put a ", "put an ", "insert a ", "add some ", "add ", "insert "] {
            guard let rest = after(v) else { continue }
            for (name, shape) in figjamShapes.sorted(by: { $0.key.count > $1.key.count }) where rest == name || rest.hasPrefix(name + " ") || rest.hasPrefix(name + " shape") {
                return [.figjam("shape", [shape] + (text([" saying ", " that says ", " with the text ", " with text ", " with ", " called "]).map { [$0] } ?? []))]
            }
            if rest.hasPrefix("text") || rest.hasPrefix("text box") || rest.hasPrefix("label") {
                if let t = text([" saying ", " that says ", " with ", ": "]) { return [.figjam("text", [t])] }
                return [.figjam("text", [])]
            }
            if rest.hasPrefix("section") || rest.hasPrefix("frame") {
                return [.figjam("section", text([" called ", " named ", " titled ", " saying "]).map { [$0] } ?? [])]
            }
            if rest == "table" || rest.hasPrefix("table ") { return [.figjam("table", [])] }
        }
        // Connect two things on the board by their words: "connect onboarding to pricing", "draw an arrow from A to B".
        for v in ["connect ", "link ", "draw a connector from ", "draw an arrow from ", "draw a line from ", "add an arrow from ", "add a connector from "] {
            guard let rest = after(v) else { continue }
            for sep in [" to ", " and ", " with "] {
                if let r = rest.range(of: sep) {
                    let a = Norm.trim(String(rest[..<r.lowerBound])).replacingOccurrences(of: "the ", with: "")
                    let b = Norm.trim(String(rest[r.upperBound...])).replacingOccurrences(of: "the ", with: "")
                    if !a.isEmpty, !b.isEmpty { return [.figjam("connect", [a, b])] }
                }
            }
        }
        // Stamps: "stamp a thumbs up on pricing", "put a star on support", "add a heart stamp on ideas".
        for v in ["stamp a ", "stamp an ", "put a ", "add a ", "give "] {
            guard let rest = after(v) else { continue }
            for (name, stamp) in figjamStamps.sorted(by: { $0.key.count > $1.key.count }) where rest.hasPrefix(name) {
                var tail = String(rest.dropFirst(name.count))
                for t in [" stamp", " sticker"] where tail.hasPrefix(t) { tail = String(tail.dropFirst(t.count)) }
                let on = tail.hasPrefix(" on ") ? Norm.trim(String(tail.dropFirst(4))).replacingOccurrences(of: "the ", with: "") : ""
                if v != "put a " || !on.isEmpty || tail.hasPrefix(" stamp") || tail.isEmpty { return [.figjam("stamp", [stamp] + (on.isEmpty ? [] : [on]))] }
            }
        }
        // Comments: "comment looks good on pricing", "add a comment saying ship it".
        if let rest = after("comment ") {
            if let r = rest.range(of: " on ", options: .backwards) {
                return [.figjam("comment", [Norm.trim(String(rest[..<r.lowerBound])), Norm.trim(String(rest[r.upperBound...])).replacingOccurrences(of: "the ", with: "")])]
            }
            return [.figjam("comment", [rest])]
        }
        if k.hasPrefix("add a comment") || k.hasPrefix("leave a comment"), let t = text([" saying ", " that says ", ": "]) { return [.figjam("comment", [t])] }
        return nil
    }
}

