import AppKit

/// Updates from GitHub. Swoop is built from its own git checkout (`build.sh` stamps the bundle with that folder and the
/// commit it was built from), so an update is: fetch, fast-forward the current branch to its GitHub copy, rebuild,
/// restart. It only reads from GitHub (fetch and a fast-forward pull), never pushes, and never touches local changes:
/// with uncommitted edits in the checkout it stops and says so.
enum Updater {
    static var sourceDir: String? {
        (Bundle.main.object(forInfoDictionaryKey: "SwoopSourceDir") as? String).flatMap { FileManager.default.fileExists(atPath: $0 + "/.git") ? $0 : nil }
    }
    static var commit: String { Bundle.main.object(forInfoDictionaryKey: "SwoopCommit") as? String ?? "unknown" }
    static var built: String {
        guard let s = Bundle.main.object(forInfoDictionaryKey: "SwoopBuilt") as? String,
              let d = ISO8601DateFormatter().date(from: s) else { return "" }
        let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .short
        return f.string(from: d)
    }
    static let repoPage = URL(string: "https://github.com/sushibot21/swoop-app")!

    struct Status: Equatable {
        var branch = "", behind = 0, ahead = 0, dirty = false
        var changes: [String] = []        // "abc1234 Subject" of what is new on GitHub
        var error: String?
    }

    /// Asks GitHub what is new on this branch (git fetch). Never changes your files.
    static func check() async -> Status {
        guard let dir = sourceDir else { return Status(error: "This copy of Swoop was not built from a git checkout.") }
        var s = Status()
        let fetch = await git(dir, ["fetch", "--quiet", "origin"])
        if fetch.code != 0 { return Status(error: "Couldn\u{2019}t reach GitHub: " + (fetch.err.split(separator: "\n").first.map(String.init) ?? "fetch failed")) }
        s.branch = await git(dir, ["rev-parse", "--abbrev-ref", "HEAD"]).out
        let up = await git(dir, ["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{u}"])
        let upstream = up.code == 0 ? up.out : "origin/\(s.branch)"
        s.behind = Int(await git(dir, ["rev-list", "--count", "HEAD..\(upstream)"]).out) ?? 0
        s.ahead = Int(await git(dir, ["rev-list", "--count", "\(upstream)..HEAD"]).out) ?? 0
        s.changes = await git(dir, ["log", "--format=%h %s", "-n", "15", "HEAD..\(upstream)"]).out
            .split(separator: "\n").map(String.init)
        s.dirty = !(await git(dir, ["status", "--porcelain", "--untracked-files=no"]).out).isEmpty
        return s
    }

    /// Fast-forwards to GitHub, rebuilds and restarts. `progress` gets each line of what happens (main thread).
    static func update(progress: @escaping (String) -> Void) async -> Bool {
        guard let dir = sourceDir else { return false }
        func say(_ s: String) { DispatchQueue.main.async { progress(s) } }
        if !(await git(dir, ["status", "--porcelain", "--untracked-files=no"]).out).isEmpty {
            say("There are uncommitted changes in \(dir). Commit or put them aside first; nothing was changed.")
            return false
        }
        say("Getting the latest from GitHub\u{2026}")
        let pull = await git(dir, ["pull", "--ff-only", "--quiet"])
        guard pull.code == 0 else { say("Couldn\u{2019}t update: " + pull.err.trimmingCharacters(in: .whitespacesAndNewlines)); return false }
        say("Building (about a minute)\u{2026}")
        let build = await run("/bin/bash", [dir + "/build.sh"], in: dir) { line in
            if line.contains("Compiling") || line.contains("Build complete") || line.hasPrefix("Built") { say(line) }
        }
        guard build.code == 0 else { say("The build failed. The running Swoop is unchanged; see the build log in Terminal."); return false }
        say("Restarting\u{2026}")
        DispatchQueue.main.async { relaunch(dir + "/build/Swoop.app") }
        return true
    }

    /// Opens the new build a moment after this one quits.
    static func relaunch(_ app: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", app]
        try? p.run()
        NSApp.terminate(nil)
    }

    struct Result { var code: Int32; var out: String; var err: String }

    static func git(_ dir: String, _ args: [String]) async -> Result {
        await run("/usr/bin/git", ["-C", dir] + args, in: dir)
    }

    static func run(_ exe: String, _ args: [String], in dir: String, line: ((String) -> Void)? = nil) async -> Result {
        await withCheckedContinuation { (cont: CheckedContinuation<Result, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: exe)
                p.arguments = args
                p.currentDirectoryURL = URL(fileURLWithPath: dir)
                var env = ProcessInfo.processInfo.environment
                env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"
                env["GIT_TERMINAL_PROMPT"] = "0"          // never wait on a password prompt nobody can see
                p.environment = env
                let out = Pipe(), err = Pipe()
                p.standardOutput = out; p.standardError = err
                var outText = ""
                let lock = NSLock()
                out.fileHandleForReading.readabilityHandler = { h in
                    let d = h.availableData
                    guard !d.isEmpty, let s = String(data: d, encoding: .utf8) else { return }
                    lock.withLock { outText += s }
                    if let line { s.split(separator: "\n").forEach { line(String($0)) } }
                }
                do { try p.run() } catch {
                    cont.resume(returning: Result(code: -1, out: "", err: error.localizedDescription)); return
                }
                p.waitUntilExit()
                out.fileHandleForReading.readabilityHandler = nil
                let rest = out.fileHandleForReading.readDataToEndOfFile()
                let errText = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                let all = lock.withLock { outText + (String(data: rest, encoding: .utf8) ?? "") }
                cont.resume(returning: Result(code: p.terminationStatus, out: all.trimmingCharacters(in: .whitespacesAndNewlines), err: errText))
            }
        }
    }
}

/// Updates for a downloaded copy (from the DMG): the latest release on the public repository, its DMG downloaded to
/// Downloads and opened, so the new Swoop can be dragged over the old one.
extension Updater {
    static let releaseRepo = "sushibot21/swoop-app"
    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    struct Release: Equatable {
        var tag = "", name = "", notes = ""
        var dmg: URL?
        var page: URL?
    }

    static func latestRelease() async -> (release: Release?, error: String?) {
        var r = URLRequest(url: URL(string: "https://api.github.com/repos/\(releaseRepo)/releases/latest")!)
        r.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        r.timeoutInterval = 10
        guard let (data, resp) = try? await URLSession.shared.data(for: r) else { return (nil, "Couldn\u{2019}t reach GitHub.") }
        guard (resp as? HTTPURLResponse)?.statusCode == 200,
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return (nil, "No release found yet.") }
        var rel = Release()
        rel.tag = o["tag_name"] as? String ?? ""
        rel.name = o["name"] as? String ?? rel.tag
        rel.notes = o["body"] as? String ?? ""
        rel.page = (o["html_url"] as? String).flatMap(URL.init(string:))
        let assets = o["assets"] as? [[String: Any]] ?? []
        rel.dmg = assets.first { ($0["name"] as? String)?.hasSuffix(".dmg") == true }
            .flatMap { $0["browser_download_url"] as? String }.flatMap(URL.init(string:))
        return (rel, nil)
    }

    /// Downloads the release DMG to Downloads and opens it (Finder shows Swoop and Applications to drag onto).
    static func downloadAndOpen(_ url: URL) async -> Bool {
        guard let (tmp, resp) = try? await URLSession.shared.download(from: url), (resp as? HTTPURLResponse)?.statusCode == 200 else { return false }
        let dest = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads").appendingPathComponent(url.lastPathComponent)
        try? FileManager.default.removeItem(at: dest)
        guard (try? FileManager.default.moveItem(at: tmp, to: dest)) != nil else { return false }
        await MainActor.run { _ = NSWorkspace.shared.open(dest) }
        return true
    }
}
