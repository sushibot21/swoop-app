import Foundation
import CoreGraphics

// Two habits borrowed from NVIDIA's NOCA (NVIDIA-Labs Open Computer Agent), kept cheap enough for Swoop:
// 1. Act only on the screen the plan was made from: a Stamp of the window and focus is taken when the window
//    is read, and checked again just before acting. If it changed, Swoop looks again instead of acting.
// 2. Never replay a step: every step that creates, types or sends is written down before it runs, with the
//    Stamp from just before. If a later model turn asks for the same step, the evidence decides: skip it when
//    it visibly took effect, give it one more try when it did nothing.

/// What a window looks like, in a few Accessibility reads: which window, where it is, and where focus is.
public struct Stamp: Equatable, Sendable, CustomStringConvertible {
    public let window: String
    public let focus: String

    public init(title: String, window: CGRect?, focusRole: String, focus: CGRect?) {
        // Counters and clocks in titles ("Inbox (3)", "Call 00:12") are not a different screen.
        // Nor is a document title gaining "Edited" after Swoop types into it.
        let words = Norm.text(title.filter { !$0.isNumber }).split(separator: " ")
            .filter { !["edited", "modified", "unsaved", "saving", "saved"].contains($0) }
        self.window = words.joined(separator: " ") + " " + Stamp.box(window)
        self.focus = focusRole + " " + Stamp.box(focus)
    }

    /// Rounded to 2 points, so subpixel layout jitter is not a change.
    static func box(_ r: CGRect?) -> String {
        guard let r, r.width > 0 || r.height > 0 else { return "-" }
        func h(_ v: CGFloat) -> Int { Int((v / 2).rounded()) }
        return "\(h(r.minX)),\(h(r.minY)) \(h(r.width))x\(h(r.height))"
    }

    public var description: String { window + " / " + focus }
}

/// The steps of one request that would duplicate something if done twice.
public struct Ledger: Sendable {
    public enum Outcome: String, Sendable { case inFlight = "in flight", ok, uncertain, failed }

    public struct Entry: Sendable, Equatable {
        public let key: String
        public let turn: Int
        public let before: String
        public var outcome: Outcome
        public var retried: Bool
    }

    public enum Decision: Equatable, Sendable { case run, skip(String) }

    public private(set) var entries: [Entry] = []
    public init() {}

    static let creating: Set<String> = ["new", "add", "create", "compose", "send", "post", "submit", "reply", "forward", "save",
                                        "invite", "join", "call", "start", "book", "upload", "attach", "share", "publish",
                                        "confirm", "apply", "insert", "duplicate", "comment", "tweet", "order", "buy", "pay"]

    /// A key for steps whose repeat would duplicate something (typing, creating, sending, new tabs and windows);
    /// nil for steps that are safe to repeat (navigating, selecting, scrolling).
    public static func key(_ cmd: Command, label: String?) -> String? {
        switch cmd {
        case .type(let text, _), .setValue(_, let text):
            // Words and sentences, not keystrokes: "5" or "1234" in a calculator is retyped on purpose.
            let t = Norm.text(text)
            return t.count >= 8 || t.contains(" ") ? "type " + t : nil
        // Return is left out: it is also "equals", "search" and "next line", repeated on purpose.
        // Sending with Return is covered separately: a send ends the request.
        case .press(let keys) where keys == ["cmd", "n"] || keys == ["cmd", "t"]:
            return "press " + keys.joined(separator: "+")
        case .click(_, 1, false):
            let l = Norm.text(label ?? "")
            guard !l.isEmpty, !Set(l.split(separator: " ").map(String.init)).isDisjoint(with: creating) else { return nil }
            return "click " + l
        default:
            return nil
        }
    }

    /// Write the step down before it is dispatched. Until finished it counts as in flight.
    /// What the window shows, as one short string: any visible change in labels or values changes it.
    public static func digest(_ els: [Element]) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        for e in els.prefix(600) {
            for b in (e.normLabel + "\u{1}" + e.normValue + "\u{2}").utf8 { h ^= UInt64(b); h = h &* 0x100000001b3 }
        }
        return String(h, radix: 36)
    }

    public mutating func begin(_ key: String, turn: Int, before: String) -> Int {
        entries.append(Entry(key: key, turn: turn, before: before, outcome: .inFlight, retried: false))
        return entries.count - 1
    }

    public mutating func finish(_ i: Int, _ outcome: Outcome) {
        if entries.indices.contains(i) { entries[i].outcome = outcome }
    }

    /// A step the model asks for again. `now`: the window's stamp now. `shown`: for typing, whether the field
    /// already holds the text (nil when it cannot be read, or the field turns text into something else).
    public mutating func check(_ key: String, turn: Int, now: String, shown: Bool?) -> Decision {
        // Repeats inside one turn are deliberate ("add three rows"); only earlier turns are reconciled.
        guard let i = entries.lastIndex(where: { $0.key == key && $0.turn < turn && $0.outcome != .failed }) else { return .run }
        if shown == true { return .skip("already done, the field shows it") }
        if entries[i].retried { return .skip("already tried twice") }
        if shown == nil && now != entries[i].before { return .skip("already done, the window changed after it") }
        entries[i].retried = true
        return .run
    }
}
