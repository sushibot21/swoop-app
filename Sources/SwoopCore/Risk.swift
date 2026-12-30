import Foundation

/// The safety gate: actions that send, delete, pay or quit always wait for the user.
public enum Risk {
    static let words: [String] = [
        "send", "delete", "remove", "pay", "buy", "purchase", "order", "checkout", "check out", "place order",
        "submit", "transfer", "post", "publish", "sign out", "log out", "logout", "erase", "trash", "empty trash",
        "unsubscribe", "withdraw", "approve", "discard", "uninstall", "format", "reset", "tweet", "reply all",
        "confirm", "book now", "subscribe", "donate", "move to bin", "move to trash", "permanently",
        "privacy", "security", "screen recording", "screen system audio recording", "accessibility", "full disk access",
        "passwords", "login items", "filevault", "firewall", "input monitoring",
    ]

    /// How much Swoop asks before acting. `money`: only payments and things that cannot be undone.
    /// `standard`: also sending, posting, deleting, quitting and signing out.
    public enum Level: String, Sendable { case money, standard }

    static let moneyWords: Set<String> = ["pay", "buy", "purchase", "order", "checkout", "check out", "place order", "transfer",
                                          "withdraw", "donate", "subscribe", "book now"]
    static let permanentWords: Set<String> = ["erase", "format", "uninstall", "permanently", "empty trash"]

    /// Privacy and security settings: always asked, whatever the level.
    static let securityWords: Set<String> = ["privacy", "security", "screen recording", "screen system audio recording", "accessibility",
                                             "full disk access", "passwords", "login items", "filevault", "firewall", "input monitoring"]

    /// Whether a risky word needs the user's yes at this level.
    public static func needsConfirm(_ word: String, level: Level) -> Bool {
        if moneyWords.contains(word) || permanentWords.contains(word) || securityWords.contains(word) { return true }
        return level == .standard
    }

    /// The risky word in a control's label, if any.
    public static func label(_ label: String) -> String? {
        let n = " " + Norm.text(label) + " "
        guard n.count > 2 else { return nil }
        let hits = words.filter { n.contains(" " + $0 + " ") }
        return hits.first(where: { moneyWords.contains($0) || permanentWords.contains($0) || securityWords.contains($0) }) ?? hits.first
    }

    /// Chords that quit, trash or send.
    public static func chord(_ keys: [String]) -> String? {
        switch keys {
        case ["cmd", "q"]: return "quit"
        case ["shift", "cmd", "delete"], ["opt", "shift", "cmd", "delete"]: return "empty trash"
        case ["cmd", "delete"], ["opt", "cmd", "delete"]: return "delete"
        case ["cmd", "return"], ["shift", "cmd", "d"]: return "send"
        default: return nil
        }
    }

    /// A field where Return sends what was typed (chat and mail composers), from its label or placeholder.
    public static func composer(_ text: String) -> Bool {
        let n = " " + Norm.text(text) + " "
        if n.contains(" search ") || n.contains(" find ") || n.contains(" filter ") { return false }
        for w in ["message", "reply", "chat", "compose", "comment", "write to", "type a", "say something", "send", "post",
                  "tweet", "ask", "prompt", "new conversation", "start a conversation"] where n.contains(" " + w) { return true }
        return false
    }

    /// Fields that turn typed names into people (To, Cc, invite, assign...): pick a suggestion, don't press Return.
    public static func pickerField(_ text: String) -> Bool {
        let words = Set(Norm.text(text).split(separator: " ").map(String.init))
        return !words.isDisjoint(with: ["to", "cc", "bcc", "recipient", "recipients", "people", "invite", "invitees", "attendees",
                                        "members", "assignee", "assignees", "share", "mention", "participants", "guests"])
    }

    /// Email addresses in text that appear neither in the request nor on screen (a model making one up).
    public static func inventedAddresses(_ text: String, allowed: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#) else { return [] }
        let ns = text as NSString
        let low = allowed.lowercased()
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }
            .filter { !low.contains($0.lowercased()) }
    }

    /// Text that looks like a secret never gets typed by the agent.
    public static func looksSecret(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("sk-") || t.hasPrefix("ghp_") || t.hasPrefix("xox") || t.hasPrefix("AKIA") { return true }
        // A 13-19 digit run: card-number shaped.
        let digits = t.filter(\.isNumber)
        return digits.count >= 13 && digits.count <= 19 && Double(digits.count) / Double(max(1, t.count)) > 0.7
    }
}
