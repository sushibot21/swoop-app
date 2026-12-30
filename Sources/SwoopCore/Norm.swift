import Foundation

/// Text normalization and fuzzy similarity, tuned for short UI labels and speech slips.
public enum Norm {
    private static let alnum = CharacterSet.alphanumerics

    /// Lowercase, diacritics folded, apostrophes dropped, other punctuation to single spaces.
    public static func text(_ s: String) -> String {
        if s.isEmpty { return s }
        let folded = s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        var out = String.UnicodeScalarView()
        var lastSpace = true
        for sc in folded.unicodeScalars {
            if alnum.contains(sc) {
                out.append(sc)
                lastSpace = false
            } else if sc == "'" || sc == "\u{2019}" {
                continue
            } else if !lastSpace {
                out.append(" ")
                lastSpace = true
            }
        }
        var r = String(out)
        if r.hasSuffix(" ") { r.removeLast() }
        return r
    }

    /// 1 - normalized Levenshtein distance over UTF-8 bytes (first 48 bytes of each).
    public static func similarity(_ a: String, _ b: String) -> Double {
        if a == b { return a.isEmpty ? 0 : 1 }
        let x = Array(a.utf8.prefix(48)), y = Array(b.utf8.prefix(48))
        if x.isEmpty || y.isEmpty { return 0 }
        var prev = Array(0...y.count)
        var cur = [Int](repeating: 0, count: y.count + 1)
        for i in 1...x.count {
            cur[0] = i
            let xi = x[i - 1]
            for j in 1...y.count {
                let cost = xi == y[j - 1] ? 0 : 1
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost)
            }
            swap(&prev, &cur)
        }
        return 1 - Double(prev[y.count]) / Double(max(x.count, y.count))
    }

    /// Case-insensitive anchored prefix strip on the original string (keeps the rest's case).
    public static func drop(prefix p: String, from s: String) -> String? {
        guard let r = s.range(of: p, options: [.caseInsensitive, .anchored]) else { return nil }
        return String(s[r.upperBound...])
    }

    public static func drop(suffix p: String, from s: String) -> String? {
        guard let r = s.range(of: p, options: [.caseInsensitive, .anchored, .backwards]) else { return nil }
        return String(s[..<r.lowerBound])
    }

    public static func trim(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Strip one pair of matching quotes.
    public static func unquote(_ s: String) -> String {
        let t = trim(s)
        let pairs: [(Character, Character)] = [("\"", "\""), ("'", "'"), ("\u{201C}", "\u{201D}"), ("\u{2018}", "\u{2019}")]
        for (o, c) in pairs where t.count >= 2 && t.first == o && t.last == c {
            return String(t.dropFirst().dropLast())
        }
        return t
    }
}
