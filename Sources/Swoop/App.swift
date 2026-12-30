import AppKit
import Carbon.HIToolbox
import SwoopCore

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let config = Config.load()
    lazy var overlay = Overlay(config: config)
    lazy var agent = Agent(config: config, overlay: overlay)
    let input = InputMonitor()
    let listener = Listener()
    let panel = CommandPanel()
    lazy var server = AgentServer(app: self)
    lazy var handsFree = HandsFree(app: self)
    lazy var island = Island(config: config)
    private var statusItem: NSStatusItem!
    private var talking = false
    private var lastOtherApp: NSRunningApplication?   // the app you were in before clicking Swoop's Dock icon
    let args = CommandLine.arguments
    /// One-off runs (tests, sheets, benchmarks): a second copy of Swoop that quits by itself, with no menu bar icon of its
    /// own (two icons would look like two Swoops), and no island for the ones that draw nothing on screen.
    static let diagnosticFlags = ["--bench", "--chip-demo", "--chip-stop-test", "--face-demo", "--tone-sheet", "--app-icon", "--icon-options", "--face-sheet", "--ui-sheet", "--update-check", "--console-shot", "--export-logs", "--call-audio-test", "--vision-bench", "--e2e", "--overlay-demo", "--run", "--buddy-sheet",
                                  "--island-sheet", "--model-bench", "--handsfree-sim", "--set-nvidia-key", "--set-groq-key"]
    static let headlessFlags = ["--bench", "--tone-sheet", "--app-icon", "--icon-options", "--face-sheet", "--ui-sheet", "--update-check", "--console-shot", "--export-logs", "--call-audio-test", "--vision-bench", "--buddy-sheet", "--island-sheet", "--model-bench", "--set-nvidia-key", "--set-groq-key"]
    var isDiagnostic: Bool { AppDelegate.diagnosticFlags.contains(where: args.contains) }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if args.contains("--fixture") { Diagnostics.runFixture(); return }
        AppDelegate.installEditMenu()
        if !isDiagnostic { Sounds.prepare() }
        if args.contains("--overlay-demo") { config.overlayInScreenshots = true }
        DispatchQueue.global(qos: .utility).async { AppIndex.shared.refresh() }
        overlay.setup()
        overlay.island = island
        if !AppDelegate.headlessFlags.contains(where: args.contains) { island.setup() }
        island.onClick = { [weak self] in self?.handsFree.toggle() }
        island.onRightClick = { [weak self] in self?.popUpMenu() }
        // The chip's stop: whatever is running, and listening too.
        island.chip.onStop = { [weak self] in
            guard let self else { return }
            if Speaker.shared.isSpeaking { Speaker.shared.stop() }
            if self.agent.isBusy { self.agent.stop() }
            self.handsFree.stopEverything()
        }
        // A click on the chip's blossom: listening off (or on again while a request is still working).
        island.chip.onToggle = { [weak self] in self?.handsFree.toggle() }
        Speaker.shared.onCaption = { [weak self] text, n in
            guard let self, self.overlay.islandOn else { return }
            if let text { self.island.caption(text, spokenUpTo: n) } else { self.island.settle(after: 1.4) }
        }
        input.onPointerAction = { [weak self] in
            guard let self, self.overlay.hasInk else { return }
            self.overlay.eraseInk(drawnBefore: Date().addingTimeInterval(-1.0))
        }
        agent.input = input
        if !isDiagnostic { setupStatusItem() }   // test copies show no second icon

        input.onTalkDown = { [weak self] in self?.talkDown() }
        input.onTalkUp = { [weak self] in self?.talkUp() }
        input.onTalkCancel = { [weak self] in self?.talkCancel() }
        input.onDoubleEscape = { [weak self] in
            // Esc is everyday (Figma deselect, closing dialogs): stay out of the way unless Swoop is doing something.
            // Hands-free keeps listening; double-tap right ⌥/⌘ turns it off.
            guard let self else { return }
            let running = self.agent.isBusy
            let speaking = Speaker.shared.isSpeaking
            let inked = self.overlay.hasInk
            guard running || speaking || inked else { return }
            if speaking { Speaker.shared.stop() }
            if running { self.agent.stop() }
            if inked { self.overlay.eraseInk() }
        }
        input.onDoubleOption = { [weak self] in self?.handsFree.toggle() }
        input.onStopShortcut = { [weak self] in
            guard let self else { return }
            if Speaker.shared.isSpeaking { Speaker.shared.stop() }
            if self.agent.isBusy { self.agent.stop() }
        }
        input.pushToTalkEnabled = { [weak self] in (self?.config.holdToTalk ?? false) && !(self?.handsFree.active ?? false) }
        agent.muteSpeech = { [weak self] in self?.handsFree.active ?? false }
        agent.handsFreeOn = { [weak self] in self?.handsFree.active ?? false }
        input.start()

        listener.onPartial = { [weak self] t in self?.overlay.partial(t) }
        listener.onLevel = { [weak self] v in self?.overlay.level(v) }
        panel.onShow = { [weak self] in self?.agent.prefetch() }
        panel.onSubmit = { [weak self] text in
            guard let self else { return }
            // The menu bar icon can hide behind the notch when the bar is full: "swoop menu" opens it at the pointer.
            if ["swoop menu", "menu", "swoop settings", "settings for swoop"].contains(Norm.text(text)) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { self.popUpMenu() }
                return
            }
            self.agent.handle(text, source: "typed")
        }
        panel.modeTitle = { [weak self] in self?.config.mode.title ?? "" }
        Hotkey.register(id: 1, keyCode: kVK_Space, modifiers: controlKey | optionKey) { [weak self] in self?.panel.toggle() }

        if AppDelegate.diagnosticFlags.contains(where: args.contains) {
            Diagnostics.handle(args, app: self)
            return
        }
        // In the Dock (the bundle starts as a menu bar app; this makes it a Dock app while it runs).
        if config.showInDock { NSApp.setActivationPolicy(.regular); DockFace.shared.install() }
        // Detailed logging for testing, when it was left on.
        if config.debugLog { DebugLog.set(true, app: self) }
        // The welcome screens, once.
        if !config.onboarded { DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.openOnboarding() } }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            if let a = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, a.processIdentifier != getpid() { self?.lastOtherApp = a }
        }
        onboarding()
        server.start()
        // Listening was on when Swoop last ran (a restart after an update): carry on listening.
        if config.handsFreeOn && Listener.authorized && AX.trusted(prompt: false) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in self?.handsFree.start() }
        }
        chooseLocalModelIfNeeded()
    }

    /// No API key but Ollama is running: use the fastest local model that plans well, and keep it warm.
    private func chooseLocalModelIfNeeded() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            let local = Planner.ollamaModels()
            Planner.ollamaModelsCached = local
            if Keychain.apiKey == nil, !self.config.model.hasPrefix("ollama:"), !self.config.model.hasPrefix("nvidia:"),
               self.config.model != "none", !local.isEmpty {
                let pick = ["gemma4:e4b", "gemma3:4b", "qwen3:14b"].first(where: local.contains) ?? local[0]
                self.config.model = "ollama:" + pick
                self.config.save()
            }
            if self.config.model.hasPrefix("ollama:") || self.config.model.hasPrefix("nvidia:") { self.agent.planner.prewarm() }
        }
    }

    func applicationWillTerminate(_ notification: Notification) { server.stop() }

    private func onboarding() {
        let trusted = AX.trusted(prompt: true)
        if !trusted {
            overlay.message("Swoop needs Accessibility", detail: "System Settings \u{203A} Privacy & Security \u{203A} Accessibility", style: .warn, hold: 8)
            return
        }
        if !Listener.authorized {
            Listener.requestPermissions { [weak self] ok in
                self?.overlay.message(ok ? "Hold right \u{2325} and talk" : "Voice needs Microphone and Speech Recognition",
                                      detail: ok ? "or press \u{2303}\u{2325}Space to type" : "Typing works: \u{2303}\u{2325}Space", style: ok ? .info : .warn, hold: 5)
            }
        } else {
            overlay.message("Swoop is ready", detail: "Hold right \u{2325} to talk \u{00B7} \u{2303}\u{2325}Space to type", style: .info, hold: 3)
        }
    }

    // MARK: Push to talk

    private func talkDown() {
        guard !talking else { return }
        guard Listener.authorized else {
            Listener.requestPermissions { [weak self] ok in
                if !ok { self?.overlay.message("Allow Microphone and Speech Recognition for Swoop", style: .warn, hold: 4) }
            }
            return
        }
        agent.stop(silent: true)
        Speaker.shared.stop()
        agent.prefetch()
        listener.captureAudio = useGroq
        overlay.listening()
        do {
            try listener.start(context: agent.vocabulary)
            talking = true
            setStatusIcon(listening: true)
        } catch {
            overlay.message("Microphone unavailable", detail: error.localizedDescription, style: .warn)
        }
    }

    private func talkUp() {
        guard talking else { return }
        talking = false
        setStatusIcon(listening: false)
        let released = Timeline.now()
        listener.stop { [weak self] text in
            guard let self else { return }
            guard self.useGroq else {
                let speechMs = Timeline.ms(released, Timeline.now())
                self.agent.handle(text, heardAt: Timeline.now(), source: "voice", speechMs: speechMs)
                return
            }
            // Whisper on Groq for the words; the Mac's own transcript if Groq is slow or fails.
            let audio = self.listener.segmentAudio()
            let vocab = self.agent.vocabulary.prefix(80).joined(separator: ", ")
            Task.detached(priority: .userInitiated) { [weak self] in
                let better = await Groq.transcribe(audio, prompt: "Commands to a Mac: " + vocab) ?? text
                let speechMs = Timeline.ms(released, Timeline.now())
                DispatchQueue.main.async { self?.agent.handle(better, heardAt: Timeline.now(), source: "voice", speechMs: speechMs) }
            }
        }
    }

    private func talkCancel() {
        guard talking else { return }
        talking = false
        setStatusIcon(listening: false)
        listener.cancel()
        overlay.hide()
    }

    // MARK: Menu bar

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        setStatusIcon(listening: false)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    /// A menu bar app has no menus of its own, and without an Edit menu ⌘V, ⌘C and ⌘A do nothing in its
    /// dialogs (the key fields). This hidden main menu makes them work.
    static func installEditMenu() {
        let main = NSMenu()
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        NSApp.mainMenu = main
    }

    /// Swoop's menu at the pointer, for when the menu bar icon is hidden behind the notch.
    func popUpMenu() {
        guard let menu = statusItem?.menu else { return }
        NSApp.activate()
        menuNeedsUpdate(menu)
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    func setStatusIcon(listening: Bool) {
        DispatchQueue.main.async {
            // The character as a menu bar glyph: eyes open while it listens, shut while it is off.
            self.statusItem?.button?.image = IconArt.menuBarImage(awake: listening || self.handsFree.active)
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let head = NSMenuItem(title: "Swoop", action: nil, keyEquivalent: "")
        head.attributedTitle = NSAttributedString(string: "Swoop", attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .bold)])
        menu.addItem(head)
        let trusted = AX.trusted(prompt: false)
        menu.addItem(disabled(trusted ? "Hold right \u{2325} to talk" : "Needs Accessibility (see Permissions)"))
        let hf = item("Hands-free listening  (double-tap right \u{2325} or \u{2318})", #selector(toggleHandsFree))
        hf.state = handsFree.active ? .on : .off
        menu.addItem(hf)
        let hold = item("Hold right \u{2325} to talk", #selector(toggleHoldToTalk))
        hold.state = config.holdToTalk ? .on : .off
        menu.addItem(hold)
        menu.addItem(item("Type a command\u{2026}  \u{2303}\u{2325}Space", #selector(showPanel)))
        menu.addItem(item("Open Console\u{2026}", #selector(openConsole)))
        menu.addItem(.separator())

        menu.addItem(disabled("Mode"))
        for m in Mode.allCases {
            let i = item("\(m.title)  \u{00B7}  \(m.blurb)", #selector(setMode(_:)))
            i.representedObject = m.rawValue
            i.state = config.mode == m ? .on : .off
            menu.addItem(i)
        }
        menu.addItem(.separator())

        let modelMenu = NSMenu()
        var choices = Config.models
        let local = Planner.ollamaModels()
        if !local.isEmpty { choices.insert(contentsOf: local.map { ("ollama:" + $0, "\($0) (Ollama, on this Mac)") }, at: choices.count - 1) }
        if Keychain.hasNvidiaKey || config.model.hasPrefix("nvidia:") { choices.insert(contentsOf: Planner.nvidiaModels, at: choices.count - 1) }
        if Keychain.hasGroqKey || config.model.hasPrefix("groq:") { choices.insert(contentsOf: Planner.groqModels, at: choices.count - 1) }
        for (id, title) in choices {
            let i = item(title, #selector(setModel(_:)))
            i.representedObject = id
            i.state = config.model == id ? .on : .off
            modelMenu.addItem(i)
        }
        modelMenu.addItem(.separator())
        modelMenu.addItem(disabled("Look at the screen"))
        for (v, t) in [("auto", "When the task needs it"), ("always", "Always"), ("never", "Never")] {
            let i = item(t, #selector(setScreenshots(_:)))
            i.representedObject = v
            i.state = config.screenshots == v ? .on : .off
            modelMenu.addItem(i)
        }
        modelMenu.addItem(.separator())
        modelMenu.addItem(disabled("Looking with"))
        for (v, t) in [("groq-first", "Qwen on Groq first, Gemma in between (fastest)"), ("local", "Gemma on this Mac only (private)")] {
            let i = item(t, #selector(setVision(_:)))
            i.representedObject = v
            i.state = config.vision == v ? .on : .off
            modelMenu.addItem(i)
        }
        for (v, t) in [("gemma4:e4b", "Gemma E4B (lighter, faster)"), ("gemma4:26b", "Gemma 26B (stronger, more memory)")] {
            let i = item(t, #selector(setLocalVision(_:)))
            i.representedObject = v
            i.state = config.localVision == v ? .on : .off
            modelMenu.addItem(i)
        }
        let keep = item("Keep Gemma loaded while listening", #selector(toggleKeepVision))
        keep.state = config.keepVision ? .on : .off
        modelMenu.addItem(keep)
        let modelItem = NSMenuItem(title: "Model: " + (choices.first { $0.id == config.model }?.title ?? config.model), action: nil, keyEquivalent: "")
        modelItem.submenu = modelMenu
        menu.addItem(modelItem)
        let today = Usage.today()
        modelMenu.addItem(.separator())
        modelMenu.addItem(disabled("Today: \(today.requests) model calls \u{00B7} \(Usage.short(today.tokens)) tokens"
                                   + (config.dailyTokenLimit > 0 ? " of \(Usage.short(config.dailyTokenLimit))" : "")))
        let hasKey = Keychain.apiKey != nil
        menu.addItem(item(hasKey ? "Replace API key\u{2026}" : "Set API key\u{2026}", #selector(setKey)))
        if Keychain.has() { menu.addItem(item("Remove API key", #selector(removeKey))) }
        menu.addItem(item(Keychain.hasNvidiaKey ? "Replace NVIDIA API key\u{2026}" : "Set NVIDIA API key\u{2026}", #selector(setNvidiaKey)))
        if Keychain.has(Keychain.nvidiaService) { menu.addItem(item("Remove NVIDIA API key", #selector(removeNvidiaKey))) }
        menu.addItem(.separator())

        menu.addItem(item("Last run timings\u{2026}", #selector(showLastRun)))
        menu.addItem(item("Run speed test\u{2026}", #selector(runBench)))
        menu.addItem(item("Run self-test (opens a test window)", #selector(runSelfTest)))
        menu.addItem(item("Open run log", #selector(openLog)))
        menu.addItem(.separator())

        let perms = NSMenu()
        for (title, pane) in [("Accessibility", "Privacy_Accessibility"), ("Microphone", "Privacy_Microphone"),
                              ("Speech Recognition", "Privacy_SpeechRecognition"), ("Screen Recording", "Privacy_ScreenCapture")] {
            let i = item(title, #selector(openPane(_:)))
            i.representedObject = pane
            perms.addItem(i)
        }
        let permItem = NSMenuItem(title: "Permissions", action: nil, keyEquivalent: "")
        permItem.submenu = perms
        menu.addItem(permItem)
        let askMoney = item("Ask first: only money and permanent deletes", #selector(setConfirm(_:)))
        askMoney.representedObject = "money"; askMoney.state = config.confirmLevel == .money ? .on : .off
        menu.addItem(askMoney)
        let askMore = item("Ask first: also sending, deleting, quitting", #selector(setConfirm(_:)))
        askMore.representedObject = "standard"; askMore.state = config.confirmLevel == .standard ? .on : .off
        menu.addItem(askMore)
        let speechMenu = NSMenu()
        for (v, t) in [("apple", "On this Mac: fastest, acts while you talk"), ("groq", "Groq Whisper: more accurate, about half a second, audio goes to Groq")] {
            let i = item(t, #selector(setTranscriber(_:)))
            i.representedObject = v
            i.state = config.transcriber == v ? .on : .off
            if v == "groq" && !Keychain.hasGroqKey { i.title += " (set a Groq key first)" }
            speechMenu.addItem(i)
        }
        speechMenu.addItem(.separator())
        speechMenu.addItem(item(Keychain.hasGroqKey ? "Replace Groq API key\u{2026}" : "Set Groq API key\u{2026}", #selector(setGroqKey)))
        if Keychain.has(Keychain.groqService) { speechMenu.addItem(item("Remove Groq API key", #selector(removeGroqKey))) }
        let speechItem = NSMenuItem(title: "Speech recognition: " + (useGroq ? "Groq Whisper" : "on this Mac"), action: nil, keyEquivalent: "")
        speechItem.submenu = speechMenu
        menu.addItem(speechItem)
        let talkMenu = NSMenu()
        for (v, t) in [("voice", "When I talk to it"), ("always", "Always, even for typed requests"), ("off", "Never")] {
            let i = item(t, #selector(setTalk(_:)))
            i.representedObject = v
            i.state = config.talk == v ? .on : .off
            talkMenu.addItem(i)
        }
        let talkItem = NSMenuItem(title: "Talk back", action: nil, keyEquivalent: "")
        talkItem.submenu = talkMenu
        menu.addItem(talkItem)
        let paceMenu = NSMenu()
        for (v, t) in [("fast", "Fast (no pauses)"), ("balanced", "Balanced"), ("deliberate", "Deliberate (pauses so people can follow)")] {
            let i = item(t, #selector(setPace(_:)))
            i.representedObject = v
            i.state = config.pace == v ? .on : .off
            paceMenu.addItem(i)
        }
        let paceItem = NSMenuItem(title: "Action speed", action: nil, keyEquivalent: "")
        paceItem.submenu = paceMenu
        menu.addItem(paceItem)
        let isl = item("Status at the top of the screen", #selector(toggleIsland))
        isl.state = config.island ? .on : .off
        menu.addItem(isl)
        if config.island {
            let hov = item("Show status only when I hover the notch", #selector(toggleIslandOnHover))
            hov.state = config.islandOnHover ? .on : .off
            menu.addItem(hov)
            let idle = item("Keep the Swoop mark beside the notch", #selector(toggleIslandIdle))
            idle.state = config.islandIdle ? .on : .off
            menu.addItem(idle)
            let chip = item("Show Listening / Working with a stop button", #selector(toggleStatusChip))
            chip.state = config.statusChip ? .on : .off
            menu.addItem(chip)
        }
        let person = item("Act like a person (Spotlight for apps, click over shortcuts)", #selector(togglePerson))
        person.state = config.actLikeAPerson ? .on : .off
        menu.addItem(person)
        let snd = item("Sounds", #selector(toggleSounds))
        snd.state = config.sounds ? .on : .off
        menu.addItem(snd)
        if let pid = agent.targetPID(), let app = NSRunningApplication(processIdentifier: pid), let bid = app.bundleIdentifier {
            let blocked = config.blockedApps.contains(bid)
            let b = item(blocked ? "Allow Swoop in \u{201C}\(app.localizedName ?? bid)\u{201D}" : "Never touch \u{201C}\(app.localizedName ?? bid)\u{201D}", #selector(toggleBlock(_:)))
            b.representedObject = bid
            menu.addItem(b)
        }
        let agents = item("Let agents use Swoop (MCP)", #selector(toggleAgents))
        agents.state = config.allowAgents ? .on : .off
        menu.addItem(agents)
        menu.addItem(item("Copy Claude Code setup command", #selector(copySetup)))
        let dock = item("Show Swoop in the Dock", #selector(toggleShowInDock))
        dock.state = config.showInDock ? .on : .off
        menu.addItem(dock)
        let rec = item("Show Swoop in screen recordings and shares", #selector(toggleRecording))
        rec.state = config.overlayInScreenshots ? .on : .off
        menu.addItem(rec)
        menu.addItem(.separator())
        menu.addItem(item("Quit Swoop", #selector(quit), key: "q"))
    }

    private func item(_ title: String, _ sel: Selector, key: String = "") -> NSMenuItem {
        let i = NSMenuItem(title: title, action: sel, keyEquivalent: key)
        i.target = self
        return i
    }

    private func disabled(_ title: String) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        i.isEnabled = false
        return i
    }

    @objc private func showPanel() { panel.show() }
    @objc private func toggleHandsFree() { handsFree.toggle() }
    @objc private func toggleHoldToTalk() { config.holdToTalk.toggle(); config.save() }

    @objc private func setMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let m = Mode(rawValue: raw) else { return }
        config.mode = m
        config.save()
        overlay.message("\(m.title) mode", detail: m.blurb, style: m == .dry ? .dry : .info, hold: 2)
    }

    @objc private func setModel(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        config.model = id
        config.save()
    }

    @objc private func setScreenshots(_ sender: NSMenuItem) {
        guard let v = sender.representedObject as? String else { return }
        config.screenshots = v
        config.save()
    }

    @objc private func setKey() {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Anthropic API key"
        alert.informativeText = "Used only for requests the instant grammar can\u{2019}t handle. Stored in a private file only your account can read and sent only to \(config.baseURL)."
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.placeholderString = "sk-ant-\u{2026}"
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let key = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        if Keychain.save(key) {
            overlay.message("API key saved", style: .info, hold: 1.5)
            agent.planner.prewarm()
        } else {
            overlay.message("Couldn\u{2019}t save the key", style: .warn)
        }
    }

    @objc private func removeKey() { Keychain.delete() }

    @objc private func setNvidiaKey() {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "NVIDIA API key"
        alert.informativeText = "From build.nvidia.com. Used only for requests the instant grammar can\u{2019}t handle, and only when an NVIDIA model is chosen under Model. "
            + "The element list of the window you are working in is sent to integrate.api.nvidia.com; screenshots stay on this Mac. Stored in a private file only your account can read."
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.placeholderString = "nvapi-\u{2026}"
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let key = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        if Keychain.save(key, Keychain.nvidiaService) {
            overlay.message("NVIDIA key saved", detail: "Pick an NVIDIA model under Model", style: .info, hold: 2.5)
        } else {
            overlay.message("Couldn\u{2019}t save the key", style: .warn)
        }
    }

    @objc private func removeNvidiaKey() {
        Keychain.delete(Keychain.nvidiaService)
        if config.model.hasPrefix("nvidia:") { config.model = "none"; chooseLocalModelIfNeeded() }
    }

    @objc private func showLastRun() {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Last run"
        let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: 520, height: 260))
        tv.string = agent.lastReport
        tv.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        tv.isEditable = false
        let scroll = NSScrollView(frame: tv.frame)
        scroll.documentView = tv
        scroll.hasVerticalScroller = true
        alert.accessoryView = scroll
        alert.runModal()
    }

    @objc private func runBench() {
        let pid = agent.targetPID()
        DispatchQueue.global(qos: .userInitiated).async {
            var text = Bench.synthetic()
            if let pid { text += "\n\n" + Bench.snapshots(pid: pid) }
            DispatchQueue.main.async {
                NSApp.activate()
                let alert = NSAlert()
                alert.messageText = "Speed test"
                let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: 560, height: 300))
                tv.string = text
                tv.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
                tv.isEditable = false
                let scroll = NSScrollView(frame: tv.frame)
                scroll.documentView = tv
                scroll.hasVerticalScroller = true
                alert.accessoryView = scroll
                alert.runModal()
            }
        }
    }

    @objc private func runSelfTest() { Diagnostics.selfTest(app: self, exitWhenDone: false) }

    @objc private func openLog() { NSWorkspace.shared.open(RunLog.file) }

    @objc private func openPane(_ sender: NSMenuItem) {
        guard let pane = sender.representedObject as? String,
              let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func toggleRecording() {
        config.overlayInScreenshots.toggle()
        config.save()
        overlay.updateSharing()
    }

    @objc private func setConfirm(_ sender: NSMenuItem) {
        guard let v = sender.representedObject as? String, let l = Risk.Level(rawValue: v) else { return }
        config.confirmLevel = l
        config.save()
    }

    @objc private func toggleAgents() {
        config.allowAgents.toggle()
        config.save()
    }

    static var setupCommand: String {
        let exe = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/Swoop").path
        return "claude mcp add swoop -- \"\(exe)\" --mcp"
    }

    @objc private func copySetup() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(AppDelegate.setupCommand, forType: .string)
        overlay.message("Copied", detail: "Paste it in a terminal to add Swoop to Claude Code", style: .info, hold: 2.5)
    }

    var useGroq: Bool { config.transcriber == "groq" && Keychain.hasGroqKey }

    @objc private func setTranscriber(_ sender: NSMenuItem) {
        guard let v = sender.representedObject as? String else { return }
        if v == "groq" && !Keychain.hasGroqKey { setGroqKey(); guard Keychain.hasGroqKey else { return } }
        config.transcriber = v
        config.save()
        // Hands-free picks up the change when it next starts.
        if handsFree.active { handsFree.stop(silent: true); handsFree.start() }
        overlay.message(v == "groq" ? "Speech: Groq Whisper" : "Speech: on this Mac", style: .done, hold: 2)
    }

    @objc private func setGroqKey() {
        if AppDelegate.askKey(title: "Groq API key", info: "From console.groq.com (free). Used only for speech recognition when Groq Whisper is chosen: "
                                + "the audio of each phrase you say to Swoop is sent to api.groq.com. Stored in a private file only your account can read.",
                              placeholder: "gsk_\u{2026}", service: Keychain.groqService) {
            overlay.message("Groq key saved", detail: "Speech recognition \u{203A} Groq Whisper", style: .done, hold: 2.5)
        }
    }

    @objc private func removeGroqKey() {
        Keychain.delete(Keychain.groqService)
        if config.transcriber == "groq" { config.transcriber = "apple"; config.save() }
    }

    /// A key dialog with a Paste button (pasting into a menu-bar app's dialog is fiddly). Saves to the private key file; never logs the key.
    static func askKey(title: String, info: String, placeholder: String, service: String) -> Bool {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = info
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 340, height: 24))
        field.placeholderString = placeholder
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Paste from Clipboard")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        let answer = alert.runModal()
        var key = ""
        if answer == .alertFirstButtonReturn { key = field.stringValue }
        if answer == .alertSecondButtonReturn { key = NSPasteboard.general.string(forType: .string) ?? "" }
        key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        return !key.isEmpty && !key.contains(" ") && Keychain.save(key, service)
    }

    // MARK: Dock

    /// A click on the Dock icon: listening on or off, and you stay in the app you were in.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        handsFree.toggle()
        lastOtherApp?.activate()
        return false
    }

    /// Right-click on the Dock icon: a short menu of the main actions. Settings stay in the menu bar.
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let m = NSMenu()
        m.addItem(item("Open Console\u{2026}", #selector(openConsole)))
        m.addItem(.separator())
        m.addItem(item(handsFree.active ? "Stop listening" : "Start listening", #selector(toggleHandsFree)))
        m.addItem(item("Type a command\u{2026}", #selector(showPanel)))
        m.addItem(.separator())
        m.addItem(item("Open run log", #selector(openLog)))
        m.addItem(item("Export logs\u{2026}", #selector(exportLogs)))
        m.addItem(item("Hide from the Dock", #selector(toggleShowInDock)))
        return m
    }

    @objc private func toggleShowInDock() {
        config.showInDock.toggle()
        config.save()
        NSApp.setActivationPolicy(config.showInDock ? .regular : .accessory)
        if config.showInDock { DockFace.shared.install() } else { DockFace.shared.uninstall() }
    }

    @objc private func setVision(_ sender: NSMenuItem) {
        guard let v = sender.representedObject as? String else { return }
        config.vision = v
        config.save()
    }

    @objc private func setLocalVision(_ sender: NSMenuItem) {
        guard let v = sender.representedObject as? String else { return }
        Planner.releaseVision()          // the old one goes
        config.localVision = v
        config.save()
        Planner.visionResolved = nil
        if handsFree.active && config.keepVision { Task.detached { _ = await Planner.warmVision(keep: true) } }
    }

    @objc private func toggleKeepVision() {
        config.keepVision.toggle()
        config.save()
        if !config.keepVision { Planner.releaseVision() } else if handsFree.active { Task.detached { _ = await Planner.warmVision(keep: true) } }
    }

    @objc private func setPace(_ sender: NSMenuItem) {
        guard let v = sender.representedObject as? String else { return }
        config.pace = v
        config.save()
    }

    @objc private func setTalk(_ sender: NSMenuItem) {
        guard let v = sender.representedObject as? String else { return }
        config.talk = v
        config.save()
        if v == "off" { Speaker.shared.stop() }
    }

    @objc private func toggleIsland() {
        config.island.toggle()
        config.save()
        overlay.applyIsland()
    }

    @objc private func toggleStatusChip() {
        config.statusChip.toggle()
        config.save()
        island.refreshChip()
    }

    @objc private func toggleIslandOnHover() {
        config.islandOnHover.toggle()
        config.save()
        island.settle()
    }

    @objc private func toggleIslandIdle() {
        config.islandIdle.toggle()
        config.save()
        island.settle()
    }

    @objc private func togglePerson() {
        config.actLikeAPerson.toggle()
        config.save()
    }

    @objc private func toggleSounds() {
        config.sounds.toggle()
        config.save()
    }

    @objc private func toggleBlock(_ sender: NSMenuItem) {
        guard let bid = sender.representedObject as? String else { return }
        if let i = config.blockedApps.firstIndex(of: bid) { config.blockedApps.remove(at: i) } else { config.blockedApps.append(bid) }
        config.save()
    }

    @objc private func quit() { NSApp.terminate(nil) }
}

// MARK: Console and onboarding hooks (the same effects as the menu bar menu)

extension AppDelegate {
    var isListening: Bool { handsFree.active }
    func setListening(_ on: Bool) { if on != handsFree.active { handsFree.toggle() } }
    func showTypingPanel() { panel.show() }
    func openRunLog() { NSWorkspace.shared.open(RunLog.file) }
    func setVisibleInRecordings(_ on: Bool) { config.overlayInScreenshots = on; config.save(); overlay.updateSharing() }
    func setTranscriberChoice(_ v: String) {
        config.transcriber = v
        config.save()
        if handsFree.active { handsFree.stop(silent: true); handsFree.start() }
    }
    func setLocalVisionModel(_ v: String) {
        Planner.releaseVision()
        config.localVision = v
        config.save()
        Planner.visionResolved = nil
        if handsFree.active && config.keepVision { Task.detached { _ = await Planner.warmVision(keep: true) } }
    }
    func setKeepVision(_ on: Bool) {
        config.keepVision = on
        config.save()
        if !on { Planner.releaseVision() } else if handsFree.active { Task.detached { _ = await Planner.warmVision(keep: true) } }
    }
    func setShowInDock(_ on: Bool) {
        config.showInDock = on
        config.save()
        NSApp.setActivationPolicy(on ? .regular : .accessory)
        if on { DockFace.shared.install() } else { DockFace.shared.uninstall() }
    }
    func setStatusChipOn(_ on: Bool) { config.statusChip = on; config.save(); island.refreshChip() }
    func setTalkBack(_ v: String) { config.talk = v; config.save(); if v == "off" { Speaker.shared.stop() } }
    @objc func openConsole() { ConsoleWindow.shared.show(app: self) }
    @objc func openOnboarding() { OnboardingWindow.shared.show(app: self) }
    /// Dock menu: the zip for a bug report, straight to the Desktop (and shown in Finder).
    @objc func exportLogs() {
        if let z = LogExport.export(app: self, screenshot: false) { NSWorkspace.shared.activateFileViewerSelecting([z]) }
    }
}

extension AppDelegate {
    /// The key dialogs the menu uses (masked field; the key is never shown or logged). which: anthropic | nvidia | groq.
    func askForKey(_ which: String) {
        switch which {
        case "nvidia": setNvidiaKey()
        case "groq": setGroqKey()
        default: setKey()
        }
    }
    func forgetKey(_ which: String) {
        switch which {
        case "nvidia": Keychain.delete(Keychain.nvidiaService)
        case "groq": removeGroqKey()
        default: removeKey()
        }
    }
}
