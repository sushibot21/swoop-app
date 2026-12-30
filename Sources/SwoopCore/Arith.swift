import Foundation

/// Spoken sums, worked out on the Mac with no model. "How much is 10 into 2", "10 x 2 in calculator",
/// "what's 15 percent of 80", and, with Calculator in front, the rest of a sum ("into two equals") or "clear everything".
public enum Arith {
    public struct Sum: Equatable, Sendable {
        public let keys: String        // what to type into Calculator ("10*2=", "*2=", or "\u{1b}" to clear)
        public let display: String     // "10 × 2 = 20", or "" for a partial sum or a clear
        public let inCalculator: Bool  // "... in calculator": open it first
    }

    static let leads = ["how much is ", "how much will be ", "what is ", "whats ", "what s ", "calculate ", "compute ", "work out ",
                        "tell me ", "find ", "solve "]
    static let tails = [" in the calculator", " in calculator", " on the calculator", " on calculator", " using calculator",
                        " using the calculator", " with the calculator", " with calculator"]
    static let clears: Set<String> = ["clear", "clear everything", "clear all", "all clear", "clear it", "reset", "clear the calculator",
                                      "clear calculator", "ac", "start again", "clear that"]

    static let ops: [(String, String, String)] = [   // spoken, key, shown
        ("multiplied by", "*", "\u{00D7}"), ("multiply by", "*", "\u{00D7}"), ("times", "*", "\u{00D7}"), ("into", "*", "\u{00D7}"),
        ("x", "*", "\u{00D7}"), ("*", "*", "\u{00D7}"), ("\u{00D7}", "*", "\u{00D7}"),
        ("divided by", "/", "\u{00F7}"), ("divide by", "/", "\u{00F7}"), ("over", "/", "\u{00F7}"), ("/", "/", "\u{00F7}"), ("\u{00F7}", "/", "\u{00F7}"),
        ("plus", "+", "+"), ("add", "+", "+"), ("+", "+", "+"),
        ("minus", "-", "\u{2212}"), ("less", "-", "\u{2212}"), ("-", "-", "\u{2212}"),
    ]

    /// A sum in what was said, or nil. A partial sum ("into two") is only returned when `calculatorFront`.
    public static func parse(_ raw: String, calculatorFront: Bool = false) -> Sum? {
        var s = raw.lowercased()
            .replacingOccurrences(of: "?", with: " ").replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: "%", with: " percent ").replacingOccurrences(of: "’", with: " ").replacingOccurrences(of: "'", with: " ")
        for sym in ["*", "/", "+", "\u{00D7}", "\u{00F7}"] { s = s.replacingOccurrences(of: sym, with: " \(sym) ") }
        s = s.split(separator: " ").joined(separator: " ")
        var inCalc = false
        for t in tails where s.hasSuffix(t) { s = String(s.dropLast(t.count)); inCalc = true; break }
        if s.hasPrefix("in calculator ") || s.hasPrefix("on calculator ") { s = String(s.dropFirst(14)); inCalc = true }
        s = s.trimmingCharacters(in: .whitespaces)
        if clears.contains(s) { return calculatorFront || inCalc ? Sum(keys: "\u{1b}", display: "", inCalculator: inCalc) : nil }
        var lead = false
        for l in leads where s.hasPrefix(l) { s = String(s.dropFirst(l.count)); lead = true; break }
        for e in [" equals", " equal to", " equal", " is equal to", " ="] where s.hasSuffix(e) { s = String(s.dropLast(e.count)) }
        var equals = raw.lowercased().contains("equal") || raw.contains("=")
        if s == "equals" || s == "equal" || s == "=" { return calculatorFront ? Sum(keys: "=", display: "", inCalculator: false) : nil }

        // "15 percent of 80"
        let w = s.split(separator: " ").map(String.init)
        if let p = w.firstIndex(of: "percent"), p + 2 < w.count, w[p + 1] == "of",
           let a = number(w[..<p]), let b = number(w[(p + 2)...]) {
            let r = a * b / 100
            return Sum(keys: "\(fmt(b))*\(fmt(a))%", display: "\(fmt(a))% of \(fmt(b)) = \(fmt(r))", inCalculator: inCalc)
        }

        // Numbers and operators, left to right.
        var terms: [Double] = [], keys = "", shown = "", pendingOp: (String, String)?
        var i = 0
        var startsWithOp = false
        while i < w.count {
            if let (len, key, show) = op(at: i, in: w) {
                if terms.isEmpty && pendingOp == nil { startsWithOp = true }
                pendingOp = (key, show); i += len; continue
            }
            // The longest run of words that reads as one number.
            var j = i, best: (Double, Int)?
            while j < w.count, op(at: j, in: w) == nil { j += 1; if let n = number(w[i..<j]) { best = (n, j) } }
            guard let (n, end) = best, end == j else { return nil }   // a word that is neither a number nor a sign
            if let (k, sh) = pendingOp { keys += k; shown += " \(sh) " } else if !terms.isEmpty { return nil }
            keys += fmt(n); shown += fmt(n); terms.append(n); pendingOp = nil
            i = end
        }
        guard pendingOp == nil else { return nil }
        if startsWithOp {
            // The rest of a sum in Calculator: "into two equals".
            guard calculatorFront, !terms.isEmpty else { return nil }
            return Sum(keys: keys + (equals ? "=" : ""), display: "", inCalculator: false)
        }
        guard terms.count >= 2 else { return nil }
        // A bare "10 2" is not a sum; something has to say so (an operator was required between terms above).
        guard let value = evaluate(keys) else { return nil }
        equals = true
        _ = lead
        return Sum(keys: keys + (equals ? "=" : ""), display: "\(shown) = \(fmt(value))", inCalculator: inCalc)
    }

    static func op(at i: Int, in w: [String]) -> (Int, String, String)? {
        for (spoken, key, shown) in ops {
            let parts = spoken.split(separator: " ").map(String.init)
            if i + parts.count <= w.count, Array(w[i..<(i + parts.count)]) == parts {
                // "by" alone is division only after a number ("10 by 2"); "x" only between numbers.
                return (parts.count, key, shown)
            }
        }
        if w[i] == "by", i > 0 { return (1, "/", "\u{00F7}") }
        return nil
    }

    /// Left to right with × and ÷ first, like Calculator.
    static func evaluate(_ keys: String) -> Double? {
        var nums: [Double] = [], ops: [Character] = [], cur = ""
        for ch in keys {
            if "+-*/".contains(ch) && !cur.isEmpty { guard let n = Double(cur) else { return nil }; nums.append(n); ops.append(ch); cur = "" }
            else { cur.append(ch) }
        }
        guard let last = Double(cur) else { return nil }
        nums.append(last)
        var n2: [Double] = [nums[0]], o2: [Character] = []
        for (k, o) in ops.enumerated() {
            let b = nums[k + 1]
            if o == "*" { n2[n2.count - 1] *= b } else if o == "/" { guard b != 0 else { return nil }; n2[n2.count - 1] /= b }
            else { n2.append(b); o2.append(o) }
        }
        var r = n2[0]
        for (k, o) in o2.enumerated() { r = o == "+" ? r + n2[k + 1] : r - n2[k + 1] }
        return r
    }

    static func fmt(_ v: Double) -> String {
        if v == v.rounded(), abs(v) < 1e15 { return String(Int64(v)) }
        var s = String(format: "%.6f", v)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s
    }

    static let small: [String: Double] = [
        "zero": 0, "oh": 0, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
        "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16, "seventeen": 17, "eighteen": 18,
        "nineteen": 19, "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90,
        "a": 1, "an": 1,
    ]
    static let scales: [String: Double] = ["hundred": 100, "thousand": 1_000, "lakh": 100_000, "lakhs": 100_000, "million": 1_000_000,
                                           "crore": 10_000_000, "crores": 10_000_000, "billion": 1_000_000_000]

    /// "12", "12.5", "two hundred and five", "1.5 million", "point five". nil when the words are not one number.
    static func number<S: Collection>(_ words: S) -> Double? where S.Element == String {
        let w = Array(words).filter { $0 != "and" }
        guard !w.isEmpty else { return nil }
        if w.count == 1, let d = Double(w[0]) { return d }
        var total = 0.0, current = 0.0, seen = false
        var k = 0
        while k < w.count {
            let t = w[k]
            if let d = Double(t) { current += d; seen = true }
            else if let v = small[t] {
                if (t == "a" || t == "an"), k + 1 < w.count, scales[w[k + 1]] == nil { return nil }
                current += v; seen = true
            }
            else if let sc = scales[t] {
                guard seen else { return nil }
                if sc >= 1000 { total += max(current, 1) * sc; current = 0 } else { current = max(current, 1) * sc }
            }
            else if t == "point", k + 1 < w.count {
                var frac = "", m = k + 1
                while m < w.count, let v = small[w[m]], v < 10 { frac += String(Int(v)); m += 1 }
                guard !frac.isEmpty, let f = Double("0." + frac) else { return nil }
                current += f; seen = true; k = m; continue
            }
            else { return nil }
            k += 1
        }
        return seen ? total + current : nil
    }
}
