import Foundation

/// Things the user asked Swoop to remember ("remember that my manager is Priya"), kept across launches in
/// ~/Library/Application Support/Swoop/memory.md, one note per line. Every model and planner turn sees them.
/// Like Skydive's shared notes; "forget everything" clears them.
final class Memory {
    static let shared = Memory()
    private let lock = NSLock()
    private var notes: [String]
    private let url = Config.dir.appendingPathComponent("memory.md")

    private init() {
        let raw = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        notes = raw.split(separator: "\n").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "- ").union(.whitespaces)) }.filter { !$0.isEmpty }
    }

    var all: [String] { lock.withLock { notes } }

    /// The notes for a prompt, or nil when there are none.
    var text: String? {
        let n = all
        return n.isEmpty ? nil : n.suffix(40).map { "- " + $0 }.joined(separator: "\n")
    }

    func remember(_ s: String) {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        lock.withLock {
            notes.removeAll { $0.caseInsensitiveCompare(t) == .orderedSame }
            notes.append(String(t.prefix(300)))
            if notes.count > 200 { notes.removeFirst(notes.count - 200) }
        }
        save()
    }

    /// Drop the notes that share the words given. Returns how many went.
    @discardableResult
    func forget(_ s: String) -> Int {
        let words = Set(s.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { $0.count >= 3 })
        guard !words.isEmpty else { return 0 }
        let n: Int = lock.withLock {
            let before = notes.count
            notes.removeAll { note in
                let w = Set(note.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
                return words.isSubset(of: w) || words.intersection(w).count >= max(2, words.count - 1)
            }
            return before - notes.count
        }
        if n > 0 { save() }
        return n
    }

    func reset() {
        lock.withLock { notes = [] }
        save()
    }

    private func save() {
        let body = all.map { "- " + $0 }.joined(separator: "\n") + "\n"
        try? body.write(to: url, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
