import Foundation

/// Splitting one spoken request into small steps, done in order. A model writes the steps once; each step then runs
/// through the instant grammar (or the step model), knowing the overall goal.
public enum Plan {
    public static let system = """
    You split one spoken request to a Mac into the small steps a person would take, in order.

    Reply with the steps only: one per line, at most 8, no numbering, no commentary.
    Write each step as a short command in plain English, using these forms where they fit:
    open APP                         (open Microsoft Edge, open Teams)
    open SITE                        (open youtube.com)
    search for WORDS                 (in the app or site in front: search for cats)
    search for WORDS on SITE         (search for PewDiePie on YouTube; on Google, Amazon, Wikipedia, GitHub, Reddit)
    search for the latest WORDS on YouTube   (newest first)
    click the first video | click the first link | click the second result
    search for NAME in Teams         (inside an app's own search)
    message NAME "TEXT"              (open the chat with NAME in the front messaging app and type TEXT; then "send it" only if asked)
    select NAME                      (a chat, person, file or row by its name)
    type "TEXT"                      (exact words to type)
    send it                          (send what was typed)
    press cmd+t                      (a keyboard shortcut, only when nothing on screen does it)
    put APP on the left | put APP on the right | two APP windows side by side
    scroll down | go back | pause the video | turn the volume down
    read WHAT                        (find something out from the screen: read the population of Dubai on the page)
    type the result from step N      (when a later step needs what an earlier step found)
    Anything else: one short sentence saying what to do in that step.

    Each step is one thing a person does and can see happen: one app opened, one search, one click, one field filled.
    Keep the order the user said them in.

    Rules:
    - Keep the user's own words for names, searches and message text. Never invent text, names or addresses.
    - Resolve "it", "this person", "them", "that video" to what they mean, using the screen and the earlier requests.
    - Only what the user asked for. Add "send it" only if they asked to send or message someone.
    - Skip steps already true (the app is already open and in front).
    - If it is already one step, reply with that one line.
    - Write real words in every step: never copy the capital-letter placeholders above.
    - Never fill in a value nobody has found yet: write "type the result from step N" and Swoop types what step N found.
    - To search, write a search step; never type the words and press return yourself.
    """

    /// Clean model lines into steps: no bullets, numbers or empty lines; at most 8.
    public static func steps(_ lines: [String]) -> [String] {
        var out: [String] = []
        for raw in lines {
            var s = Norm.trim(raw)
            if s.hasPrefix("```") { continue }
            while let f = s.first, "-*\u{2022}>".contains(f) { s.removeFirst(); s = Norm.trim(s) }
            if let dot = s.firstIndex(where: { $0 == "." || $0 == ")" }), s[..<dot].allSatisfy(\.isNumber), !s[..<dot].isEmpty {
                s = Norm.trim(String(s[s.index(after: dot)...]))
            }
            if s.lowercased().hasPrefix("step "), let colon = s.firstIndex(of: ":") { s = Norm.trim(String(s[s.index(after: colon)...])) }
            guard !s.isEmpty, s.count <= 160 else { continue }
            out.append(s)
            if out.count == 8 { break }
        }
        return out
    }

    /// Worth planning: several requests in one sentence, or a reference to what came before ("send it to this person").
    public static func isCompound(_ text: String, parser: InstantParser) -> Bool {
        let clauses = InstantParser.clauses(InstantParser.clean(text))
        if clauses.count >= 2 { return clauses.contains { parser.parse($0) == nil } || refers(text) }
        return false
    }

    static func refers(_ text: String) -> Bool {
        let w = Set(Norm.text(text).split(separator: " ").map(String.init))
        return !w.isDisjoint(with: ["it", "this", "that", "them", "him", "her", "those", "these", "latest", "newest", "first"])
    }

    public static func turn(_ request: String, app: String, apps: [String], earlier: [String], screen: String) -> String {
        var s = "Request: \(request)\nFront app: \(app)\nOpen apps: \(apps.prefix(20).joined(separator: ", "))\n"
        if let how = Playbooks.notes(app: app, context: "", request: request) { s += "How these apps work:\n" + how + "\n" }
        if !earlier.isEmpty { s += "Earlier requests, oldest first:\n" + earlier.map { "- " + $0 }.joined(separator: "\n") + "\n" }
        if !screen.isEmpty { s += "On screen now (a few of the controls):\n" + screen + "\n" }
        return s
    }
}
