import AppKit
import SwoopCore

/// A small "Directory" window Swoop can drive end to end without touching any of your apps.
final class Fixture: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    let window: NSWindow
    let search = NSSearchField()
    let table = NSTableView()
    let notes = NSTextField()
    let password = NSSecureTextField()
    let added = NSTextField(labelWithString: "Added: 0")
    private(set) var addCount = 0
    private(set) var changedAt: UInt64 = 0
    private func touch() { changedAt = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }
    let people: [(String, String, String)] = [
        ("Mira Okonjo", "Design", "Lumen"), ("Theo Brandt", "Engineering", "Northgate"), ("Ines Duarte", "Product", "Quayside"),
        ("Ravi Menon", "Research", "Lumen"), ("Hana Sato", "Sales", "Fernway"), ("Omar Haddad", "Support", "Northgate"),
    ]
    private(set) var shown: [(String, String, String)]

    override init() {
        shown = people
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 420), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        window.title = "Directory (Swoop self-test)"
        window.isReleasedWhenClosed = false
        let v = window.contentView!

        search.frame = NSRect(x: 20, y: 372, width: 300, height: 28)
        search.placeholderString = "Search people"
        search.delegate = self
        search.sendsSearchStringImmediately = true
        v.addSubview(search)

        let add = NSButton(title: "Add contact", target: self, action: #selector(addContact))
        add.frame = NSRect(x: 330, y: 370, width: 110, height: 32)
        v.addSubview(add)
        added.frame = NSRect(x: 330, y: 52, width: 200, height: 16)
        v.addSubview(added)
        let del = NSButton(title: "Delete", target: nil, action: nil)
        del.frame = NSRect(x: 446, y: 370, width: 90, height: 32)
        v.addSubview(del)

        let scroll = NSScrollView(frame: NSRect(x: 20, y: 70, width: 520, height: 290))
        for (id, title, w) in [("name", "Name", 200.0), ("role", "Role", 150.0), ("company", "Company", 150.0)] {
            let c = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            c.title = title
            c.width = w
            table.addTableColumn(c)
        }
        table.dataSource = self
        table.delegate = self
        table.rowHeight = 28
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        v.addSubview(scroll)

        notes.frame = NSRect(x: 20, y: 24, width: 300, height: 28)
        notes.placeholderString = "Notes"
        notes.setAccessibilityLabel("Notes")
        notes.delegate = self
        v.addSubview(notes)
        password.frame = NSRect(x: 330, y: 24, width: 210, height: 28)
        password.placeholderString = "Password"
        password.setAccessibilityLabel("Password")
        v.addSubview(password)
        window.center()
    }

    @objc func addContact() { addCount += 1; added.stringValue = "Added: \(addCount)"; touch() }

    func reset() {
        search.stringValue = ""
        notes.stringValue = ""
        password.stringValue = ""
        shown = people
        table.reloadData()
        table.deselectAll(nil)
        addCount = 0
        added.stringValue = "Added: 0"
        window.makeFirstResponder(search)
    }

    func controlTextDidChange(_ obj: Notification) {
        touch()
        guard (obj.object as? NSSearchField) === search else { return }
        let q = search.stringValue.lowercased()
        shown = q.isEmpty ? people : people.filter { $0.0.lowercased().contains(q) }
        table.reloadData()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }
    func tableViewSelectionDidChange(_ notification: Notification) { touch() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let p = shown[row]
        let text: String
        switch tableColumn?.identifier.rawValue {
        case "role": text = p.1
        case "company": text = p.2
        default: text = p.0
        }
        let f = NSTextField(labelWithString: text)
        f.font = .systemFont(ofSize: 13, weight: tableColumn?.identifier.rawValue == "name" ? .semibold : .regular)
        return f
    }

    var selectedName: String? { table.selectedRow >= 0 && table.selectedRow < shown.count ? shown[table.selectedRow].0 : nil }
}

enum Diagnostics {
    nonisolated(unsafe) static var demoChip: StatusChip?
    static var fixture: Fixture?

    static func handle(_ args: [String], app: AppDelegate) {
        if args.contains("--chip-stop-test") {
            // A click on the chip's stop button, sent through the chip window's own event handling: does stop fire?
            let cfg = Config.load()
            let chip = StatusChip(config: cfg)
            demoChip = chip
            var fired = false
            chip.onStop = { fired = true }
            chip.set(.listening)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                var out = "no panel"
                if let p = chip.testPanel, let pt = chip.testStopPoint {
                    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                        if let e = NSEvent.mouseEvent(with: type, location: pt, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                      windowNumber: p.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { p.sendEvent(e) }
                    }
                    out = "stop point \(Int(pt.x)),\(Int(pt.y)) fired \(fired) ignoresMouse \(p.ignoresMouseEvents) level \(p.level.rawValue)"
                }
                try? out.write(to: DebugLog.folder.appendingPathComponent("chip-stop-test.txt"), atomically: true, encoding: .utf8)
                exit(0)
            }
            return
        }
        if args.contains("--face-demo") {
            // The character's moods on the real chip, at the top left, for watching or recording (about 18 s):
            // awake, listening to a voice, thinking, thanked, falling asleep (after 3 s here, 10 s for real), woken up.
            let cfg = Config.load()
            cfg.overlayInScreenshots = true
            cfg.chipAnchor = "left"
            let chip = StatusChip(config: cfg)
            demoChip = chip
            let said = ["open", "open YouTube", "open YouTube and search", "open YouTube and search for lo-fi"]
            let talking: [ClosedRange<Double>] = [3.0...5.4, 15.2...16.6]
            var at: [(Double, () -> Void)] = [
                (0.5, { chip.set(.listening) }),
                (5.6, { chip.set(.working("Working")); chip.caption("Opening YouTube") }),
                (8.6, { chip.set(.listening); chip.face?.sleepAfter = 3.2 }),
                (8.8, { NotificationCenter.default.post(name: StatusChip.cheer, object: nil) }),
                (16.8, { chip.set(.listening) }),
                (17.8, { chip.set(.hidden) }),
                (18.6, { exit(0) }),
            ]
            for (i, w) in said.enumerated() { at.append((3.0 + Double(i) * 0.6, { chip.set(.hearing(w)) })) }
            at.append((15.2, { chip.set(.hearing("are you there")) }))
            for (t, f) in at { DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: f) }
            let start = Date()
            let tk = Timer(timeInterval: 1.0 / 30, repeats: true) { _ in
                let t = Date().timeIntervalSince(start)
                let v = talking.contains { $0.contains(t) } ? max(0, sin(t * 2 * .pi * 5)) * 0.7 + 0.15 : 0.02
                chip.level(v)
            }
            RunLoop.main.add(tk, forMode: .common)
            return
        }
        if args.contains("--chip-demo") {
            // The status chip's motion, at the top left, for recording: arrive, listen to a voice, work with
            // captions, listen again, leave. Settings are not saved.
            let cfg = Config.load()
            cfg.overlayInScreenshots = true
            cfg.chipAnchor = "left"
            let chip = StatusChip(config: cfg)
            demoChip = chip
            let said = ["open", "open YouTube", "open YouTube in Edge", "open YouTube in Edge and search",
                        "open YouTube in Edge and search for", "open YouTube in Edge and search for Dude Perfect"]
            var at: [(Double, () -> Void)] = [
                (0.6, { chip.set(.listening) }),
                (3.4, { chip.set(.working("Working")); chip.caption("Opening Microsoft Edge") }),
                (4.6, { chip.caption("Searching YouTube for \u{201C}Dude Perfect\u{201D}") }),
                (6.0, { chip.set(.listening) }),
                (7.4, { chip.set(.hidden) }),
                // Ink in the top-left corner: a "where is" box, then an answer label.
                (8.0, { app.config.overlayInScreenshots = true; app.overlay.updateSharing()
                        app.overlay.ink(.box, rect: CGRect(x: 60, y: 150, width: 150, height: 30), text: nil, color: nil, caption: nil) }),
                (9.6, { app.overlay.ink(.label, rect: CGRect(x: 60, y: 230, width: 130, height: 22), text: "63 million subscribers", color: nil, caption: nil) }),
                (10.8, { app.overlay.ink(.write, rect: CGRect(x: 60, y: 330, width: 0, height: 0), text: "type here", color: nil, caption: nil) }),
                (12.8, { app.overlay.eraseInk() }),
                (13.6, { exit(0) }),
            ]
            // Your words in the pill as you say them (1.4 s to 3.0 s).
            for (i, w) in said.enumerated() { at.append((1.4 + Double(i) * 0.3, { chip.set(.hearing(w)) })) }
            for (t, f) in at { DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: f) }
            // A voice between 1.4 s and 3.0 s: syllables at about 5 per second.
            let start = Date()
            let tk = Timer(timeInterval: 1.0 / 30, repeats: true) { _ in
                let t = Date().timeIntervalSince(start)
                let v = (t > 1.4 && t < 3.0) ? max(0, sin(t * 2 * .pi * 5)) * 0.7 + 0.15 : 0.02
                chip.level(v)
            }
            RunLoop.main.add(tk, forMode: .common)
            return
        }
        if args.contains("--bench") {
            DispatchQueue.global().async {
                var text = Bench.synthetic()
                if let pid = app.agent.targetPID() { text += "\n" + Bench.snapshots(pid: pid) }
                print(text)
                exit(0)
            }
        } else if args.contains("--set-nvidia-key") {
            // A key dialog of its own, for when the menu bar icon is out of sight. Saved to the same Keychain item.
            NSApp.setActivationPolicy(.regular)
            NSApp.activate()
            let alert = NSAlert()
            alert.messageText = "NVIDIA API key for Swoop"
            alert.informativeText = "From build.nvidia.com. Stored in a private file only your account can read. Only the element list of the window you work in is sent "
                + "to integrate.api.nvidia.com, and only when an NVIDIA model is chosen; screenshots stay on this Mac."
            let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 340, height: 24))
            field.placeholderString = "nvapi-\u{2026}"
            alert.accessoryView = field
            alert.addButton(withTitle: "Save")
            alert.addButton(withTitle: "Paste from Clipboard")
            alert.addButton(withTitle: "Cancel")
            alert.window.initialFirstResponder = field
            let answer = alert.runModal()
            var key = ""
            if answer == .alertFirstButtonReturn { key = field.stringValue }
            // One click: whatever key you copied, without pasting it anywhere.
            if answer == .alertSecondButtonReturn { key = NSPasteboard.general.string(forType: .string) ?? "" }
            key = key.trimmingCharacters(in: .whitespacesAndNewlines)
            let saved = !key.isEmpty && !key.contains(" ") && Keychain.save(key, Keychain.nvidiaService)
            // Report only whether it worked, never the key.
            try? (saved ? "saved" : "not saved").write(to: RunLog.file.deletingLastPathComponent().appendingPathComponent("nvidia-key.txt"),
                                                        atomically: true, encoding: .utf8)
            exit(saved ? 0 : 1)
        } else if args.contains("--set-groq-key") {
            NSApp.setActivationPolicy(.regular)
            let saved = AppDelegate.askKey(title: "Groq API key for Swoop", info: "From console.groq.com (free). Used only for speech recognition "
                                            + "when Groq Whisper is chosen. Stored in a private file only your account can read.", placeholder: "gsk_\u{2026}", service: Keychain.groqService)
            try? (saved ? "saved" : "not saved").write(to: RunLog.file.deletingLastPathComponent().appendingPathComponent("groq-key.txt"),
                                                        atomically: true, encoding: .utf8)
            exit(saved ? 0 : 1)
        } else if args.contains("--e2e") {
            selfTest(app: app, exitWhenDone: true)
        } else if let i = args.firstIndex(of: "--app-icon"), i + 1 < args.count {
            let pick = i + 2 < args.count ? IconArt.parse(args[i + 2]) : nil
            Sheet.appIcon(args[i + 1], style: pick?.0 ?? .blossom, inner: pick?.1 ?? .pointer)
            exit(0)
        } else if args.contains("--update-check") {
            // What the Console's "Check for updates" sees (git fetch only; nothing changes).
            Task { @MainActor in
                let s = await Updater.check()
                let text = "branch \(s.branch) behind \(s.behind) ahead \(s.ahead) dirty \(s.dirty) error \(s.error ?? "none")\n" + s.changes.joined(separator: "\n")
                try? text.write(to: RunLog.file.deletingLastPathComponent().appendingPathComponent("update-check.txt"), atomically: true, encoding: .utf8)
                exit(0)
            }
        } else if let i = args.firstIndex(of: "--call-audio-test"), i + 1 < args.count {
            // Listens to one app's sound for 3 s (as on a call) and reports what arrived.
            CallAudio.shared.watch([args[i + 1]])
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) {
                let out = "app \(args[i + 1]) running \(CallAudio.shared.running) levels \(CallAudio.shared.sampleCount) talking share \(String(format: "%.2f", CallAudio.shared.callerShare(last: 3)))"
                try? out.write(to: DebugLog.folder.appendingPathComponent("call-audio-test.txt"), atomically: true, encoding: .utf8)
                CallAudio.shared.stop()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { exit(0) }
            }
        } else if args.contains("--export-logs") {
            // The Diagnostics export, end to end: a test line with a made-up key (must come out blanked), then the zip.
            DebugLog.enabled = true
            DebugLog.note("test", "export check, made-up key " + "gsk_" + String(repeating: "TEST", count: 5) + " should be blanked")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                let z = LogExport.export(app: app, screenshot: false)
                try? (z?.path ?? "failed").write(to: DebugLog.folder.appendingPathComponent("export-test.txt"), atomically: true, encoding: .utf8)
                exit(0)
            }
        } else if let i = args.firstIndex(of: "--console-shot"), i + 1 < args.count {
            UISheet.consoleShot(args[i + 1], app: app)
        } else if let i = args.firstIndex(of: "--ui-sheet"), i + 1 < args.count {
            UISheet.render(args[i + 1], app: app)
            exit(0)
        } else if let i = args.firstIndex(of: "--face-sheet"), i + 1 < args.count {
            IconArt.faceSheet(args[i + 1])
            exit(0)
        } else if let i = args.firstIndex(of: "--icon-options"), i + 1 < args.count {
            let picked = i + 2 < args.count ? args[i + 2].split(separator: ",").compactMap { IconArt.parse(String($0)) } : []
            if picked.isEmpty { IconArt.optionsSheet(args[i + 1]) } else { IconArt.optionsSheet(args[i + 1], items: picked) }
            exit(0)
        } else if let i = args.firstIndex(of: "--tone-sheet"), i + 1 < args.count {
            Sheet.tones(args[i + 1])
            exit(0)
        } else if let i = args.firstIndex(of: "--island-sheet"), i + 1 < args.count {
            Sheet.render(args[i + 1])
            exit(0)
        } else if let i = args.firstIndex(of: "--buddy-sheet"), i + 1 < args.count {
            buddySheet(args[i + 1])
            exit(0)
        } else if args.contains("--handsfree-sim") {
            handsFreeSim(app: app)
        } else if args.contains("--vision-bench") {
            Task.detached { await VisionBench.run(); exit(0) }
        } else if args.contains("--model-bench") {
            Task.detached { await ModelBench.run(); exit(0) }
        } else if args.contains("--overlay-demo") {
            overlayDemo(app.overlay)
        } else if let i = args.firstIndex(of: "--run"), i + 1 < args.count {
            let text = args[i + 1]
            if let mi = args.firstIndex(of: "--mode"), mi + 1 < args.count, let m = Mode(rawValue: args[mi + 1]) { app.config.mode = m }
            // Never let a test meant for a local mock reach a real endpoint.
            if let want = ProcessInfo.processInfo.environment["SWOOP_BASE_URL"], want != app.config.baseURL {
                print("refusing: SWOOP_BASE_URL not applied (\(app.config.baseURL))"); exit(3)
            }
            print("endpoint: \(app.config.baseURL)  model: \(app.config.model)  screenshots: \(app.config.screenshots)")
            guard let pid = app.agent.targetPID() else { print("no target app"); exit(1) }
            Task.detached {
                let report = await app.agent.perform(text, pid: pid, source: "cli")
                print(report)
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                exit(0)
            }
        }
    }

    /// Every expression on dark and light backgrounds, rendered offscreen to a PNG.
    static func buddySheet(_ path: String) {
        let moods = Mood.allCases
        let cellW: CGFloat = 116, cellH: CGFloat = 136, scale: CGFloat = 3
        let W = cellW * CGFloat(moods.count), H = cellH * 2
        let root = CALayer()
        root.frame = CGRect(x: 0, y: 0, width: W, height: H)
        var buddies: [Buddy] = []
        for (row, dark) in [true, false].enumerated() {
            let bg = CALayer()
            bg.frame = CGRect(x: 0, y: CGFloat(1 - row) * cellH, width: W, height: cellH)
            bg.backgroundColor = dark ? NSColor(srgbRed: 0.06, green: 0.06, blue: 0.08, alpha: 1).cgColor
                                      : NSColor(srgbRed: 0.95, green: 0.95, blue: 0.96, alpha: 1).cgColor
            root.addSublayer(bg)
            for (i, m) in moods.enumerated() {
                let b = Buddy(scale: scale * 2.4)
                b.set(m)
                CATransaction.begin(); CATransaction.setDisableActions(true)
                b.rig.transform = CATransform3DMakeScale(2.4, 2.4, 1)
                b.rig.position = CGPoint(x: CGFloat(i) * cellW + 14, y: bg.frame.maxY - 14)
                CATransaction.commit()
                b.prepareForRender()
                root.addSublayer(b.rig)
                buddies.append(b)
                let t = CATextLayer()
                t.string = m.rawValue
                t.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
                t.fontSize = 12
                t.alignmentMode = .center
                t.contentsScale = scale
                t.foregroundColor = dark ? NSColor(white: 1, alpha: 0.7).cgColor : NSColor(white: 0, alpha: 0.6).cgColor
                t.frame = CGRect(x: CGFloat(i) * cellW, y: bg.frame.minY + 8, width: cellW, height: 16)
                root.addSublayer(t)
            }
        }
        guard let ctx = CGContext(data: nil, width: Int(W * scale), height: Int(H * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        ctx.scaleBy(x: scale, y: scale)
        root.render(in: ctx)
        guard let img = ctx.makeImage() else { return }
        let rep = NSBitmapImageRep(cgImage: img)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        _ = buddies
        print("wrote \(path)")
    }

    /// Feed hands-free a realistic stream of partial transcripts and check it acts while "speech" continues.
    static func handsFreeSim(app: AppDelegate) {
        try? FileManager.default.removeItem(at: stateFile)
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.arguments = ["--fixture"]
        cfg.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: cfg) { running, _ in
            guard let pid = running?.processIdentifier else { print("no test app"); exit(1) }
            DispatchQueue.main.async {
                app.agent.overridePID = pid
                app.config.mode = .background
                // Partial transcripts as the recognizer delivers them (time in seconds from speech start).
                let feed: [(Double, String)] = [
                    (0.00, "search"), (0.18, "search for"), (0.40, "search for Theo"), (0.62, "search for Theo then"),
                    (0.80, "search for Theo then click"), (1.02, "search for Theo then click add"), (1.25, "search for Theo then click add contact"),
                    // silence, then a second utterance in a new segment
                    (2.40, "scroll"), (2.55, "scroll down"),
                ]
                var t0 = Date()
                var allCommits: [(text: String, at: Date)] = []
                func run() {
                    t0 = Date()
                    app.handsFree.simulateStart()
                    for (t, text) in feed {
                        DispatchQueue.main.asyncAfter(deadline: .now() + t) {
                            if text == "scroll" { allCommits += app.handsFree.commits; app.handsFree.simulateStart() }   // the recognizer's next segment
                            app.handsFree.simulateHeard(text)
                        }
                    }
                }
                // Let the test app draw, then read it ahead once.
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                    DistributedNotificationCenter.default().postNotificationName(resetNote, object: nil, userInfo: nil, deliverImmediately: true)
                    app.agent.prefetch(pid: pid)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { run() }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 5.5) {
                        let s = fixtureState()
                        var lines = ["Hands-free simulation (partial transcripts fed with real timing)", ""]
                        for c in allCommits + app.handsFree.commits {
                            lines.append(String(format: "  +%5.0f ms  ran  \u{201C}%@\u{201D}", c.at.timeIntervalSince(t0) * 1000, c.text as NSString))
                        }
                        lines.append("")
                        lines.append("  \u{201C}search for Theo\u{201D} was complete at +620 ms (\u{201C}then\u{201D} heard); \u{201C}add contact\u{201D} finished at +1250 ms; speech went on to +2550 ms")
                        lines.append("  test app: search=\(s["search"] ?? "?") shown=\(s["shown"] ?? "?") added=\(s["add"] ?? "?")")
                        let ok = (s["search"] as? String) == "Theo" && (s["add"] as? Int) == 1
                        lines.append(ok ? "PASS" : "FAIL")
                        let out = lines.joined(separator: "\n")
                        print(out)
                        try? out.write(to: RunLog.file.deletingLastPathComponent().appendingPathComponent("handsfree-sim.txt"), atomically: true, encoding: .utf8)
                        DistributedNotificationCenter.default().postNotificationName(quitNote, object: nil, userInfo: nil, deliverImmediately: true)
                        exit(ok ? 0 : 1)
                    }
                }
            }
        }
    }

    /// Time each installed Ollama model on the real planner path with a realistic screen.
    /// Fly the companion around so its look can be checked (and captured: sharing is on for this run).
    static func overlayDemo(_ o: Overlay) {
        let s = NSScreen.screens.first!.frame
        let cx = s.width / 2, cy = s.height / 2
        let steps: [(Double, () -> Void)] = [
            (0.2, { o.listening("find Mira in Directory") }),
            (1.4, { o.act("Focus \u{201C}Search people\u{201D}", detail: "1.8 ms", at: CGPoint(x: cx - 160, y: cy - 80), rect: CGRect(x: cx - 300, y: cy - 94, width: 280, height: 28)) }),
            (2.4, { o.act("Type \u{201C}Mira\u{201D}", detail: "0.9 ms", at: CGPoint(x: cx - 160, y: cy - 80), rect: CGRect(x: cx - 300, y: cy - 94, width: 280, height: 28)) }),
            (3.4, { o.act("Would click \u{201C}Mira Okonjo\u{201D}", detail: "dry run", at: CGPoint(x: cx + 40, y: cy + 10), rect: CGRect(x: cx - 60, y: cy - 4, width: 220, height: 28), style: .dry) }),
            (4.4, { o.act("Click \u{201C}Send message\u{201D}?", detail: "asks first: send", at: CGPoint(x: cx + 180, y: cy + 120), rect: CGRect(x: cx + 120, y: cy + 106, width: 130, height: 28), style: .warn) }),
            (6.5, { exit(0) }),
        ]
        for (t, f) in steps { DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: f) }
    }

    static let stateFile = RunLog.file.deletingLastPathComponent().appendingPathComponent("fixture-state.json")
    static let resetNote = Notification.Name("dev.swoop.fixture.reset")
    static let quitNote = Notification.Name("dev.swoop.fixture.quit")
    static let focusNotesNote = Notification.Name("dev.swoop.fixture.focusNotes")

    /// The test window as its own process (like any app you would drive), reporting its state to a file.
    static func runFixture() {
        NSApp.setActivationPolicy(.regular)
        let f = Fixture()
        fixture = f
        f.reset()
        f.window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        Timer.scheduledTimer(withTimeInterval: 0.04, repeats: true) { _ in
            let state: [String: Any] = ["search": f.search.stringValue, "shown": f.shown.count, "add": f.addCount,
                                        "notes": f.notes.stringValue, "passwordLength": f.password.stringValue.count,
                                        "selected": f.selectedName ?? "", "changedAt": f.changedAt]
            if let d = try? JSONSerialization.data(withJSONObject: state) { try? d.write(to: stateFile, options: .atomic) }
        }
        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(forName: resetNote, object: nil, queue: .main) { _ in f.reset(); f.window.makeKeyAndOrderFront(nil) }
        dnc.addObserver(forName: quitNote, object: nil, queue: .main) { _ in exit(0) }
        dnc.addObserver(forName: focusNotesNote, object: nil, queue: .main) { _ in f.window.makeFirstResponder(f.notes) }
    }

    static func fixtureState() -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(contentsOf: stateFile))) as? [String: Any] ?? [:]
    }

    /// Drive the test window in a separate process through real Accessibility calls, the way Swoop drives any app,
    /// with the window read ahead of time exactly as push-to-talk does, and check the results.
    static func selfTest(app: AppDelegate, exitWhenDone: Bool) {
        guard AX.trusted(prompt: true) else {
            let msg = "Self-test needs Accessibility for Swoop (System Settings \u{203A} Privacy & Security \u{203A} Accessibility)."
            app.overlay.message("Self-test needs Accessibility", style: .warn, hold: 4)
            write(msg)
            if exitWhenDone { print(msg); DispatchQueue.main.asyncAfter(deadline: .now() + 1) { exit(2) } }
            return
        }
        try? FileManager.default.removeItem(at: stateFile)
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.arguments = ["--fixture"]
        cfg.createsNewApplicationInstance = true
        cfg.activates = true
        let savedMode = app.config.mode

        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: cfg) { running, _ in
            guard let pid = running?.processIdentifier else { write("Could not start the test window"); return }
            Task.detached {
                // Wait for the window and its first state report.
                for _ in 0..<100 where !(AX.hasWindow(pid: pid) && !fixtureState().isEmpty) {
                    try? await Task.sleep(nanoseconds: 50_000_000)
                }
                var lines: [String] = ["Swoop self-test \u{00B7} \(Date())",
                                       "Target: a separate test app driven through Accessibility. Window read ahead, as while you talk.", ""]
                var passed = 0, total = 0
                var critical: [Double] = []
                var reactions: [Double] = []

                func check(_ name: String, _ text: String, mode: Mode, script: [[String]]? = nil, hooks: [Int: () async -> Void] = [:],
                           _ ok: @escaping ([String: Any]) -> Bool) async {
                    total += 1
                    DistributedNotificationCenter.default().postNotificationName(resetNote, object: nil, userInfo: nil, deliverImmediately: true)
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    app.config.mode = mode
                    app.agent.prefetch(pid: pid)
                    for _ in 0..<40 where app.agent.cachedSnapshotMs(pid) == nil { try? await Task.sleep(nanoseconds: 10_000_000) }
                    let readMs = app.agent.cachedSnapshotMs(pid) ?? 0
                    Planner.script = script
                    Planner.beforeLines = hooks
                    Planner.scriptTurn = 0
                    let started = Timeline.now()
                    _ = await app.agent.perform(text, pid: pid, source: "selftest")
                    Planner.script = nil
                    Planner.beforeLines = [:]
                    try? await Task.sleep(nanoseconds: 200_000_000)
                    let state = fixtureState()
                    let good = ok(state)
                    let changed = (state["changedAt"] as? NSNumber)?.uint64Value ?? 0
                    let reacted = changed > started ? String(format: "app reacted %6.2f ms", Timeline.ms(started, changed)) : "no app change     "
                    if changed > started { reactions.append(Timeline.ms(started, changed)) }
                    if good { passed += 1 }
                    let ms = app.agent.lastLocalMs
                    if ms > 0 { critical.append(ms) }
                    lines.append(String(format: "%@  %-46@ dispatched %6.2f ms   %@   (read ahead %5.1f ms)   %@", good ? "PASS" : "FAIL",
                                        "\(name): \u{201C}\(text)\u{201D}" as NSString, ms, reacted as NSString, readMs, app.agent.lastOutcome as NSString))
                }

                await check("search", "search for Theo", mode: .background) { ($0["search"] as? String) == "Theo" && ($0["shown"] as? Int) == 1 }
                await check("button", "click Add contact", mode: .background) { ($0["add"] as? Int) == 1 }
                await check("field", "type Lunch at 1 into the notes field", mode: .background) { ($0["notes"] as? String) == "Lunch at 1" }
                await check("row", "select Ines Duarte", mode: .background) { ($0["selected"] as? String) == "Ines Duarte" }
                await check("dry run", "click Add contact", mode: .dry) { ($0["add"] as? Int) == 0 }
                await check("no match", "click Download report", mode: .background) {
                    // Nothing on screen matches: no click at all. Without a model it ends unresolved; with one, the model finds nothing to do.
                    let o = app.agent.lastOutcome
                    return ($0["add"] as? Int) == 0 && (o.hasPrefix("unresolved") || o == "done" || o == "no actions")
                }
                await check("password hand-off", "type hunter2 into the password field", mode: .background) {
                    ($0["passwordLength"] as? Int) == 0 && app.agent.lastOutcome.contains("handed to you")
                }
                await check("where is", "where is the Add contact button", mode: .background) { ($0["add"] as? Int) == 0 && app.agent.lastOutcome == "done" }
                await check("guide mode", "click Add contact", mode: .guide) { ($0["add"] as? Int) == 0 && app.agent.lastOutcome == "done" }

                // The model path, with a scripted model (no network): NOCA's two habits.
                await check("no replay", "do the scripted add", mode: .background,
                            script: [["click Add contact"], ["click Add contact"], ["done"]]) {
                    ($0["add"] as? Int) == 1 && app.agent.lastReport.contains("Skip repeat")
                }
                await check("typed once", "do the scripted note", mode: .background,
                            script: [["click Notes", "type \"Lunch at 1\""], ["type \"Lunch at 1\""], ["done"]]) {
                    ($0["notes"] as? String) == "Lunch at 1" && app.agent.lastReport.contains("Skip repeat")
                }
                await check("look again", "do the scripted add", mode: .background,
                            script: [["click Add contact"], ["click Add contact"], ["done"]],
                            hooks: [0: {
                                // The app changes on its own after the window was read and before the step runs.
                                DistributedNotificationCenter.default().postNotificationName(focusNotesNote, object: nil, userInfo: nil, deliverImmediately: true)
                                try? await Task.sleep(nanoseconds: 250_000_000)
                            }]) {
                    ($0["add"] as? Int) == 1 && app.agent.lastReport.contains("Hold:")
                }

                app.config.mode = savedMode
                DistributedNotificationCenter.default().postNotificationName(quitNote, object: nil, userInfo: nil, deliverImmediately: true)
                let sorted = critical.sorted()
                lines.append("")
                if !sorted.isEmpty {
                    lines.append(String(format: "Request understood -> last action dispatched: median %.2f ms, worst %.2f ms",
                                        sorted[sorted.count / 2], sorted.last!))
                }
                let rs = reactions.sorted()
                if !rs.isEmpty {
                    lines.append(String(format: "Request understood -> app state changed: median %.2f ms, worst %.2f ms", rs[rs.count / 2], rs.last!))
                }
                lines.append("\(passed)/\(total) passed")
                let text = lines.joined(separator: "\n")
                write(text)
                print(text)
                app.overlay.message("Self-test: \(passed)/\(total) passed", detail: "~/Library/Logs/Swoop/selftest.txt",
                                    style: passed == total ? .done : .error, hold: 4)
                if exitWhenDone {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    exit(passed == total ? 0 : 1)
                }
            }
        }
    }

    static func write(_ text: String) {
        let url = RunLog.file.deletingLastPathComponent().appendingPathComponent("selftest.txt")
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }
}
