import Foundation

/// Spoken or written key chords ("command shift t", "cmd+l", "hit enter") to a canonical form.
public enum Keys {
    public static let modifierOrder = ["ctrl", "opt", "shift", "cmd", "fn"]

    static let modifiers: [String: String] = [
        "cmd": "cmd", "command": "cmd", "\u{2318}": "cmd", "meta": "cmd", "super": "cmd",
        "shift": "shift", "\u{21E7}": "shift",
        "opt": "opt", "option": "opt", "alt": "opt", "\u{2325}": "opt",
        "ctrl": "ctrl", "control": "ctrl", "\u{2303}": "ctrl",
        "fn": "fn", "function": "fn",
    ]

    static let named: [String: String] = [
        "return": "return", "enter": "return",
        "tab": "tab",
        "space": "space", "spacebar": "space",
        "escape": "escape", "esc": "escape",
        "delete": "delete", "backspace": "delete",
        "forwarddelete": "fwddelete", "fwddelete": "fwddelete", "del": "fwddelete",
        "up": "up", "down": "down", "left": "left", "right": "right",
        "home": "home", "end": "end",
        "pageup": "pageup", "pagedown": "pagedown", "pgup": "pageup", "pgdn": "pagedown",
        "comma": ",", "period": ".", "dot": ".", "fullstop": ".", "slash": "/", "backslash": "\\",
        "minus": "-", "dash": "-", "hyphen": "-", "equals": "=", "equal": "=", "plus": "=",
        "semicolon": ";", "quote": "'", "apostrophe": "'", "grave": "`", "backtick": "`",
        "leftbracket": "[", "openbracket": "[", "rightbracket": "]", "closebracket": "]",
    ]

    public static let allKeys: Set<String> = {
        var s = Set(named.values)
        for c in "abcdefghijklmnopqrstuvwxyz0123456789" { s.insert(String(c)) }
        for i in 1...12 { s.insert("f\(i)") }
        for p in [",", ".", "/", "\\", "-", "=", ";", "'", "`", "[", "]"] { s.insert(p) }
        return s
    }()

    /// Words that may surround a chord without meaning anything.
    static let filler: Set<String> = ["the", "key", "keys", "button", "arrow", "a", "an", "and", "then"]

    /// Parse a chord. Returns nil unless it is exactly modifiers plus one key.
    public static func parse(_ raw: String) -> [String]? {
        var s = raw.lowercased()
        // Join two-word key names before tokenizing.
        for (a, b) in [("forward delete", "forwarddelete"), ("page up", "pageup"), ("page down", "pagedown"),
                       ("full stop", "fullstop"), ("left bracket", "leftbracket"), ("right bracket", "rightbracket"),
                       ("open bracket", "openbracket"), ("close bracket", "closebracket"), ("space bar", "spacebar")] {
            s = s.replacingOccurrences(of: a, with: b)
        }
        var tokens: [String] = []
        for part in s.split(whereSeparator: { $0 == " " || $0 == "+" }) {
            let p = String(part)
            if p == "-" { tokens.append(p); continue }
            // "command-t" -> command, t
            if p.contains("-") && p.count > 1 {
                tokens += p.split(separator: "-").map(String.init)
            } else {
                tokens.append(p)
            }
        }
        var mods = Set<String>()
        var key: String?
        for t in tokens {
            // "enter." -> "enter", but a lone "." or "," is itself a key.
            let tok = t.count > 1 ? t.trimmingCharacters(in: CharacterSet(charactersIn: ".,!?\"")) : t
            if tok.isEmpty { continue }
            if let m = modifiers[tok] { mods.insert(m); continue }
            if filler.contains(tok) { continue }
            let k: String?
            if let n = named[tok] { k = n }
            else if tok.count == 1, allKeys.contains(tok) { k = tok }
            else if tok.hasPrefix("f"), let n = Int(tok.dropFirst()), (1...12).contains(n) { k = tok }
            else { k = nil }
            guard let k, key == nil else { return nil }   // unknown word, or a second key
            key = k
        }
        guard let key else { return nil }
        return modifierOrder.filter { mods.contains($0) } + [key]
    }

    public static func display(_ keys: [String]) -> String {
        let sym: [String: String] = ["cmd": "\u{2318}", "shift": "\u{21E7}", "opt": "\u{2325}", "ctrl": "\u{2303}", "fn": "fn ",
                                     "return": "\u{21A9}", "escape": "esc", "delete": "\u{232B}", "tab": "\u{21E5}",
                                     "space": "space", "up": "\u{2191}", "down": "\u{2193}", "left": "\u{2190}", "right": "\u{2192}"]
        return keys.map { sym[$0] ?? $0.uppercased() }.joined()
    }
}
