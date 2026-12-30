import AppKit
import SwoopCore

/// The user's skills: Markdown files in ~/Library/Application Support/Swoop/Skills (Console › Skills). Read again
/// whenever a file there changes, so a skill dropped in or edited works on the next request.
final class SkillLibrary: ObservableObject {
    static let shared = SkillLibrary()

    @Published private(set) var skills: [Skill] = []
    /// Files in the folder that are not a skill (no steps, or nothing to match on).
    @Published private(set) var unreadable: [String] = []
    private var current: [Skill] = []
    private var stamp = Date.distantPast
    private let lock = NSLock()

    var folder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Swoop/Skills", isDirectory: true)
    }

    private init() {
        let fm = FileManager.default
        if !fm.fileExists(atPath: folder.path) {
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
            for (name, text) in SkillLibrary.examples { try? text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        }
        reload()
    }

    private func files() -> [(url: URL, modified: Date)] {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        return urls.filter { $0.pathExtension.lowercased() == "md" && !$0.lastPathComponent.hasPrefix("_") }
            .map { ($0, (try? $0.resourceValues(forKeys: Set(keys)).contentModificationDate) ?? .distantPast) }
    }

    /// Cheap enough to call before every request: re-reads only when a file was added, removed or edited.
    func reloadIfChanged() {
        let fs = files()
        let latest = fs.map(\.modified).max() ?? .distantPast
        let dir = (try? folder.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        if max(latest, dir) != lock.withLock({ stamp }) { reload() }
    }

    func reload() {
        let fs = files()
        var read: [Skill] = [], bad: [String] = []
        for f in fs {
            guard let text = try? String(contentsOf: f.url, encoding: .utf8) else { continue }
            if let s = Skill.parse(text, file: f.url.path) { read.append(s) } else { bad.append(f.url.lastPathComponent) }
        }
        read.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let dir = (try? folder.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        lock.withLock { current = read; stamp = max(fs.map(\.modified).max() ?? .distantPast, dir) }
        DispatchQueue.main.async { self.skills = read; self.unreadable = bad.sorted() }
    }

    /// The skill this request asks for, if any (any thread).
    func match(_ request: String, front: String?) -> Skill? {
        reloadIfChanged()
        return SkillBook.match(lock.withLock { current }, request, frontApp: front)
    }

    /// Copies Markdown files into the folder (a file of the same name is replaced). Returns how many.
    @discardableResult
    func add(_ urls: [URL]) -> Int {
        var n = 0
        for u in urls where u.pathExtension.lowercased() == "md" {
            let dest = folder.appendingPathComponent(u.lastPathComponent)
            try? FileManager.default.removeItem(at: dest)
            if (try? FileManager.default.copyItem(at: u, to: dest)) != nil { n += 1 }
        }
        reload()
        return n
    }

    /// A new skill from the template, opened for editing.
    func newSkill() -> URL {
        var url = folder.appendingPathComponent("my-skill.md")
        var i = 2
        while FileManager.default.fileExists(atPath: url.path) { url = folder.appendingPathComponent("my-skill-\(i).md"); i += 1 }
        try? SkillLibrary.template.write(to: url, atomically: true, encoding: .utf8)
        reload()
        return url
    }

    /// Into the Trash, so it can be put back.
    func remove(_ skill: Skill) {
        try? FileManager.default.trashItem(at: URL(fileURLWithPath: skill.file), resultingItemURL: nil)
        reload()
    }

    static let template = """
    ---
    name: Name of the skill
    when: what you say for it, another way to say it
    app: The app it works in (optional)
    ---
    A line about what it does, for you (Swoop does not run these lines).

    1. open The App
    2. If you see "Some button": click Some button
    3. click Another button
    4. draw a rectangle {size}
    """

    static let examples: [(String, String)] = [
        ("draw-a-rectangle-in-figma.md", """
        ---
        name: Draw a rectangle in Figma
        when: draw a rectangle in figma, draw a box in figma
        app: Figma
        ---
        Opens Figma when it is not in front, starts a design file when Figma is on its home screen, then draws the
        rectangle. Say a size ("300 by 200") and it is drawn at that size.

        1. open Figma
        2. If you see "New design file": click New design file
        3. draw a rectangle {size}
        """),
    ]
}
