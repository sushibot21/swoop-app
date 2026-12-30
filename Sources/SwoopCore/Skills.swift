import Foundation

/// A skill: a short how-to the user writes in Markdown, so Swoop does a task their way, one step at a time.
///
///     ---
///     name: Draw a rectangle in Figma
///     when: draw a rectangle in figma, add a box in figma
///     app: Figma
///     ---
///     1. open Figma
///     2. If you see "New design file": click New design file
///     3. draw a rectangle {size}
///
/// `when` lists what people say for it; every word of one phrase must be in the request ("make", "create", "add" and
/// "draw" count as the same word; the app's name counts as said when that app is in front). Steps are Swoop requests,
/// run in order with Swoop's checks. `{size}` becomes "300x200" when a size was said ("300 by 200"), else it goes;
/// `{request}` is what was said. `If you see "X": step` does the step only when X is on screen at that moment.
public struct Skill: Equatable, Sendable {
    public var name: String
    public var phrases: [String]
    public var app: String?
    public var steps: [String]
    public var notes: String
    public var file: String

    public init(name: String, phrases: [String], app: String?, steps: [String], notes: String, file: String) {
        self.name = name; self.phrases = phrases; self.app = app; self.steps = steps; self.notes = notes; self.file = file
    }

    /// Reads a skill file; nil when it has no steps or nothing to match on.
    public static func parse(_ markdown: String, file: String) -> Skill? {
        var lines = markdown.components(separatedBy: .newlines)
        var meta: [String: String] = [:]
        var lists: [String: [String]] = [:]
        if lines.first?.trimmingCharacters(in: .whitespaces) == "---",
           let end = lines.indices.dropFirst().first(where: { lines[$0].trimmingCharacters(in: .whitespaces) == "---" }) {
            var key: String?
            for l in lines[1..<end] {
                let t = l.trimmingCharacters(in: .whitespaces)
                if t.hasPrefix("- "), let k = key { lists[k, default: []].append(unquote(String(t.dropFirst(2)))); continue }
                guard let c = t.firstIndex(of: ":") else { continue }
                let k = t[..<c].trimmingCharacters(in: .whitespaces).lowercased()
                let v = t[t.index(after: c)...].trimmingCharacters(in: .whitespaces)
                key = k
                if !v.isEmpty { meta[k] = v }
            }
            lines = Array(lines[(end + 1)...])
        }
        var name = meta["name"].map(unquote) ?? ""
        var phrases = (meta["when"].map { $0.split(whereSeparator: { $0 == "," || $0 == ";" }).map { unquote(String($0)) } } ?? []) + (lists["when"] ?? [])
        var steps: [String] = [], notes: [String] = []
        for l in lines {
            let t = l.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("# ") { if name.isEmpty { name = String(t.dropFirst(2)).trimmingCharacters(in: .whitespaces) }; continue }
            if t.hasPrefix("#") || t.isEmpty { continue }
            if t.lowercased().hasPrefix("when:") {
                phrases += t.dropFirst(5).split(whereSeparator: { $0 == "," || $0 == ";" }).map { unquote(String($0)) }
                continue
            }
            if let s = listItem(t) { steps.append(s) } else { notes.append(t) }
        }
        phrases = phrases.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if name.isEmpty { name = phrases.first ?? "" }
        guard !name.isEmpty, !steps.isEmpty else { return nil }
        if !phrases.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) { phrases.append(name) }
        return Skill(name: name, phrases: phrases, app: meta["app"].map(unquote), steps: steps, notes: notes.joined(separator: "\n"), file: file)
    }

    /// "1. x", "1) x", "- x", "* x", "- [ ] x" -> "x".
    static func listItem(_ t: String) -> String? {
        var s = Substring(t)
        if let first = s.first, first.isNumber {
            let digits = s.prefix(while: \.isNumber)
            s = s.dropFirst(digits.count)
            guard let mark = s.first, mark == "." || mark == ")" else { return nil }
            s = s.dropFirst()
        } else if s.hasPrefix("- ") || s.hasPrefix("* ") {
            s = s.dropFirst(2)
            if s.hasPrefix("[ ] ") || s.hasPrefix("[x] ") { s = s.dropFirst(4) }
        } else { return nil }
        let out = s.trimmingCharacters(in: .whitespaces)
        return out.isEmpty ? nil : out
    }

    static func unquote(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\"'\u{201C}\u{201D}"))
    }

    static let filler: Set<String> = ["a", "an", "the", "to", "on", "in", "into", "at", "for", "of", "my", "me", "please", "can", "could",
                                      "would", "will", "you", "hey", "swoop", "and", "then", "some", "this", "that", "it", "with", "i",
                                      "want", "need", "just", "now", "by", "x", "us", "our", "there", "here", "quickly"]
    static let sameVerb: [String: String] = ["make": "draw", "create": "draw", "add": "draw", "put": "draw", "insert": "draw", "place": "draw"]

    /// The words that matter, lowercased, numbers and filler left out, verbs made the same.
    static func words(_ s: String) -> [String] {
        Norm.text(s).split(separator: " ").map(String.init)
            .filter { !filler.contains($0) && Int($0) == nil }
            .map { sameVerb[$0] ?? $0 }
    }

    /// 0...1: the best share of one phrase's words found in the request (1 means every word was said).
    public func score(_ request: String, frontApp: String? = nil) -> Double {
        var have = Set(Skill.words(request))
        if let a = frontApp, let app, Norm.text(a).contains(Norm.text(app)) { have.formUnion(Skill.words(app)) }
        func found(_ w: String) -> Bool {
            have.contains(w) || have.contains { h in min(h.count, w.count) >= 4 && (h.hasPrefix(w) || w.hasPrefix(h)) }
        }
        var best = 0.0
        for p in phrases {
            let need = Skill.words(p)
            guard !need.isEmpty else { continue }
            best = max(best, Double(need.filter(found).count) / Double(need.count))
        }
        return best
    }
}

public enum SkillBook {
    /// The skill a request asks for: every word of one of its phrases said. With several, the most specific one.
    public static func match(_ skills: [Skill], _ request: String, frontApp: String? = nil) -> Skill? {
        skills.filter { $0.score(request, frontApp: frontApp) >= 0.999 }
            .max { a, b in
                a.phrases.map { Skill.words($0).count }.max() ?? 0 < b.phrases.map { Skill.words($0).count }.max() ?? 0
            }
    }

    /// The skill's steps for this request: `{size}` filled from "300 by 200" (or dropped), `{request}` the request.
    public static func steps(_ skill: Skill, for request: String) -> [String] {
        let size = InstantParser.size(InstantParser.digits(Norm.text(request))).map { "\($0.0)x\($0.1)" }
        return skill.steps.map { step in
            var s = step.replacingOccurrences(of: "{request}", with: request)
            s = s.replacingOccurrences(of: "{size}", with: size ?? "")
            return s.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        }
        .filter { !$0.isEmpty }
    }

    /// `If you see "New design file": click New design file` -> ("New design file", "click New design file").
    public static func condition(_ step: String) -> (needle: String, step: String)? {
        let lower = step.lowercased()
        let starts = ["if you see ", "if the screen shows ", "if there is ", "when you see "]
        guard let start = starts.first(where: { lower.hasPrefix($0) }) else { return nil }
        let rest = step.dropFirst(start.count).trimmingCharacters(in: .whitespaces)
        guard let sep = rest.firstIndex(where: { $0 == ":" || $0 == "," }) else { return nil }
        let needle = Skill.unquote(String(rest[..<sep]))
        let then = rest[rest.index(after: sep)...].trimmingCharacters(in: .whitespaces)
        let thenStep = then.lowercased().hasPrefix("then ") ? String(then.dropFirst(5)) : then
        guard !needle.isEmpty, !thenStep.isEmpty else { return nil }
        return (needle, thenStep)
    }
}
