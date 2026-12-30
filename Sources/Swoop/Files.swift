import AppKit
import Carbon.HIToolbox
import SwoopCore

/// Files by name through Spotlight (the index macOS already keeps, so a search takes tens of milliseconds),
/// ranked by how well the name matches and how recently the file was used.
enum FileFinder {
    private static let filler: Set<String> = ["the", "my", "a", "an", "file", "called", "named", "that", "this", "our", "of", "about",
                                              "for", "in", "on", "from", "with", "latest", "last", "recent", "newest", "new"]

    struct Query {
        var words: [String]
        var extensions: [String]   // "folder" for folders
    }

    static func query(_ phrase: String) -> Query {
        var words: [String] = []
        var exts: [String] = []
        for w in Norm.text(phrase).split(separator: " ").map(String.init) {
            if let k = InstantParser.fileKinds[w] { exts += k; continue }
            if filler.contains(w) { continue }
            words.append(w)
        }
        return Query(words: words, extensions: Array(Set(exts)))
    }

    /// Best matches first. Searches the home folder only, never system or app internals.
    static func find(_ phrase: String, limit: Int = 8, timeout: Double = 2.0) async -> [URL] {
        let q = query(phrase)
        if q.words.isEmpty && q.extensions.isEmpty { return [] }
        var hits = await run(predicate(q, content: false), timeout: timeout)
        if hits.isEmpty && !q.words.isEmpty { hits = await run(predicate(q, content: true), timeout: timeout) }
        let joined = q.words.joined(separator: " ")
        func score(_ u: URL) -> (Int, Date) {
            let name = Norm.text(u.deletingPathExtension().lastPathComponent)
            var s = 1
            if !joined.isEmpty {
                if name == joined { s = 4 } else if name.hasPrefix(joined) { s = 3 } else if name.contains(joined) { s = 2 }
            }
            let used = (try? u.resourceValues(forKeys: [.contentAccessDateKey, .contentModificationDateKey]))
            return (s, used?.contentAccessDate ?? used?.contentModificationDate ?? .distantPast)
        }
        let ranked = hits.filter(allowed).map { ($0, score($0)) }.sorted { a, b in
            a.1.0 != b.1.0 ? a.1.0 > b.1.0 : a.1.1 > b.1.1
        }
        return Array(ranked.prefix(limit).map(\.0))
    }

    private static func allowed(_ u: URL) -> Bool {
        let p = u.path
        for bad in ["/Library/", "/.", "/node_modules/", ".app/", "/.Trash/", "/build/", "/DerivedData/", "/Caches/"] where p.contains(bad) { return false }
        return true
    }

    private static func predicate(_ q: Query, content: Bool) -> NSPredicate {
        var parts: [NSPredicate] = []
        for w in q.words {
            if content {
                parts.append(NSPredicate(fromMetadataQueryString: "kMDItemTextContent == \"\(w)*\"cdw") ?? NSPredicate(value: false))
            } else {
                parts.append(NSPredicate(format: "%K LIKE[cd] %@", NSMetadataItemFSNameKey, "*\(w)*"))
            }
        }
        if !q.extensions.isEmpty {
            var kinds: [NSPredicate] = []
            for e in q.extensions {
                if e == "folder" { kinds.append(NSPredicate(format: "%K == %@", NSMetadataItemContentTypeKey, "public.folder")) }
                else { kinds.append(NSPredicate(format: "%K LIKE[cd] %@", NSMetadataItemFSNameKey, "*.\(e)")) }
            }
            parts.append(NSCompoundPredicate(orPredicateWithSubpredicates: kinds))
        }
        return NSCompoundPredicate(andPredicateWithSubpredicates: parts)
    }

    private static func run(_ p: NSPredicate, timeout: Double) async -> [URL] {
        await withCheckedContinuation { (c: CheckedContinuation<[URL], Never>) in
            DispatchQueue.main.async {
                let mq = NSMetadataQuery()
                mq.predicate = p
                mq.searchScopes = [NSMetadataQueryUserHomeScope]
                var token: NSObjectProtocol?
                var finished = false
                func finish() {
                    guard !finished else { return }
                    finished = true
                    mq.disableUpdates()
                    mq.stop()
                    if let token { NotificationCenter.default.removeObserver(token) }
                    var out: [URL] = []
                    for i in 0..<min(mq.resultCount, 400) {
                        if let item = mq.result(at: i) as? NSMetadataItem, let path = item.value(forAttribute: NSMetadataItemPathKey) as? String {
                            out.append(URL(fileURLWithPath: path))
                        }
                    }
                    c.resume(returning: out)
                }
                token = NotificationCenter.default.addObserver(forName: .NSMetadataQueryDidFinishGathering, object: mq, queue: .main) { _ in finish() }
                DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { finish() }
                if !mq.start() { finish() }
            }
        }
    }

    /// The newest finished file in Downloads.
    static func latestDownload() -> URL? {
        let fm = FileManager.default
        let dir = fm.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
        let keys: [URLResourceKey] = [.addedToDirectoryDateKey, .creationDateKey, .isHiddenKey]
        guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return nil }
        let partial: Set<String> = ["crdownload", "download", "part", "partial", "tmp"]
        return items.filter { !partial.contains($0.pathExtension.lowercased()) }.max { a, b in
            let da = (try? a.resourceValues(forKeys: Set(keys))).flatMap { $0.addedToDirectoryDate ?? $0.creationDate } ?? .distantPast
            let db = (try? b.resourceValues(forKeys: Set(keys))).flatMap { $0.addedToDirectoryDate ?? $0.creationDate } ?? .distantPast
            return da < db
        }
    }
}

/// Mac settings and system keys Swoop changes itself.
enum SystemControl {
    /// Returns a short error, or nil when it worked.
    static func run(_ action: String, executor: Executor) -> String? {
        switch action {
        case "dark", "light", "toggledark":
            let value = action == "dark" ? "true" : action == "light" ? "false" : "not dark mode"
            let src = "tell application \"System Events\" to tell appearance preferences to set dark mode to \(value)"
            var err: NSDictionary?
            var ok = false
            let work = { ok = NSAppleScript(source: src)?.executeAndReturnError(&err) != nil }
            if Thread.isMainThread { work() } else { DispatchQueue.main.sync(execute: work) }
            if ok { return nil }
            let code = (err?[NSAppleScript.errorNumber] as? Int) ?? 0
            return code == -1743 ? "allow Swoop to control System Events (System Settings \u{203A} Privacy & Security \u{203A} Automation)" : "appearance could not be changed"
        case "lock":
            executor.postKey(CGKeyCode(kVK_ANSI_Q), flags: [.maskControl, .maskCommand], pid: nil)
        case "screenshot":
            executor.postKey(CGKeyCode(kVK_ANSI_3), flags: [.maskCommand, .maskShift], pid: nil)
        case "screenshotarea":
            executor.postKey(CGKeyCode(kVK_ANSI_4), flags: [.maskCommand, .maskShift], pid: nil)
        case "screenshotwindow":
            executor.postKey(CGKeyCode(kVK_ANSI_4), flags: [.maskCommand, .maskShift], pid: nil)
            usleep(180_000)
            executor.postKey(CGKeyCode(kVK_Space), flags: [], pid: nil)
        case "sleepdisplay":
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
            p.arguments = ["displaysleepnow"]
            do { try p.run() } catch { return "the display could not be put to sleep" }
        default:
            if action.hasPrefix("settings:"), let id = SystemAction.panes[String(action.dropFirst(9))],
               let url = URL(string: "x-apple.systempreferences:" + id) {
                return NSWorkspace.shared.open(url) ? nil : "System Settings did not open"
            }
            return "unknown setting"
        }
        return nil
    }
}
