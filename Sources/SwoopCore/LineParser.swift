import Foundation

/// Parses one line the planner model wrote, the moment it is complete.
///   click #12 | click #12 x2 | double #12 | right #12 | click 340 220 | click "Label"
///   focus #5 | type "text" | type #5 "text" | press cmd+shift+t | scroll down 5
///   open "Safari" | wait 300 | say "text" | done | done "summary"
public enum LineParser {
    public static func parse(_ raw: String) -> Command? {
        var s = Norm.trim(raw)
        // Tolerate bullets, numbering and code fences a model sometimes adds.
        if s.hasPrefix("```") { return nil }
        while let f = s.first, "-*\u{2022}>".contains(f) { s.removeFirst(); s = Norm.trim(s) }
        if let dot = s.firstIndex(of: "."), s[..<dot].allSatisfy(\.isNumber), !s[..<dot].isEmpty {
            s = Norm.trim(String(s[s.index(after: dot)...]))
        }
        guard !s.isEmpty else { return nil }
        let (verbRaw, rest) = splitFirst(s)
        let verb = verbRaw.lowercased()
        switch verb {
        case "click", "double", "right", "tap":
            var r = rest
            var count = verb == "double" ? 2 : 1
            let right = verb == "right"
            if verb != "click", let after = Norm.drop(prefix: "click", from: r) { r = Norm.trim(after) }
            if let m = r.range(of: #"\s+x(\d)$"#, options: .regularExpression) {
                count = Int(r[m].trimmingCharacters(in: .whitespaces).dropFirst()) ?? count
                r = String(r[..<m.lowerBound])
            }
            guard let t = target(r) else { return nil }
            return .click(t, count: count, right: right)
        case "focus":
            guard let t = target(rest) else { return nil }
            return .focus(t)
        case "point", "show":
            // point #12 "Click here first"  |  point 340 220 "This icon"
            var r = Norm.trim(rest)
            var note: String?
            if let q = r.firstIndex(where: { $0 == "\"" || $0 == "\u{201C}" }) {
                note = quoted(String(r[q...]))
                r = Norm.trim(String(r[..<q]))
            }
            guard let t = target(r), t != .pointer else { return nil }
            return .point(t, note)
        case "type":
            let r = Norm.trim(rest)
            // Small local models often drop the quotes: take the rest of the line as the text.
            if r.hasPrefix("#") {
                let (idPart, textPart) = splitFirst(r)
                guard let id = Int(idPart.dropFirst()), !textPart.isEmpty else { return nil }
                return .type(quoted(textPart) ?? textPart, into: .element(id))
            }
            // "type 178 "new file"": a vision model's mark number without its #, then the quoted words. The number is
            // where, not what (it was once typed into Figma as "178 "new file"").
            let (first, after) = splitFirst(r)
            if let id = Int(first), id >= 1, let q = quoted(after), !q.isEmpty { return .type(q, into: .element(id)) }
            guard !r.isEmpty else { return nil }
            return .type(quoted(r) ?? r, into: nil)
        case "drag":
            // drag X1 Y1 X2 Y2 | drag #ID to #ID | drag #ID X Y
            let w = rest.replacingOccurrences(of: " to ", with: " ").split(separator: " ").map(String.init)
            func t(_ s: String) -> Target? { s.hasPrefix("#") ? Int(s.dropFirst()).map { .element($0) } : nil }
            let nums = w.compactMap { Double($0) }
            if nums.count == 4, w.count == 4 { return .drag(.point(nums[0], nums[1]), .point(nums[2], nums[3])) }
            if w.count == 2, let a = t(w[0]), let b = t(w[1]) { return .drag(a, b) }
            if w.count == 3, let a = t(w[0]), let x = Double(w[1]), let y = Double(w[2]) { return .drag(a, .point(x, y)) }
            return nil
        case "set":
            // set #12 "exact text": replace the field's whole value
            let r = Norm.trim(rest)
            guard r.hasPrefix("#") else { return nil }
            let (idPart, textPart) = splitFirst(r)
            guard let id = Int(idPart.dropFirst()), let text = quoted(textPart) else { return nil }
            return .setValue(.element(id), text)
        case "press":
            guard let chord = Keys.parse(rest) else { return nil }
            return .press(chord)
        case "scroll":
            let words = rest.lowercased().split(separator: " ").map(String.init)
            guard let d = words.first.flatMap(ScrollDir.init(rawValue:)) else { return nil }
            let n = words.dropFirst().first.flatMap { Int($0) } ?? 5
            return .scroll(d, max(1, min(200, n)))
        case "open":
            guard let name = quoted(rest) ?? (rest.isEmpty ? nil : Norm.trim(rest)) else { return nil }
            return .open(name)
        case "wait":
            guard let ms = Int(Norm.trim(rest)) else { return nil }
            return .wait(max(0, min(3000, ms)))
        case "say":
            guard let text = quoted(rest) ?? (rest.isEmpty ? nil : Norm.trim(rest)) else { return nil }
            return .say(text)
        case "done":
            let r = Norm.trim(rest)
            return .done(r.isEmpty ? nil : (quoted(r) ?? r))
        case "circle", "underline", "arrow", "box", "highlight", "write", "note", "label":
            return ink(InkShape(rawValue: verb)!, rest)
        case "erase":
            let r = Norm.text(rest)
            return r.isEmpty || r == "all" || r == "drawings" || r == "ink" ? .erase : nil
        case "clear":
            // clear #ID: empty that field. clear: empty the focused field.
            let r = Norm.trim(rest)
            if r.isEmpty { return .clearText(nil) }
            guard let t = target(r), t != .pointer else { return nil }
            return .clearText(t)
        case "file", "files":
            // file open "name" | file show "name" | file search "words" | file latest
            let (sub, arg) = splitFirst(Norm.trim(rest))
            let name = quoted(arg) ?? Norm.trim(arg)
            switch sub.lowercased() {
            case "open": return name.isEmpty ? nil : .files(.open, name)
            case "show", "reveal": return name.isEmpty ? nil : .files(.reveal, name)
            case "search", "find": return name.isEmpty ? nil : .files(.search, name)
            case "latest": return .files(.latestDownload, "")
            default: return nil
            }
        case "media":
            let w = rest.lowercased().split(separator: " ").map(String.init)
            let keys: Set<String> = ["volumeup", "volumedown", "mute", "brightnessup", "brightnessdown", "play", "pause", "resume", "next", "previous"]
            guard let k = w.first, keys.contains(k) else { return nil }
            let n = w.dropFirst().first.flatMap { Int($0) } ?? 1
            return .media(k, max(1, min(16, n)))
        case "system":
            var s = Norm.trim(rest).lowercased().replacingOccurrences(of: "\"", with: "")
            if let pane = Norm.drop(prefix: "settings ", from: s) { s = "settings:" + Norm.trim(pane).replacingOccurrences(of: " ", with: "") }
            return SystemAction.isValid(s) ? .system(s) : nil
        default:
            return nil
        }
    }

    /// circle #12 [red] | arrow #12 "Start here" | write 400 300 "Nice" | write "hi" | note #4 "Your total"
    static func ink(_ shape: InkShape, _ raw: String) -> Command? {
        var r = Norm.trim(raw)
        var text: String?
        if let q = r.firstIndex(where: { $0 == "\"" || $0 == "\u{201C}" }) {
            text = quoted(String(r[q...]))
            r = Norm.trim(String(r[..<q]))
        }
        var color: String?
        var words = r.split(separator: " ").map(String.init)
        if let last = words.last, InkColor.names.contains(last.lowercased()) {
            color = last.lowercased()
            words.removeLast()
        }
        r = words.joined(separator: " ")
        if (shape == .write || shape == .note), (text ?? "").isEmpty { return nil }
        guard let t = target(r) else { return nil }
        if t == .pointer, shape != .write { return nil }
        return .ink(shape, t, text: text, color: color)
    }

    static func splitFirst(_ s: String) -> (String, String) {
        guard let sp = s.firstIndex(of: " ") else { return (s, "") }
        return (String(s[..<sp]), Norm.trim(String(s[sp...])))
    }

    static func target(_ raw: String) -> Target? {
        let r = Norm.trim(raw)
        if r.isEmpty { return .pointer }
        if r.hasPrefix("#"), let id = Int(r.dropFirst().prefix(while: \.isNumber)) { return .element(id) }
        let nums = r.split(separator: " ").compactMap { Double($0) }
        if nums.count == 2, r.split(separator: " ").count == 2 { return .point(nums[0], nums[1]) }
        if let q = quoted(r) { return .label(q, .any) }
        // Unquoted label ("click Send"), but not a stray sentence.
        if r.split(separator: " ").count <= 4, r.first?.isLetter == true { return .label(r, .any) }
        return nil
    }

    /// A double-quoted string with \" \\ and \n escapes. Returns nil if not quoted.
    public static func quoted(_ raw: String) -> String? {
        let s = Norm.trim(raw)
        guard s.count >= 2, let first = s.first, first == "\"" || first == "\u{201C}" else { return nil }
        var out = ""
        var escape = false
        for ch in s.dropFirst() {
            if escape {
                switch ch {
                case "n": out.append("\n")
                case "t": out.append("\t")
                default: out.append(ch)
                }
                escape = false
            } else if ch == "\\" {
                escape = true
            } else if ch == "\"" || ch == "\u{201D}" {
                return out
            } else {
                out.append(ch)
            }
        }
        return out  // unterminated: take what we have
    }
}
