import AppKit
import SwoopCore

/// Finder housekeeping, Apple Shortcuts, handing a question to an assistant, and watching an app for something.
extension Agent {
    // MARK: Finder

    /// The folder a chore is about: a named place, the Finder window in front ("here"), else the Desktop.
    func choreFolder(_ place: String) -> URL? {
        let fm = FileManager.default
        switch place {
        case "downloads": return fm.urls(for: .downloadsDirectory, in: .userDomainMask).first
        case "documents": return fm.urls(for: .documentDirectory, in: .userDomainMask).first
        case "home": return fm.homeDirectoryForCurrentUser
        case "desktop": return fm.urls(for: .desktopDirectory, in: .userDomainMask).first
        default:
            // "here", or no place said while Finder is in front: the folder of Finder's front window. Finder does not say
            // it through Accessibility, so ask Finder (macOS asks once to let Swoop control Finder).
            let finderFront = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder"
            if place == "here" || finderFront {
                let out = Agent.shell("/bin/sh", ["-c", "/usr/bin/osascript -e 'tell application \"Finder\" to get POSIX path of (target of front Finder window as alias)' 2>&1"], timeout: 8)
                let path = out.trimmingCharacters(in: .whitespacesAndNewlines)
                if path.hasPrefix("/") { return URL(fileURLWithPath: path, isDirectory: true) }
                lastFinderError = path.contains("-1743") || path.lowercased().contains("not authorized")
                    ? "allow Swoop to control Finder (System Settings \u{203A} Privacy & Security \u{203A} Automation)" : (path.isEmpty ? "Finder did not answer" : String(path.prefix(120)))
                if place == "here" { return nil }
            }
            return fm.urls(for: .desktopDirectory, in: .userDomainMask).first
        }
    }

    /// Folders made, files moved or sorted by kind, done directly (exact and instant), then shown in Finder.
    /// Never touches folders, hidden files or anything outside the chosen folder; "undo that" puts files back.
    func fileChore(_ action: String, place: String, args: [String], _ st: RunState) async throws -> String {
        guard let folder = choreFolder(place) else {
            overlay.message("I can\u{2019}t see which folder is open", detail: lastFinderError ?? "say which: desktop, downloads, documents", style: .warn, hold: 4)
            throw StepError.cancelled("no Finder folder: \(lastFinderError ?? "none open")")
        }
        let fm = FileManager.default
        func unique(_ u: URL) -> URL {
            guard fm.fileExists(atPath: u.path) else { return u }
            let base = u.deletingPathExtension().lastPathComponent, ext = u.pathExtension
            for n in 2...999 {
                let c = u.deletingLastPathComponent().appendingPathComponent(base + " \(n)" + (ext.isEmpty ? "" : "." + ext))
                if !fm.fileExists(atPath: c.path) { return c }
            }
            return u
        }
        if st.mode == .dry || st.mode == .guide { return "dry" }
        switch action {
        case "mkdir":
            var made: [URL] = []
            for name in args {
                let clean = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
                let u = folder.appendingPathComponent(clean, isDirectory: true)
                if fm.fileExists(atPath: u.path) { made.append(u); continue }
                do { try fm.createDirectory(at: u, withIntermediateDirectories: false) } catch { throw StepError.failed("could not make \u{201C}\(clean)\u{201D}: \(error.localizedDescription)") }
                made.append(u)
                st.undo.append { try? FileManager.default.removeItem(at: u) }   // only empty, just-made folders
            }
            NSWorkspace.shared.activateFileViewerSelecting(made)
            overlay.message(made.count == 1 ? "Made \u{201C}\(made[0].lastPathComponent)\u{201D}" : "Made \(made.count) folders", detail: folder.lastPathComponent, style: .done, hold: 2.5)
            return "finder-mkdir"
        case "move", "tidy":
            let items = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])) ?? []
            let files = items.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
            // Which kind each file is (screenshots and recordings by their name first).
            func kind(_ u: URL) -> (name: String, folder: String)? {
                let n = u.lastPathComponent.lowercased(), e = u.pathExtension.lowercased()
                if n.hasPrefix("screenshot") || n.hasPrefix("screen shot") { return ("screenshots", "Screenshots") }
                if n.hasPrefix("screen recording") { return ("screen recordings", "Screen Recordings") }
                return InstantParser.choreKinds.first { $0.exts.contains(e) }.map { ($0.name, $0.folder) }
            }
            var plan: [(URL, String)] = []   // file, destination folder name
            if action == "move" {
                guard args.count == 2 else { throw StepError.failed("which files, and where to") }
                let want = args[0], dest = args[1]
                for f in files {
                    guard let k = kind(f) else { continue }
                    // "images" also takes screenshots; "pdfs" only PDFs.
                    if k.name == want || (want == "images" && k.name == "screenshots") || (want == "videos" && k.name == "screen recordings") { plan.append((f, dest)) }
                }
            } else {
                for f in files { if let k = kind(f) { plan.append((f, k.folder)) } }
            }
            guard !plan.isEmpty else {
                overlay.message("Nothing to move", detail: "no \(args.first ?? "files") in \(folder.lastPathComponent)", style: .info, hold: 2.5)
                return "finder-nothing"
            }
            guard plan.count <= 2000 else { throw StepError.cancelled("that is over 2,000 files; sort a smaller folder") }
            var moved = 0
            var dests = Set<URL>()
            for (f, destName) in plan {
                let d = folder.appendingPathComponent(destName, isDirectory: true)
                if !fm.fileExists(atPath: d.path) {
                    do { try fm.createDirectory(at: d, withIntermediateDirectories: false) } catch { continue }
                }
                let to = unique(d.appendingPathComponent(f.lastPathComponent))
                do {
                    try fm.moveItem(at: f, to: to)
                    moved += 1
                    dests.insert(d)
                    st.undo.append { try? FileManager.default.moveItem(at: to, to: f) }
                } catch { continue }
            }
            NSWorkspace.shared.activateFileViewerSelecting(Array(dests).sorted { $0.path < $1.path })
            let into = dests.count == 1 ? "into \u{201C}\(dests.first!.lastPathComponent)\u{201D}" : "into \(dests.count) folders"
            overlay.message("Moved \(moved) file\(moved == 1 ? "" : "s") \(into)", detail: "say \u{201C}undo that\u{201D} to put them back", style: .done, hold: 4)
            return "finder-\(action) \(moved)"
        default:
            throw StepError.failed("unknown Finder chore")
        }
    }

    // MARK: Shortcuts

    /// Runs an Apple Shortcut whose name is closest to what was said (the `shortcuts` command line tool).
    func runShortcut(_ said: String, _ st: RunState) async throws -> String {
        let list = await Task.detached { Agent.shell("/usr/bin/shortcuts", ["list"]) }.value
        let names = list.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
        guard !names.isEmpty else { throw StepError.unresolved("no shortcuts on this Mac") }
        let want = Norm.text(said)
        let best = names.map { ($0, Norm.text($0) == want ? 2.0 : Norm.similarity(Norm.text($0), want)) }.max { $0.1 < $1.1 }
        guard let (name, score) = best, score >= 0.6 else { throw StepError.unresolved("no shortcut called \u{201C}\(said)\u{201D}") }
        if st.mode == .dry || st.mode == .guide { return "dry" }
        overlay.message("Running \u{201C}\(name)\u{201D}", style: .info, hold: 3)
        let out = await Task.detached { Agent.shell("/usr/bin/shortcuts", ["run", name], timeout: 120) }.value
        let shown = out.trimmingCharacters(in: .whitespacesAndNewlines)
        overlay.message("Ran \u{201C}\(name)\u{201D}", detail: shown.isEmpty ? nil : String(shown.prefix(80)), style: .done, hold: 3)
        return "shortcuts"
    }

    /// A tool's standard output (empty on failure), waiting at most `timeout` seconds.
    nonisolated static func shell(_ path: String, _ args: [String], timeout: Double = 15) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        do { try p.run() } catch { return "" }
        let deadline = Date().addingTimeInterval(timeout)
        while p.isRunning && Date() < deadline { usleep(50_000) }
        if p.isRunning { p.terminate(); return "" }
        return String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    }

    // MARK: Watching

    /// Watches the app that was in front (or every window on screen, for messages) for up to 30 minutes, reading it every
    /// 2 seconds. When something new shows the words, or a new unread message appears, Swoop boxes it and says so.
    func startWatch(_ what: String, _ st: RunState) -> String {
        watchTask?.cancel()
        guard !what.isEmpty else {
            watchTask = nil
            overlay.message("Stopped watching", style: .done, hold: 2)
            return "watch-stop"
        }
        let words = InstantParser.watchWords(what)
        let messages = InstantParser.watchesMessages(what)
        let pid = st.pid
        let app = appName(pid)
        func labels(_ s: AXSnapshot?) -> [Element] { (s?.elements ?? []).filter { !$0.label.isEmpty || !$0.value.isEmpty } }
        let start = Set(labels(AX.snapshot(pid: pid, budgetMs: 300)).map { Norm.text($0.label + " " + $0.value) })
        overlay.message("Watching \(app)", detail: "for \u{201C}\(what.prefix(50))\u{201D} \u{00B7} say \u{201C}stop watching\u{201D}", style: .info, hold: 4)
        watchTask = Task { [weak self] in
            let began = Date()
            while !Task.isCancelled, Date().timeIntervalSince(began) < 1800 {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard let self, !Task.isCancelled else { return }
                guard let s = AX.snapshot(pid: pid, budgetMs: 300) else { continue }
                let hit = labels(s).first { e in
                    let t = Norm.text(e.label + " " + e.value)
                    guard !start.contains(t) else { return false }
                    let named = !words.isEmpty && words.allSatisfy { (" " + t + " ").contains(" " + $0) }
                    let unread = messages && (t.contains("unread") || t.contains("new message"))
                    return messages ? (unread && (words.isEmpty || named)) || (named && !words.isEmpty) : named
                }
                if let hit {
                    let said = (hit.label.isEmpty ? hit.value : hit.label).trimmingCharacters(in: .whitespacesAndNewlines)
                    await MainActor.run {
                        // A soft Pop, never a chime; off with Swoop's sounds.
                        if self.config.sounds { Sounds.play(.notice) }
                        self.overlay.message("\(app): \(said.prefix(60))", detail: "you asked: \(what.prefix(40))", style: .done, hold: 8)
                        let r = CGRect(x: hit.frame.minX, y: hit.frame.minY, width: hit.frame.width, height: hit.frame.height)
                        self.overlay.ink(.box, rect: r, text: nil, color: nil, caption: nil)
                    }
                    RunLog.write(["text": "watch: " + what, "source": "watch", "outcome": "seen: " + String(said.prefix(60))])
                    return
                }
            }
        }
        return "watch"
    }
}

// MARK: What the mouse points at

extension Agent {
    static let pointable: Set<String> = ["AXLink", "AXButton", "AXRadioButton", "AXTab", "AXRow", "AXCell", "AXImage", "AXMenuItem",
                                         "AXCheckBox", "AXPopUpButton", "AXTextField", "AXTextArea", "AXStaticText", "AXMenuButton", "AXDisclosureTriangle"]

    /// The thing under the mouse pointer, as a person means it: the tab, link, row or button, not a scrap of text inside it.
    func hoveredThing() -> (Element, AXUIElement)? {
        let m = Overlay.mouseTopLeft
        var raw: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(m.x), Float(m.y), &raw) == .success, var el = raw else { return nil }
        let actionable: Set<String> = ["AXLink", "AXButton", "AXRadioButton", "AXTab", "AXRow", "AXMenuItem", "AXCheckBox", "AXPopUpButton", "AXMenuButton"]
        var best = el
        var cur: AXUIElement? = el
        for _ in 0..<6 {
            guard let c = cur else { break }
            let role = AX.string(AX.copy(c, kAXRoleAttribute))
            if actionable.contains(role) { best = c; break }
            cur = AX.element(c, kAXParentAttribute)
        }
        el = best
        let e = AX.describe(el, id: -1)
        return (e, el)
    }

    /// A line for a model: what the pointer is on, and that "this" means it.
    func pointerNote() -> String? {
        guard let (e, _) = hoveredThing() else { return nil }
        let name = [e.label, e.value, e.placeholder].first { !$0.isEmpty } ?? ""
        guard !name.isEmpty else { return nil }
        let kind = e.role.replacingOccurrences(of: "AX", with: "").lowercased()
        return "Under the mouse pointer: \(kind) \u{201C}\(name.prefix(80))\u{201D}. \u{201C}This\u{201D}, \u{201C}that\u{201D} or \u{201C}here\u{201D} means it."
    }

    /// "close this tab", "open this", "copy this", "select this": done to the thing under the pointer, shown with a box first.
    func actOnHovered(_ action: String, _ st: RunState) async throws -> String {
        guard let (e, el) = hoveredThing() else { throw StepError.unresolved("nothing under the mouse pointer") }
        let name = [e.label, e.value, e.placeholder].first { !$0.isEmpty } ?? e.role.replacingOccurrences(of: "AX", with: "")
        overlay.act(String(name.prefix(40)), at: e.center, rect: e.frame, style: .act, hold: 1.2)
        if st.mode == .dry || st.mode == .guide { return "dry" }
        var pid: pid_t = 0
        AXUIElementGetPid(el, &pid)
        let isTab = ["AXRadioButton", "AXTab"].contains(e.role) || e.subrole == "AXTabButton"
        switch action {
        case "close":
            if isTab {
                // The tab's own close button when it has one; else select it and ⌘W.
                let kids = (AX.copy(el, kAXChildrenAttribute) as? [AXUIElement]) ?? []
                if let x = kids.first(where: { AX.string(AX.copy($0, kAXRoleAttribute)) == "AXButton" && Norm.text(AX.string(AX.copy($0, kAXTitleAttribute)) + " " + AX.string(AX.copy($0, kAXDescriptionAttribute))).contains("close") }) {
                    AXUIElementPerformAction(x, kAXPressAction as CFString)
                    return "hover-close-button"
                }
                AXUIElementPerformAction(el, kAXPressAction as CFString)
                try? await Task.sleep(nanoseconds: 120_000_000)
            }
            _ = executor.press(["cmd", "w"], pid: pid == 0 ? st.pid : pid, mode: st.mode)
            return isTab ? "hover-tab-cmd-w" : "cmd-w"
        case "open":
            // Finder items open on a double-click; links and buttons on a press.
            let finder = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.apple.finder"
            if finder || ["AXRow", "AXCell", "AXImage"].contains(e.role) {
                _ = executor.click(point: e.center, pid: pid, count: 2, right: false, mode: st.mode)
                return "hover-double-click"
            }
            if AXUIElementPerformAction(el, kAXPressAction as CFString) == .success { return "hover-press" }
            _ = executor.click(point: e.center, pid: pid, count: 1, right: false, mode: st.mode)
            return "hover-click"
        case "copy":
            let text = [e.value, e.label].first { !$0.isEmpty } ?? ""
            guard !text.isEmpty else { throw StepError.unresolved("no text under the pointer to copy") }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            overlay.message("Copied", detail: "\u{201C}\(text.prefix(60))\u{201D}", style: .done, hold: 2)
            return "hover-copy"
        default:
            if AXUIElementPerformAction(el, kAXPressAction as CFString) == .success { return "hover-press" }
            _ = executor.click(point: e.center, pid: pid, count: 1, right: false, mode: st.mode)
            return "hover-click"
        }
    }
}

// MARK: Spotify

extension Agent {
    /// "Play Starboy": Spotify's search, then that song's own Play button (never the player's main one, which resumes
    /// whatever was last on), checked by Spotify's "Now playing" line. An empty query plays the first song showing.
    func playSong(_ query: String, _ st: RunState) async throws -> String {
        if !query.isEmpty {
            // Spotify's own URI: spaces as %20 (Spotify shows "+" literally in its search box otherwise).
            let q = query.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? query
            let (out, _) = executor.open("spotify:search:" + q)
            guard out.ok else { throw StepError.failed("could not open Spotify") }
        }
        guard let spotify = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "com.spotify.client" }) ?? {
            // Just launched: give it a moment to appear.
            for _ in 0..<40 { if let r = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "com.spotify.client" }) { return r }; usleep(100_000) }
            return nil
        }() else { throw StepError.failed("Spotify did not open") }
        let pid = spotify.processIdentifier
        st.pid = pid
        if st.mode == .dry || st.mode == .guide { return "dry" }
        func url(_ s: AXSnapshot, _ e: Element) -> String {
            guard e.id < s.refs.count, let v = AX.copy(s.refs[e.id], "AXURL") else { return "" }
            return (v as? URL)?.absoluteString ?? (v as? String) ?? ""
        }
        // The results draw a moment after the search opens: the first song (a link to a track) in the main view.
        var pick: (AXSnapshot, Element, String)?
        var seen = ""
        for _ in 0..<30 {
            if let s = AX.snapshot(pid: pid, maxNodes: 9000, budgetMs: 1500) {
                // The results are this search's only once Spotify's search box shows its words (the page from the last
                // search stays up for a moment and once gave the wrong song).
                let boxes = s.elements.filter { $0.role == "AXComboBox" || $0.kind == .field }
                seen = boxes.map { "\($0.role) \u{201C}\($0.value.isEmpty ? $0.label : $0.value)\u{201D}" }.prefix(3).joined(separator: ", ")
                if !query.isEmpty, !boxes.contains(where: { Norm.text($0.value) == Norm.text(query) || Norm.text($0.label).hasSuffix(Norm.text(query)) }) {
                    try? await Task.sleep(nanoseconds: 150_000_000)
                    continue
                }
                let main = s.elements.filter { $0.frame.minX > 440 && $0.frame.minY > 140 }
                let tracks = main.filter { $0.kind == .link && url(s, $0).contains("/track/") }.sorted { $0.frame.minY < $1.frame.minY }
                let plays = main.filter { $0.normLabel.hasPrefix("play ") }
                seen += " \u{00B7} \(s.elements.count) read, \(tracks.count) songs, first \u{201C}\(tracks.first?.label ?? "")\u{201D} y\(Int(tracks.first?.frame.midY ?? 0)); plays: " + plays.prefix(3).map { "\($0.role) \u{201C}\($0.label)\u{201D} y\(Int($0.frame.midY))" }.joined(separator: ", ")
                // The first song with its own button, "Play <that title>" (the Top result card puts it lower down than a
                // row does); else the play button closest to the first song.
                let buttons = main.filter { $0.kind == .button && $0.normLabel.hasPrefix("play ") }
                for t in tracks {
                    if let b = buttons.first(where: { $0.normLabel == "play " + Norm.text(t.label) }) { pick = (s, b, t.label); break }
                }
                if pick == nil, let t = tracks.first,
                   let b = buttons.filter({ abs($0.frame.midY - t.frame.midY) < 130 }).min(by: { hypot($0.frame.midX - t.frame.midX, $0.frame.midY - t.frame.midY) < hypot($1.frame.midX - t.frame.midX, $1.frame.midY - t.frame.midY) }) {
                    pick = (s, b, t.label)
                }
                if pick != nil { break }
            }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        guard let (s, button, title) = pick else { throw StepError.unresolved("no song in Spotify\u{2019}s results (search box: \(seen))") }
        // The song's own Spotify ID (its link), played by Spotify itself: exact, no clicking. macOS asks once to let
        // Swoop control Spotify; without that, the song's own Play button is clicked like a person would.
        let link = s.elements.first { $0.kind == .link && $0.label == title && url(s, $0).contains("/track/") }
        let id = link.map { url(s, $0) }.flatMap { u -> String? in
            guard let r = u.range(of: "/track/") else { return nil }
            return String(u[r.upperBound...].prefix { $0.isLetter || $0.isNumber })
        }
        overlay.act("Play \u{201C}\(title)\u{201D}", at: (link ?? button).center, rect: (link ?? button).frame, style: .act, hold: 1.2)
        var via = ""
        if let id, !id.isEmpty {
            let out = await Task.detached { Agent.shell("/bin/sh", ["-c", "/usr/bin/osascript -e 'tell application \"Spotify\" to play track \"spotify:track:\(id)\"' 2>&1"], timeout: 8) }.value
            via = out.isEmpty ? "spotify-play-track" : ""
        }
        if via.isEmpty {
            _ = executor.click(point: button.center, pid: pid, count: 1, right: false, mode: st.mode)
            via = "spotify-row-click"
        }
        st.snap = nil
        // Checked: Spotify says it is playing, and that song.
        for _ in 0..<20 {
            try? await Task.sleep(nanoseconds: 150_000_000)
            let now = await Task.detached { Agent.shell("/usr/bin/osascript", ["-e", "tell application \"Spotify\" to get (player state as text) & \"|\" & (id of current track) & \"|\" & (name of current track)"], timeout: 3) }.value
            let parts = now.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "|")
            if parts.count >= 3, parts[0] == "playing", (id.map { parts[1].hasSuffix($0) } ?? false) || Norm.text(parts[2]) == Norm.text(title) {
                overlay.message("Playing \u{201C}\(parts[2])\u{201D}", style: .done, hold: 2.5)
                return via + " (playing)"
            }
        }
        overlay.message("Couldn\u{2019}t start \u{201C}\(title)\u{201D}", detail: "Spotify didn\u{2019}t start playing it", style: .warn, hold: 4)
        throw StepError.cancelled("Spotify did not start \u{201C}\(title)\u{201D}")
    }
}
