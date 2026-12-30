import Foundation

/// A normalized string as space-padded UTF-8 bytes, so whole-word containment is one memmem.
public struct Padded: Sendable, Equatable {
    public let bytes: [UInt8]      // " some label "
    public let length: Int         // without the padding
    public let tokenCount: Int

    public init(_ normalized: String) {
        length = normalized.utf8.count
        bytes = length == 0 ? [] : [32] + Array(normalized.utf8) + [32]
        tokenCount = length == 0 ? 0 : normalized.utf8.reduce(1) { $1 == 32 ? $0 + 1 : $0 }
    }

    @inline(__always) public func contains(_ needle: [UInt8]) -> Bool {
        guard !bytes.isEmpty, needle.count <= bytes.count else { return false }
        return bytes.withUnsafeBytes { h in
            needle.withUnsafeBytes { n in memmem(h.baseAddress, h.count, n.baseAddress, n.count) != nil }
        }
    }
}

public struct Match: Sendable {
    public let element: Element
    public let score: Double
}

/// Resolves "Search", "the send button", "Jev" to one element of the Accessibility tree,
/// locally and in microseconds. Below the threshold the request goes to the model instead.
public enum Grounder {
    public static let threshold = 0.6

    struct Query {
        let text: String
        let tokens: [String]
        let padded: Padded
        let wordNeedles: [[UInt8]]     // " tok "
        let prefixNeedles: [[UInt8]?]  // " tok" for tokens of 4+ bytes
        init(_ raw: String) {
            text = Norm.text(raw)
            tokens = text.split(separator: " ").map(String.init)
            padded = Padded(text)
            wordNeedles = tokens.map { [32] + Array($0.utf8) + [32] }
            prefixNeedles = tokens.map { $0.utf8.count >= 4 ? [32] + Array($0.utf8) : nil }
        }
    }

    public static func best(_ query: String, hint: RoleHint, in elements: [Element]) -> Match? {
        let q = Query(query)
        let isSearch = hint == .search || ["search", "search field", "search bar", "search box"].contains(q.text)
        var best: Match?
        if isSearch {
            for e in elements where e.searchScore > 0 && e.frame.width > 0 && e.frame.height > 0 {
                let s = e.searchScore - (e.enabled ? 0 : 0.3)
                if s > (best?.score ?? 0) + 1e-9 { best = Match(element: e, score: s) }
            }
            return best.flatMap { $0.score >= threshold ? $0 : nil }
        }
        guard q.padded.length > 0 else { return nil }
        // Pass 1: exact, whole-word and token matches. Byte compares only.
        for e in elements where e.frame.width > 0 && e.frame.height > 0 {
            var s = max(fast(q, e.label8), 0.92 * fast(q, e.placeholder8), 0.6 * fast(q, e.value8))
            if s <= 0 { continue }
            s += adjust(hint: hint, kind: e.kind) - (e.enabled ? 0 : 0.3)
            // The ⋯ button beside an item is never the item, unless the request asks for its menu.
            if e.isAccessory && !q.text.contains("option") && !q.text.contains("menu") && !q.text.contains("more") { s -= 0.25 }
            if s > (best?.score ?? 0) + 1e-9 { best = Match(element: e, score: s) }
        }
        if let b = best, b.score >= threshold { return b }
        // Short single words fuzzy-match too much ("send" ~ "Sent", "save" ~ "same"): exact passes only.
        if q.tokens.count == 1 && q.padded.length <= 5 { return nil }
        // Pass 2, only when nothing matched well: fuzzy, for speech-recognition slips ("okonjoh").
        for e in elements where e.frame.width > 0 && e.frame.height > 0 {
            var s = max(textScore(q.text, q.tokens, e.normLabel, e.labelTokens), 0.92 * textScore(q.text, q.tokens, e.normPlaceholder, nil))
            if s <= 0 { continue }
            s += adjust(hint: hint, kind: e.kind) - (e.enabled ? 0 : 0.3)
            if s > (best?.score ?? 0) + 1e-9 { best = Match(element: e, score: s) }
        }
        guard let b = best, b.score >= threshold else { return nil }
        return b
    }

    @inline(__always) static func fast(_ q: Query, _ l: Padded) -> Double {
        guard l.length > 0 else { return 0 }
        if l.length == q.padded.length && l.bytes == q.padded.bytes { return 1 }
        if l.length > q.padded.length, l.contains(q.padded.bytes) {
            return 0.78 + 0.17 * Double(q.padded.length) / Double(l.length)
        }
        if l.length >= 3, l.length < q.padded.length, q.padded.contains(l.bytes) {
            // The label is part of what was said. It must cover at least half of it: "compose" for "compose new"
            // is fine, "Ravi" for "Ravi hostel" is not (the rest of the name may be on another control).
            let ratio = Double(l.length) / Double(q.padded.length)
            return ratio >= 0.5 ? 0.6 + 0.3 * ratio : 0.42
        }
        var hit = 0.0
        for i in 0..<q.wordNeedles.count {
            if l.contains(q.wordNeedles[i]) { hit += 1 }
            else if l.contains([32] + Array(q.tokens[i].utf8) + Array("s ".utf8)) { hit += 0.95 }   // project ~ projects
            else if let p = q.prefixNeedles[i], l.contains(p) { hit += 0.8 }
        }
        guard hit > 0 else { return 0 }
        // Long titles (chats, files) are named by a few of their words: only a light cost per extra word.
        return max(0, 0.72 * hit / Double(q.tokens.count) - 0.008 * Double(max(0, l.tokenCount - q.tokens.count)))
    }

    /// Every control that answers the query as well as the best one does (same name, same score),
    /// in reading order: top to bottom, then left to right.
    public static func ties(_ query: String, hint: RoleHint, in elements: [Element], tolerance: Double = 0.015) -> [Element] {
        guard let best = best(query, hint: hint, in: elements) else { return [] }
        let q = Query(query)
        var out: [Element] = []
        for e in elements where e.frame.width > 0 && e.frame.height > 0 && e.kind == best.element.kind {
            var s = max(fast(q, e.label8), 0.92 * fast(q, e.placeholder8))
            if s <= 0 && e.normLabel == best.element.normLabel { s = best.score }
            s += adjust(hint: hint, kind: e.kind) - (e.enabled ? 0 : 0.3)
            if s >= best.score - tolerance && s >= threshold { out.append(e) }
        }
        // One per place: some apps expose a row and its text with the same frame.
        var seen: [CGRect] = []
        out = out.filter { e in
            if seen.contains(where: { abs($0.midX - e.frame.midX) < 6 && abs($0.midY - e.frame.midY) < 6 }) { return false }
            seen.append(e.frame); return true
        }
        return readingOrder(out)
    }

    public static func readingOrder(_ els: [Element]) -> [Element] {
        els.sorted { a, b in
            let ra = Int(a.frame.minY / 12), rb = Int(b.frame.minY / 12)
            return ra != rb ? ra < rb : a.frame.minX < b.frame.minX
        }
    }

    /// The nth control matching the query, in reading order (1-based; -1 = last).
    public static func nth(_ query: String, hint: RoleHint, _ n: Int, in elements: [Element]) -> Element? {
        let all = ties(query, hint: hint, in: elements, tolerance: 0.12)
        guard !all.isEmpty else { return nil }
        if n == -1 { return all.last }
        return n >= 1 && n <= all.count ? all[n - 1] : nil
    }

    /// All candidates at or above a floor, best first (diagnostics).
    public static func ranked(_ query: String, hint: RoleHint, in elements: [Element], floor: Double = 0.3, limit: Int = 5) -> [Match] {
        let q = Query(query)
        var out: [Match] = []
        for e in elements where e.frame.width > 0 && e.frame.height > 0 {
            var s = max(textScore(q.text, q.tokens, e.normLabel, e.labelTokens), 0.92 * textScore(q.text, q.tokens, e.normPlaceholder, nil))
            if s <= 0 { continue }
            s += adjust(hint: hint, kind: e.kind)
            if s >= floor { out.append(Match(element: e, score: s)) }
        }
        return Array(out.sorted { $0.score > $1.score }.prefix(limit))
    }

    static func adjust(hint: RoleHint, kind: Element.Kind) -> Double {
        switch hint {
        case .field, .search: return kind == .field ? 0.12 : -0.3
        case .button:
            switch kind {
            case .button, .link, .menu, .tab, .check: return 0.06
            case .field: return -0.3
            case .text: return -0.04
            default: return 0
            }
        case .link: return kind == .link ? 0.1 : 0
        case .tab: return kind == .tab ? 0.15 : (kind == .button ? 0.03 : 0)
        case .menu: return kind == .menu ? 0.12 : 0
        case .checkbox: return kind == .check ? 0.15 : -0.1
        case .any:
            switch kind {
            case .text: return -0.04
            case .image: return -0.08
            case .other: return -0.03   // list items in web apps are often plain groups
            default: return 0.02
            }
        }
    }

    /// Full scoring with fuzzy matching, 0...1. Slower; used only when the fast pass finds nothing.
    public static func textScore(_ q: String, _ qt: [String], _ label: String, _ labelTokens: [String]?) -> Double {
        if label.isEmpty || q.isEmpty { return 0 }
        if label == q { return 1 }
        let ql = q.utf8.count, ll = label.utf8.count
        // Cheap reject: wildly different lengths with no shared first letters cannot score.
        let lt = labelTokens ?? label.split(separator: " ").map(String.init)
        var hit = 0.0
        for t in qt {
            if lt.contains(t) { hit += 1; continue }
            if t.utf8.count >= 4, lt.contains(where: { $0.utf8.count >= 4 && ($0.hasPrefix(t) || t.hasPrefix($0)) }) { hit += 0.8; continue }
            if t.utf8.count >= 4, lt.contains(where: { abs($0.utf8.count - t.utf8.count) <= 2 && $0.first == t.first && Norm.similarity($0, t) >= 0.75 }) { hit += 0.6 }
        }
        var s = qt.isEmpty ? 0 : 0.72 * hit / Double(qt.count)
        if s > 0 { s -= 0.02 * Double(max(0, lt.count - qt.count)) }
        if ll <= 40, abs(ll - ql) <= max(3, ql / 2) {
            let sim = Norm.similarity(q, label)
            if sim >= 0.7 { s = max(s, 0.6 + 0.3 * (sim - 0.7) / 0.3) }
        }
        return max(0, s)
    }
}
