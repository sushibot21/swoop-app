import Foundation
import CoreGraphics

/// Questions about what is on screen ("how many subscribers does this channel have?"), answered the way Skydive does:
/// the place the answer comes from gets a box, and the answer sits under it in a large label. Nothing is clicked.
/// The screen goes to the model as text read from Accessibility, never as a picture.
public enum Answer {
    public static let system = """
    You answer the user's question about what is on their Mac screen, using the screen text listed below (one element per line: #ID kind "text" @x,y size).
    Reply with command lines only, one per line, then done:
    label #ID "answer"   a short answer, at most 12 words, shown under the element the answer comes from (that element gets a box).
                         Pick the smallest element that holds the answer (the "63M subscribers" text, not the whole header).
    box #ID              for "where is ..." / "show me ...": just mark it, no words
    note "answer"        only when no single element holds the answer: one or two sentences, at most 30 words
    done
    Rules:
    - Use the listed text and, when a screenshot is attached, what you can see in it. If the screen does not show the answer, write note "I can't see that on screen" and then done.
    - Say numbers the way a person would: "63M subscribers" becomes "63 million subscribers".
    - For "how do I ..." questions, label the control to use with what to do, for example label #12 "Click Export, then PNG".
    - If this is not a question to you about the screen (people talking to each other, a song lyric), write done and nothing else.
    - Never click, type or open anything. One label (or one note), then done.
    """

    /// Added to the turn when a screenshot is attached.
    public static func visionNote(grid: Bool) -> String {
        var s = "A screenshot of this window is attached. Pink numbers on it are the #IDs in the list. "
        s += "Use the picture for what the text cannot tell (images, colours, shapes, layout), then answer with the pink number "
        s += "of the thing, or of the word written on it (a black chip that says Lenovo: the number on Lenovo). Never guess pixel positions when there is a number."
        if grid {
            s += " Only for a thing with no number and no numbered word on it (a coloured panel, a shape, part of a picture): give its centre "
            s += "as X Y, each from 0 to 1000 across and down the whole picture: label X Y \"answer\" or box X Y."
        }
        return s
    }

    /// "where is the dark screen" / "where's the export button" / "show me where the logo is": the thing asked for.
    public static func whereTarget(_ text: String) -> String? {
        let t = Norm.text(text)
        for p in ["where is the ", "where is ", "wheres the ", "wheres ", "where are the ", "where are ", "show me where the ", "show me where ",
                  "point to the ", "point at the ", "find the "] {
            if let rest = Norm.drop(prefix: p, from: t) {
                var r = Norm.trim(rest)
                for tail in [" is", " are", " on this page", " on the screen", " on screen", " here"] where r.hasSuffix(tail) { r = String(r.dropLast(tail.count)) }
                return r.isEmpty ? nil : r
            }
        }
        return nil
    }

    static let starts: Set<String> = ["what", "whats", "how", "why", "who", "whos", "when", "which", "is", "are", "does", "do", "did",
                                      "can", "could", "should", "tell", "summarize", "summarise", "describe", "explain", "read", "count"]

    /// A question about the screen, not a request to do something. "Where is X" stays with the instant pointer.
    public static func isQuestion(_ text: String) -> Bool {
        let t = Norm.text(text)
        guard let first = t.split(separator: " ").first.map(String.init) else { return false }
        if first == "where" { return false }
        if starts.contains(first) {
            // "Can you open Mail" and "do the dishes" are requests.
            if ["can", "could", "do", "did"].contains(first) {
                let w = t.split(separator: " ").map(String.init)
                if w.count > 1, w[1] == "you" || w[1] == "u" { return text.trimmingCharacters(in: .whitespaces).hasSuffix("?") && !w.dropFirst(2).contains(where: actionVerbs.contains) }
            }
            return true
        }
        return text.trimmingCharacters(in: .whitespaces).hasSuffix("?")
    }

    static let actionVerbs: Set<String> = ["open", "close", "click", "type", "send", "play", "search", "find", "go", "make", "draw", "write", "delete", "move", "start", "stop"]

    /// The screen's text for the model: everything with words, the parts that share words with the question first,
    /// cut to `limit` and put back in reading order.
    public static func screen(_ els: [Element], question: String, limit: Int = 260, include: Set<Int> = []) -> String {
        let words = Set(Norm.text(question).split(separator: " ").map(String.init).filter { $0.count >= 3 })
        var seen = Set<String>()
        let shown = els.filter { e in
            let s = text(e)
            guard !s.isEmpty, e.frame.width > 0, e.frame.height > 0 else { return false }
            return seen.insert("\(s)|\(Int(e.frame.midX / 8))|\(Int(e.frame.midY / 8))").inserted
        }
        func score(_ e: Element) -> Double {
            var s = e.kind == .text ? 1.0 : 0.6
            for t in Norm.text(text(e)).split(separator: " ").map(String.init) where t.count >= 3 {
                if words.contains(t) { s += 3 } else if t.count >= 4, words.contains(where: { $0.hasPrefix(t) || t.hasPrefix($0) }) { s += 1.5 }
            }
            if text(e).contains(where: \.isNumber) { s += 0.5 }
            if include.contains(e.id) { s += 100 }   // numbered on the screenshot: always listed
            return s
        }
        let top = shown.count <= limit ? shown : shown.map { ($0, score($0)) }.sorted { $0.1 > $1.1 }.prefix(limit).map(\.0)
        let ordered = top.sorted { a, b in
            let ra = Int(a.frame.minY / 12), rb = Int(b.frame.minY / 12)
            return ra != rb ? ra < rb : a.frame.minX < b.frame.minX
        }
        return ordered.map { e in
            "#\(e.id) \(Prompt.kindName(e)) \"\(Prompt.esc(text(e), 140))\" @\(Int(e.frame.minX)),\(Int(e.frame.minY)) \(Int(e.frame.width))x\(Int(e.frame.height))"
        }.joined(separator: "\n")
    }

    static func text(_ e: Element) -> String {
        if e.isSecure { return e.label }
        var parts = [e.label]
        if !e.value.isEmpty, e.value != e.label, e.kind != .text { parts.append(e.value) }
        if e.label.isEmpty, !e.placeholder.isEmpty { parts.append(e.placeholder) }
        return parts.filter { !$0.isEmpty }.joined(separator: " = ")
    }

    public static func turn(question: String, app: String, window: String, elements els: [Element], memory: String? = nil, limit: Int = 260,
                            include: Set<Int> = []) -> String {
        var s = "Question: \(question)\nFront app: \(app). Window: \(window)\n"
        if let memory, !memory.isEmpty { s += "What the user asked Swoop to remember:\n\(memory)\n" }
        let list = screen(els, question: question, limit: limit, include: include)
        s += "Screen text:\n" + (list.isEmpty ? "(none readable)" : list)
        return s
    }
}
