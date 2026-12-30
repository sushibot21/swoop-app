import AppKit
import SwiftUI
import AVFoundation
import Speech
import SwoopCore

/// Swoop Console: keys, permissions, models, behaviour and updates in one window (Dock menu › Open Console).
/// Keys are never shown: only whether one is saved, with the same masked dialogs as the menu.
final class ConsoleWindow {
    static let shared = ConsoleWindow()
    private var window: NSWindow?

    func show(app: AppDelegate, section: ConsoleSection = .overview) {
        if window == nil {
            let model = ConsoleModel(app: app)
            model.section = section
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 580),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = "Swoop Console"
            w.titlebarAppearsTransparent = true
            // An empty unified toolbar moves the window buttons down and in, inside the glass sidebar instead of across its corner.
            w.toolbar = NSToolbar(identifier: "console")
            w.toolbarStyle = .unified
            w.titleVisibility = .hidden
            w.isReleasedWhenClosed = false
            w.minSize = NSSize(width: 780, height: 540)
            w.appearance = NSAppearance(named: .aqua)
            w.backgroundColor = .white
            w.contentView = NSHostingView(rootView: ConsoleView(model: model).tint(SwoopStyle.violet))
            w.center()
            window = w
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}

enum ConsoleSection: String, CaseIterable, Identifiable {
    case overview = "Overview", keys = "API keys", permissions = "Permissions", models = "Models", behaviour = "Behaviour", skills = "Skills", updates = "Updates",
         diagnostics = "Diagnostics"
    var id: String { rawValue }
    var tint: Color {
        switch self {
        case .overview: return SwoopStyle.violet
        case .keys: return .orange
        case .permissions: return Color(red: 0.95, green: 0.4, blue: 0.5)
        case .models: return Color(red: 0.3, green: 0.5, blue: 0.95)
        case .behaviour: return Color(red: 0.2, green: 0.68, blue: 0.5)
        case .skills: return Color(red: 0.95, green: 0.55, blue: 0.2)
        case .updates: return Color(red: 0.6, green: 0.4, blue: 0.9)
        case .diagnostics: return Color(red: 0.35, green: 0.45, blue: 0.6)
        }
    }
    var icon: String {
        switch self {
        case .overview: return "sparkles"
        case .keys: return "key"
        case .permissions: return "hand.raised"
        case .models: return "cpu"
        case .behaviour: return "slider.horizontal.3"
        case .skills: return "book.closed.fill"
        case .updates: return "arrow.down.circle"
        case .diagnostics: return "stethoscope"
        }
    }
}

final class ConsoleModel: ObservableObject {
    let app: AppDelegate
    let face = FaceModel()
    @Published var section: ConsoleSection = .overview
    @Published var listening = false
    @Published var keys: [String: Bool] = [:]
    @Published var permissions: [String: Bool] = [:]
    @Published var update = Updater.Status()
    @Published var checking = false
    @Published var updating = false
    @Published var updateLog: [String] = []
    @Published var checkedOnce = false
    @Published var lastExport: URL?
    @Published var release: Updater.Release?
    @Published var releaseError: String?
    @Published var downloading = false
    @Published var exporting = false
    @Published var withScreenshot = false
    private var timer: Timer?

    init(app: AppDelegate) {
        self.app = app
        face.onLight = true
        refresh()
        let t = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in self?.refresh() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    var config: Config { app.config }

    func refresh() {
        listening = app.isListening
        face.sleep(!listening)
        keys = ["anthropic": Keychain.has(), "nvidia": Keychain.has(Keychain.nvidiaService), "groq": Keychain.has(Keychain.groqService)]
        permissions = [
            "accessibility": AX.trusted(prompt: false),
            "microphone": AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
            "speech": SFSpeechRecognizer.authorizationStatus() == .authorized,
            "screen": CGPreflightScreenCaptureAccess(),
        ]
        objectWillChange.send()
    }

    func set<T>(_ path: ReferenceWritableKeyPath<Config, T>, _ v: T) {
        config[keyPath: path] = v
        config.save()
        objectWillChange.send()
    }

    func checkForUpdates() {
        checking = true
        if Updater.sourceDir == nil {
            Task { @MainActor in
                let r = await Updater.latestRelease()
                self.release = r.release; self.releaseError = r.error
                self.checking = false; self.checkedOnce = true
            }
            return
        }
        Task { @MainActor in
            let s = await Updater.check()
            self.update = s
            self.checking = false
            self.checkedOnce = true
        }
    }

    func updateNow() {
        updating = true
        updateLog = []
        Task { @MainActor in
            let ok = await Updater.update { line in self.updateLog.append(line) }
            if !ok { self.updating = false }
        }
    }
}

struct ConsoleView: View {
    @ObservedObject var model: ConsoleModel

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.white
            // Pastel light across the whole top, and a faint wash lower down, so the glass sidebar has colour behind it.
            Glow(colors: Palette.console(model.section))
                .frame(height: 300)
                .animation(.easeInOut(duration: 0.8), value: model.section)
            LinearGradient(colors: [.clear, Palette.console(model.section)[1].opacity(0.14)], startPoint: .center, endPoint: .bottom)
                .allowsHitTesting(false)
            HStack(spacing: 0) {
                sidebar
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        switch model.section {
                        case .overview: OverviewPane(model: model)
                        case .keys: KeysPane(model: model)
                        case .permissions: PermissionsPane(model: model)
                        case .models: ModelsPane(model: model)
                        case .behaviour: BehaviourPane(model: model)
                        case .skills: SkillsPane(model: model)
                        case .updates: UpdatesPane(model: model)
                        case .diagnostics: DiagnosticsPane(model: model)
                        }
                    }
                    .id(model.section)
                    .transition(.opacity.combined(with: .offset(y: 8)))
                    .padding(.horizontal, 32).padding(.top, 48).padding(.bottom, 32)
                    .frame(maxWidth: 640, alignment: .leading)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .ignoresSafeArea()
        .environment(\.colorScheme, .light)
        .tint(SwoopStyle.violet)
    }

    /// A small floating glass panel, inset from the window edges, with the window buttons inside its top.
    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 9) {
                CharacterTile(face: model.face, size: 32)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Swoop").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Ink.title)
                    Text("Console").font(.system(size: 11)).foregroundStyle(Ink.body)
                }
            }
            .padding(.horizontal, 6).padding(.bottom, 14)
            ForEach(ConsoleSection.allCases) { s in
                let on = s == model.section
                Button {
                    withAnimation(.spring(response: 0.34, dampingFraction: 1)) { model.section = s }
                } label: {
                    HStack(spacing: 9) {
                        TintIcon(name: s.icon, tint: s.tint, size: 22)
                        Text(s.rawValue).font(.system(size: 12.5, weight: on ? .semibold : .regular)).foregroundStyle(Ink.title)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 6).frame(height: 32)
                    .background {
                        if on { RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white.opacity(0.85))
                                .shadow(color: Color(red: 0.25, green: 0.2, blue: 0.45).opacity(0.08), radius: 6, y: 2) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer()
            Text(Updater.commit).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(Ink.body.opacity(0.7)).padding(.horizontal, 6)
        }
        .padding(.top, 52).padding(.horizontal, 10).padding(.bottom, 14)
        .frame(width: 178)
        .frame(maxHeight: .infinity)
        .background(GlassPanel(radius: 18))
        .padding(6)
    }
}

// MARK: Pieces

private struct Card<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .floating(18)
    }
}

private struct PaneTitle: View {
    let title: String, subtitle: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 26, weight: .semibold)).tracking(-0.4).foregroundStyle(Ink.title)
            Text(subtitle).font(.system(size: 14)).foregroundStyle(Ink.body).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, 6)
    }
}

private struct StatusDot: View {
    let ok: Bool, yes: String, no: String
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(ok ? Color(red: 0.2, green: 0.72, blue: 0.4) : Color.orange).frame(width: 7, height: 7)
            Text(ok ? yes : no).font(.system(size: 12.5)).foregroundStyle(Ink.body)
        }
    }
}

// MARK: Overview

private struct OverviewPane: View {
    @ObservedObject var model: ConsoleModel
    var body: some View {
        HStack(spacing: 22) {
            CharacterTile(face: model.face, size: 116)
            VStack(alignment: .leading, spacing: 8) {
                Text("Swoop").font(.system(size: 32, weight: .semibold)).tracking(-0.6).foregroundStyle(Ink.title)
                Text(model.listening ? "Listening. Just talk." : "Resting. Double-tap right \u{2325} to wake it.")
                    .font(.system(size: 14)).foregroundStyle(Ink.body)
                HStack(spacing: 10) {
                    Button { model.app.setListening(!model.listening); model.refresh() } label: {
                        HStack(spacing: 6) { Text(model.listening ? "Stop listening" : "Start listening"); NextArrow() }
                    }.buttonStyle(InkButton())
                    Button("Type a command") { model.app.showTypingPanel() }.buttonStyle(SoftButton())
                }.padding(.top, 6)
            }
        }
        .padding(.bottom, 14)
        Card {
            row("Version", "\(Updater.commit)\(Updater.built.isEmpty ? "" : "  \u{00B7}  built \(Updater.built)")")
            row("Thinking", (Config.models + Planner.nvidiaModels + Planner.groqModels).first { $0.id == model.config.model }?.title ?? model.config.model)
            row("Hearing", model.config.transcriber == "groq" ? "Groq Whisper" : "On this Mac")
            row("Looking", model.config.vision == "local" ? "Gemma on this Mac" : "Qwen on Groq, Gemma in between")
        }
        HStack(spacing: 8) {
            Button("Show onboarding") { model.app.openOnboarding() }.buttonStyle(PillButton(dark: false))
            Button("Open run log") { model.app.openRunLog() }.buttonStyle(PillButton(dark: false))
            Button("Check for updates") { model.section = .updates; model.checkForUpdates() }.buttonStyle(PillButton(dark: false))
        }
    }
    private func row(_ k: String, _ v: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(k).font(.system(size: 13)).foregroundStyle(Ink.body).frame(width: 84, alignment: .leading)
            Text(v).font(.system(size: 13, weight: .medium)).foregroundStyle(Ink.title).textSelection(.enabled)
        }
    }
}

// MARK: Keys

private struct KeysPane: View {
    @ObservedObject var model: ConsoleModel
    private let rows: [(id: String, name: String, what: String, url: String, icon: String, tint: Color)] = [
        ("groq", "Groq", "Hearing with Whisper, looking with Qwen, planning. Free tier.", "https://console.groq.com/keys", "bolt.fill", .orange),
        ("nvidia", "NVIDIA", "Nemotron models for steps that need judgment.", "https://build.nvidia.com", "cpu", Color(red: 0.3, green: 0.68, blue: 0.2)),
        ("anthropic", "Anthropic", "Claude models for steps that need judgment.", "https://console.anthropic.com", "sparkle", Color(red: 0.85, green: 0.47, blue: 0.34)),
    ]
    var body: some View {
        PaneTitle(title: "API keys", subtitle: "Everyday commands need none. Keys are kept in a private file only your account can read, and are never shown.")
        ForEach(rows, id: \.id) { r in
            let saved = model.keys[r.id] == true
            Card {
                HStack(alignment: .center, spacing: 14) {
                    TintIcon(name: r.icon, tint: r.tint, size: 36)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(r.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(Ink.title)
                        Text(r.what).font(.system(size: 12.5)).foregroundStyle(Ink.body)
                        StatusDot(ok: saved, yes: "Saved", no: "Not set").padding(.top, 2)
                    }
                    Spacer()
                    if saved {
                        Button("Replace") { model.app.askForKey(r.id); model.refresh() }.buttonStyle(PillButton(dark: false))
                        Button("Remove") { confirmRemove(r.id, r.name) }.buttonStyle(PillButton(dark: false))
                    } else {
                        if let u = URL(string: r.url) { Link("Get a key", destination: u).font(.system(size: 12.5)) }
                        Button("Add key") { model.app.askForKey(r.id); model.refresh() }.buttonStyle(PillButton())
                    }
                }
            }
        }
    }
    private func confirmRemove(_ id: String, _ name: String) {
        let a = NSAlert()
        a.messageText = "Remove the \(name) key from Swoop?"
        a.informativeText = "You can add it again later."
        a.addButton(withTitle: "Remove"); a.addButton(withTitle: "Cancel")
        if a.runModal() == .alertFirstButtonReturn { model.app.forgetKey(id); model.refresh() }
    }
}

// MARK: Permissions

private struct PermissionsPane: View {
    @ObservedObject var model: ConsoleModel
    var body: some View {
        PaneTitle(title: "Permissions", subtitle: "Swoop asks macOS for these. They belong to Swoop.app, and survive rebuilds.")
        Card { PermissionRows(model: model) }
    }
}

/// The four permissions with live status and an Allow button each.
struct PermissionRows: View {
    @ObservedObject var model: ConsoleModel
    private let rows: [(id: String, name: String, why: String, icon: String, tint: Color)] = [
        ("accessibility", "Accessibility", "Required: to see and press buttons in your apps.", "accessibility", Color(red: 0.36, green: 0.42, blue: 0.95)),
        ("microphone", "Microphone", "To hear you.", "mic.fill", Color(red: 0.95, green: 0.45, blue: 0.55)),
        ("speech", "Speech Recognition", "To understand you, on this Mac.", "waveform", Color(red: 0.55, green: 0.41, blue: 0.95)),
        ("screen", "Screen Recording", "Optional: to look at the screen when a task needs it.", "rectangle.dashed", Color(red: 0.2, green: 0.7, blue: 0.6)),
    ]
    var body: some View {
        VStack(spacing: 14) {
            ForEach(rows, id: \.id) { r in
                let ok = model.permissions[r.id] == true
                HStack(spacing: 12) {
                    TintIcon(name: r.icon, tint: r.tint, size: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(r.name).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Ink.title)
                        Text(r.why).font(.system(size: 12.5)).foregroundStyle(Ink.body)
                    }
                    Spacer()
                    if ok {
                        Image(systemName: "checkmark.circle.fill").font(.system(size: 18)).foregroundStyle(Color(red: 0.2, green: 0.72, blue: 0.4))
                    } else {
                        Button("Allow") { ask(r.id) }.buttonStyle(PillButton())
                    }
                }
            }
        }
    }
    private func ask(_ id: String) {
        func pane(_ p: String) {
            if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(p)") { NSWorkspace.shared.open(u) }
        }
        switch id {
        case "accessibility": _ = AX.trusted(prompt: true); pane("Privacy_Accessibility")
        case "microphone", "speech": Listener.requestPermissions { _ in DispatchQueue.main.async { model.refresh() } }
        default: _ = CGRequestScreenCaptureAccess(); pane("Privacy_ScreenCapture")
        }
    }
}

// MARK: Models

private struct ModelsPane: View {
    @ObservedObject var model: ConsoleModel
    var body: some View {
        PaneTitle(title: "Models", subtitle: "Who thinks, who hears and who looks.")
        Card {
            Field("Thinking", "Steps that need judgment") {
                MiniMenu(options: (Config.models + Planner.nvidiaModels + Planner.groqModels).map { ($0.id, $0.title) },
                         value: Binding(get: { model.config.model }, set: { model.set(\.model, $0) }))
            }
            Field("Hearing", "What turns your voice into words") {
                Segments(options: [("apple", "This Mac"), ("groq", "Groq Whisper")],
                         value: Binding(get: { model.config.transcriber }, set: { v in
                             if v == "groq" && model.keys["groq"] != true { model.app.askForKey("groq"); model.refresh(); guard model.keys["groq"] == true else { return } }
                             model.app.setTranscriberChoice(v); model.refresh() }))
            }
        }
        Card {
            Field("Looking", "Who reads the screen when a task needs it") {
                Segments(options: [("groq-first", "Groq + Gemma"), ("local", "Gemma only")],
                         value: Binding(get: { model.config.vision }, set: { model.set(\.vision, $0) }))
            }
            Field("Gemma", "The model on this Mac") {
                Segments(options: [("gemma4:e4b", "E4B"), ("gemma4:26b", "26B")],
                         value: Binding(get: { model.config.localVision }, set: { model.app.setLocalVisionModel($0); model.refresh() }))
            }
            Switch("Keep Gemma loaded while listening", isOn: Binding(get: { model.config.keepVision }, set: { model.app.setKeepVision($0); model.refresh() }))
        }
    }
}

/// A labelled row with a control on the right.
private struct Field<Control: View>: View {
    let title: String, hint: String
    @ViewBuilder var control: Control
    init(_ title: String, _ hint: String, @ViewBuilder control: () -> Control) { self.title = title; self.hint = hint; self.control = control() }
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Ink.title)
                Text(hint).font(.system(size: 12)).foregroundStyle(Ink.body)
            }
            Spacer(minLength: 16)
            control
        }
    }
}

private struct Switch: View {
    let title: String
    let isOn: Binding<Bool>
    init(_ title: String, isOn: Binding<Bool>) { self.title = title; self.isOn = isOn }
    var body: some View {
        Toggle(isOn: isOn) { Text(title).font(.system(size: 13.5)).foregroundStyle(Ink.title) }
            .toggleStyle(MiniSwitch())
    }
}

// MARK: Behaviour

private struct BehaviourPane: View {
    @ObservedObject var model: ConsoleModel
    var body: some View {
        PaneTitle(title: "Behaviour", subtitle: "How Swoop acts, talks and shows itself.")
        Card {
            Field("Ask first", "Before doing something risky") {
                Segments(options: [("money", "Money, deletes"), ("standard", "Also sends")],
                         value: Binding(get: { model.config.confirmLevel.rawValue }, set: { if let l = Risk.Level(rawValue: $0) { model.set(\.confirmLevel, l) } }))
            }
            Field("Talk back", "Answers out loud") {
                Segments(options: [("off", "Never"), ("voice", "When I talk"), ("always", "Always")],
                         value: Binding(get: { model.config.talk }, set: { model.app.setTalkBack($0); model.refresh() }))
            }
            Field("Action speed", "Pauses so people can follow") {
                Segments(options: [("fast", "Fast"), ("balanced", "Balanced"), ("deliberate", "Deliberate")],
                         value: Binding(get: { model.config.pace }, set: { model.set(\.pace, $0) }))
            }
            Field("On calls", "Everything: no \u{201C}Swoop\u{201D} needed; what the other person says is ignored") {
                Segments(options: [("everything", "Everything I say"), ("name", "After \u{201C}Swoop\u{201D}")],
                         value: Binding(get: { model.config.callListening }, set: { model.set(\.callListening, $0) }))
            }
        }
        Card {
            Switch("Act like a person (Spotlight for apps, click what you see)", isOn: Binding(get: { model.config.actLikeAPerson }, set: { model.set(\.actLikeAPerson, $0) }))
            Switch("Soft sounds when listening starts and stops", isOn: Binding(get: { model.config.sounds }, set: { model.set(\.sounds, $0) }))
            Switch("Show the character under the notch", isOn: Binding(get: { model.config.statusChip }, set: { model.app.setStatusChipOn($0); model.refresh() }))
            Switch("Show Swoop in the Dock", isOn: Binding(get: { model.config.showInDock }, set: { model.app.setShowInDock($0); model.refresh() }))
            Switch("Visible in screen recordings and shares", isOn: Binding(get: { model.config.overlayInScreenshots }, set: { model.app.setVisibleInRecordings($0); model.refresh() }))
        }
    }
}

// MARK: Updates

private struct GitUpdatesPane: View {
    @ObservedObject var model: ConsoleModel
    var body: some View {
        PaneTitle(title: "Updates", subtitle: "Swoop updates from its GitHub repository: it fetches, fast-forwards, rebuilds and restarts. It never pushes.")
        Card {
            HStack(spacing: 14) {
                TintIcon(name: "shippingbox.fill", tint: SwoopStyle.violet, size: 36)
                VStack(alignment: .leading, spacing: 3) {
                    Text("This build").font(.system(size: 14, weight: .semibold)).foregroundStyle(Ink.title)
                    Text("\(Updater.commit)\(Updater.built.isEmpty ? "" : "  \u{00B7}  \(Updater.built)")").font(.system(size: 12.5)).foregroundStyle(Ink.body).textSelection(.enabled)
                    if let dir = Updater.sourceDir { Text(dir).font(.system(size: 11)).foregroundStyle(Ink.body.opacity(0.7)).textSelection(.enabled) }
                }
                Spacer()
                Button(model.checking ? "Checking\u{2026}" : "Check for updates") { model.checkForUpdates() }
                    .buttonStyle(PillButton()).disabled(model.checking || model.updating || Updater.sourceDir == nil)
            }
        }
        if model.checkedOnce {
            Card {
                let s = model.update
                if let e = s.error {
                    Label(e, systemImage: "exclamationmark.triangle.fill").font(.system(size: 13)).foregroundStyle(.orange)
                } else if s.behind == 0 {
                    Label("Up to date on \(s.branch)", systemImage: "checkmark.circle.fill").font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(Color(red: 0.2, green: 0.72, blue: 0.4))
                } else {
                    Text("\(s.behind) new \(s.behind == 1 ? "change" : "changes") on \(s.branch)").font(.system(size: 14, weight: .semibold)).foregroundStyle(Ink.title)
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(s.changes, id: \.self) { Text($0).font(.system(size: 12, design: .monospaced)).foregroundStyle(Ink.body) }
                    }
                    if s.dirty {
                        Label("This checkout has uncommitted changes, so updating waits until they are committed.", systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 12.5)).foregroundStyle(.orange)
                    }
                    Button { model.updateNow() } label: {
                        HStack(spacing: 6) { Text(model.updating ? "Updating\u{2026}" : "Update and restart"); NextArrow() }
                    }
                    .buttonStyle(InkButton()).disabled(model.updating || s.dirty).padding(.top, 4)
                }
                if s.ahead > 0 && s.error == nil {
                    Text("This copy also has \(s.ahead) change\(s.ahead == 1 ? "" : "s") not on GitHub yet.").font(.system(size: 12.5)).foregroundStyle(Ink.body)
                }
                if !model.updateLog.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(model.updateLog.suffix(6).enumerated()), id: \.offset) { Text($0.element).font(.system(size: 11, design: .monospaced)).foregroundStyle(Ink.body) }
                    }
                }
            }
        }
        Link("Open Swoop on GitHub", destination: Updater.repoPage).font(.system(size: 13))
    }
}

/// `Swoop --ui-sheet <dir>`: every Console section and onboarding page rendered offscreen to PNGs (no window shown,
/// nothing activated), to check the screens without touching the desktop.
enum UISheet {
    static func render(_ dir: String, app: AppDelegate) {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        func snap(_ view: some View, _ size: NSSize, _ name: String) {
            let host = NSHostingView(rootView: view)
            host.frame = NSRect(origin: .zero, size: size)
            host.appearance = NSAppearance(named: .aqua)
            let w = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            w.contentView = host
            host.layoutSubtreeIfNeeded()
            host.display()
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
        }
        SkillLibrary.shared.reload()
        // Sample lines for the live log, so its render shows what it looks like in use.
        let live = LiveLog.shared
        live.add(.hearing, "draw a rectangle in figma three hundred by")
        live.add(.heard, "draw a rectangle in figma 300 by 200")
        live.add(.request, "handsfree: draw a rectangle in figma 300 by 200")
        live.add(.skill, "Draw a rectangle in Figma: open Figma \u{2192} If you see \u{201C}New design file\u{201D}: click New design file \u{2192} draw a rectangle 300x200")
        live.add(.did, "\u{201C}draw a rectangle in figma 300 by 200\u{201D} \u{2192} skill: Skill: Draw a rectangle in Figma \u{00B7} 2.1 s")
        live.add(.ignored, "the caller\u{2019}s voice (82% of the phrase): \u{201C}can you share the deck\u{201D}")
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        for s in ConsoleSection.allCases {
            let m = ConsoleModel(app: app)
            m.section = s
            if s == .updates { m.checkedOnce = true; m.update = Updater.Status(branch: "main", behind: 2, changes: ["abc1234 Example change", "def5678 Another change"]) }
            snap(ConsoleView(model: m).tint(SwoopStyle.violet), NSSize(width: 860, height: 580), "console-\(s.rawValue.replacingOccurrences(of: " ", with: "-"))")
        }
        for p in OnboardingModel.Page.allCases {
            let m = OnboardingModel(app: app, close: {})
            m.preview = true
            m.setup.preview = true
            m.page = p
            snap(OnboardingView(model: m), OnboardingWindow.size, "onboarding-\(p.rawValue + 1)")
        }
    }
}

extension UISheet {
    /// `Swoop --console-shot <dir>`: the real Console window (glass and all, which offscreen drawing can't show),
    /// placed behind every other window so nobody sees it, captured section by section with screencapture -l.
    static func consoleShot(_ dir: String, app: AppDelegate) {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let model = ConsoleModel(app: app)
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 580),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.titlebarAppearsTransparent = true
        w.toolbar = NSToolbar(identifier: "console")
        w.toolbarStyle = .unified
        w.titleVisibility = .hidden
        w.appearance = NSAppearance(named: .aqua)
        w.backgroundColor = .white
        w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView: ConsoleView(model: model))
        w.center()
        w.orderBack(nil)
        Task { @MainActor in
            for s in ConsoleSection.allCases {
                model.section = s
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                p.arguments = ["-x", "-o", "-l", String(w.windowNumber), "\(dir)/shot-\(s.rawValue.replacingOccurrences(of: " ", with: "-")).png"]
                try? p.run(); p.waitUntilExit()
            }
            exit(0)
        }
    }
}

// MARK: Diagnostics

private struct DiagnosticsPane: View {
    @ObservedObject var model: ConsoleModel
    var body: some View {
        PaneTitle(title: "Diagnostics", subtitle: "Testing Swoop? Record what it does, then send the file when something goes wrong.")
        Card { LiveLogView() }
        Card {
            Toggle(isOn: Binding(get: { model.config.debugLog }, set: { on in
                model.set(\.debugLog, on); DebugLog.set(on, app: model.app) })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Record detailed logs").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Ink.title)
                    Text("What Swoop hears, decides and does, with timings. Stays on this Mac. Now: \(DebugLog.sizeText).")
                        .font(.system(size: 12)).foregroundStyle(Ink.body)
                }
            }
            .toggleStyle(MiniSwitch())
        }
        Card {
            HStack(spacing: 14) {
                TintIcon(name: "doc.zipper", tint: ConsoleSection.diagnostics.tint, size: 36)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Export logs").font(.system(size: 14, weight: .semibold)).foregroundStyle(Ink.title)
                    Text("One zip on your Desktop to send. It includes what you said to Swoop and the buttons it pressed. API keys are never included.")
                        .font(.system(size: 12.5)).foregroundStyle(Ink.body).fixedSize(horizontal: false, vertical: true)
                }
            }
            Toggle(isOn: $model.withScreenshot) {
                Text("Include the last screenshot Swoop looked at").font(.system(size: 13)).foregroundStyle(Ink.title)
            }
            .toggleStyle(MiniSwitch())
            HStack(spacing: 8) {
                Button { export() } label: {
                    HStack(spacing: 6) { Text(model.exporting ? "Exporting\u{2026}" : "Export logs"); Image(systemName: "arrow.down.doc") }
                }
                .buttonStyle(InkButton()).disabled(model.exporting)
                if let z = model.lastExport {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([z]) }.buttonStyle(PillButton(dark: false))
                }
            }
            if let z = model.lastExport {
                Label("Saved \(z.lastPathComponent) on your Desktop", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 12.5)).foregroundStyle(Color(red: 0.2, green: 0.62, blue: 0.36))
            }
        }
        HStack(spacing: 8) {
            Button("Open logs folder") { NSWorkspace.shared.open(DebugLog.folder) }.buttonStyle(PillButton(dark: false))
            Button("Clear detailed log") { DebugLog.clear(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { model.refresh() } }
                .buttonStyle(PillButton(dark: false))
        }
    }
    private func export() {
        model.exporting = true
        DispatchQueue.main.async {
            model.lastExport = LogExport.export(app: model.app, screenshot: model.withScreenshot)
            model.exporting = false
            if let z = model.lastExport { NSWorkspace.shared.activateFileViewerSelecting([z]) }
        }
    }
}

// MARK: Updates (built from a checkout, or downloaded)

private struct UpdatesPane: View {
    @ObservedObject var model: ConsoleModel
    var body: some View {
        if Updater.sourceDir == nil { ReleaseUpdatesPane(model: model) } else { GitUpdatesPane(model: model) }
    }
}

/// A downloaded copy: compare with the latest release on GitHub; the new DMG is downloaded and opened.
private struct ReleaseUpdatesPane: View {
    @ObservedObject var model: ConsoleModel
    var body: some View {
        PaneTitle(title: "Updates", subtitle: "New versions come from Swoop\u{2019}s releases on GitHub.")
        Card {
            HStack(spacing: 14) {
                TintIcon(name: "shippingbox.fill", tint: SwoopStyle.violet, size: 36)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Swoop \(Updater.version)").font(.system(size: 14, weight: .semibold)).foregroundStyle(Ink.title)
                    Text(Updater.built.isEmpty ? "This Mac" : "Built \(Updater.built)").font(.system(size: 12.5)).foregroundStyle(Ink.body)
                }
                Spacer()
                Button(model.checking ? "Checking\u{2026}" : "Check for updates") { model.checkForUpdates() }
                    .buttonStyle(PillButton()).disabled(model.checking || model.downloading)
            }
        }
        if model.checkedOnce {
            Card {
                if let e = model.releaseError {
                    Label(e, systemImage: "exclamationmark.triangle.fill").font(.system(size: 13)).foregroundStyle(.orange)
                } else if let r = model.release, Version.newer(r.tag, than: Updater.version) {
                    Text("\(r.name.isEmpty ? r.tag : r.name) is out").font(.system(size: 14, weight: .semibold)).foregroundStyle(Ink.title)
                    if !r.notes.isEmpty {
                        Text(r.notes.split(separator: "\n").prefix(8).joined(separator: "\n"))
                            .font(.system(size: 12.5)).foregroundStyle(Ink.body).fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: 8) {
                        if let dmg = r.dmg {
                            Button {
                                model.downloading = true
                                Task { @MainActor in _ = await Updater.downloadAndOpen(dmg); model.downloading = false }
                            } label: {
                                HStack(spacing: 6) { Text(model.downloading ? "Downloading\u{2026}" : "Download and open"); Image(systemName: "arrow.down") }
                            }
                            .buttonStyle(InkButton()).disabled(model.downloading)
                        }
                        if let page = r.page { Link("Release page", destination: page).font(.system(size: 13)) }
                    }
                    Text("Then quit Swoop and drag the new one into Applications, replacing the old one. Your settings, keys and permissions stay.")
                        .font(.system(size: 12)).foregroundStyle(Ink.body).fixedSize(horizontal: false, vertical: true)
                } else {
                    Label("You have the latest version", systemImage: "checkmark.circle.fill").font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(Color(red: 0.2, green: 0.72, blue: 0.4))
                }
            }
        }
        Link("Swoop on GitHub", destination: URL(string: "https://github.com/\(Updater.releaseRepo)")!).font(.system(size: 13))
    }
}

// MARK: Live log

/// What Swoop hears, word by word, and what it did about it, as it happens.
struct LiveLogView: View {
    @ObservedObject var log = LiveLog.shared
    private static let clock: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f }()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Live").font(.system(size: 14, weight: .semibold)).foregroundStyle(Ink.title)
                Circle().fill(log.paused ? Color.orange : Color(red: 0.2, green: 0.72, blue: 0.4)).frame(width: 7, height: 7)
                Text(log.paused ? "Paused" : "What Swoop hears and does").font(.system(size: 12)).foregroundStyle(Ink.body)
                Spacer()
                Button(log.paused ? "Resume" : "Pause") { log.paused.toggle() }.buttonStyle(PillButton(dark: false))
                Button("Clear") { log.clear() }.buttonStyle(PillButton(dark: false))
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 5) {
                        if log.lines.isEmpty {
                            Text("Talk to Swoop and watch here: what it hears, word by word, then what it did.")
                                .font(.system(size: 12.5)).foregroundStyle(Ink.body).padding(.vertical, 6)
                        }
                        ForEach(log.lines) { l in row(l).id(l.id) }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 240)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(red: 0.97, green: 0.968, blue: 0.985)))
                .onChange(of: log.lines.last?.id) { _, id in
                    if let id { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(id, anchor: .bottom) } }
                }
            }
        }
    }

    private func row(_ l: LiveLog.Line) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(Self.clock.string(from: l.time)).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(Ink.body.opacity(0.75))
            Text(l.kind.rawValue).font(.system(size: 10, weight: .semibold)).foregroundStyle(tint(l.kind))
                .padding(.horizontal, 6).padding(.vertical, 1.5)
                .background(Capsule().fill(tint(l.kind).opacity(0.13)))
                .frame(width: 66, alignment: .leading)
            Text(l.text).font(.system(size: 12.5)).foregroundStyle(l.kind == .hearing ? Ink.body : Ink.title)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func tint(_ k: LiveLog.Kind) -> Color {
        switch k {
        case .hearing: return Color(red: 0.45, green: 0.5, blue: 0.62)
        case .heard: return SwoopStyle.violet
        case .request: return Color(red: 0.3, green: 0.5, blue: 0.95)
        case .skill: return .orange
        case .did: return Color(red: 0.2, green: 0.62, blue: 0.36)
        case .ignored: return Color(red: 0.55, green: 0.55, blue: 0.6)
        case .shown: return Color(red: 0.2, green: 0.6, blue: 0.65)
        case .stop: return Color(red: 0.9, green: 0.35, blue: 0.4)
        }
    }
}

// MARK: Skills

private struct SkillsPane: View {
    @ObservedObject var model: ConsoleModel
    @ObservedObject var lib = SkillLibrary.shared
    @State private var trial = ""
    @State private var dropping = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            PaneTitle(title: "Skills", subtitle: "Teach Swoop how you do things. A skill is a Markdown file: what you say for it, then the steps. Say it, and Swoop follows the steps one by one, checking each on screen.")
            HStack(spacing: 8) {
                Button { NSWorkspace.shared.open(lib.newSkill()) } label: { HStack(spacing: 6) { Image(systemName: "plus"); Text("New skill") } }
                    .buttonStyle(InkButton())
                Button("Add files\u{2026}") { pick() }.buttonStyle(PillButton(dark: false))
                Button("Open skills folder") { NSWorkspace.shared.open(lib.folder) }.buttonStyle(PillButton(dark: false))
            }
            Card { tryIt }
            if lib.skills.isEmpty {
                Card { Text("No skills yet. Start one with New skill, or drop .md files here.").font(.system(size: 13)).foregroundStyle(Ink.body) }
            }
            ForEach(lib.skills, id: \.file) { s in Card { row(s) } }
            if !lib.unreadable.isEmpty {
                Label("Not read as skills (they need a numbered list of steps): \(lib.unreadable.joined(separator: ", "))", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12)).foregroundStyle(.orange)
            }
            Card { guide }
        }
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(SwoopStyle.violet, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .background(RoundedRectangle(cornerRadius: 16).fill(SwoopStyle.violet.opacity(0.06)))
                    .overlay(Text("Drop .md files to add them as skills").font(.system(size: 14, weight: .semibold)).foregroundStyle(SwoopStyle.violet))
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            for p in providers {
                _ = p.loadObject(ofClass: NSURL.self) { obj, _ in
                    if let u = obj as? URL { DispatchQueue.main.async { lib.add([u]) } }
                }
            }
            return true
        }
        .onAppear { lib.reloadIfChanged() }
    }

    private var tryIt: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Try what you would say").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Ink.title)
            TextField("draw a rectangle in figma 300 by 200", text: $trial)
                .textFieldStyle(.plain).font(.system(size: 13))
                .padding(.horizontal, 12).frame(height: 34)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Ink.faint))
            if !trial.trimmingCharacters(in: .whitespaces).isEmpty {
                if let s = SkillBook.match(lib.skills, trial) {
                    Text("Uses \u{201C}\(s.name)\u{201D}: " + SkillBook.steps(s, for: trial).joined(separator: "  \u{2192}  "))
                        .font(.system(size: 12.5)).foregroundStyle(Color(red: 0.2, green: 0.55, blue: 0.32)).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("No skill matches. Swoop would do it on its own.").font(.system(size: 12.5)).foregroundStyle(Ink.body)
                }
            }
        }
    }

    private func row(_ s: Skill) -> some View {
        HStack(alignment: .top, spacing: 14) {
            TintIcon(name: "book.closed.fill", tint: ConsoleSection.skills.tint, size: 34)
            VStack(alignment: .leading, spacing: 4) {
                Text(s.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(Ink.title)
                Text("Say: " + s.phrases.prefix(3).map { "\u{201C}\($0)\u{201D}" }.joined(separator: ", "))
                    .font(.system(size: 12)).foregroundStyle(Ink.body).fixedSize(horizontal: false, vertical: true)
                Text("\(s.steps.count) step\(s.steps.count == 1 ? "" : "s")" + (s.app.map { " \u{00B7} in \($0)" } ?? "") + " \u{00B7} " + URL(fileURLWithPath: s.file).lastPathComponent)
                    .font(.system(size: 11.5)).foregroundStyle(Ink.body.opacity(0.8))
            }
            Spacer()
            Button("Edit") { NSWorkspace.shared.open(URL(fileURLWithPath: s.file)) }.buttonStyle(PillButton(dark: false))
            Button("Remove") { confirmRemove(s) }.buttonStyle(PillButton(dark: false))
        }
    }

    private var guide: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Write a skill").font(.system(size: 14, weight: .semibold)).foregroundStyle(Ink.title)
            VStack(alignment: .leading, spacing: 5) {
                bullet("**name**: what the skill is called.")
                bullet("**when**: what you would say for it, separated by commas. Every word of one of them has to be in what you say; make, create, add and draw count as the same.")
                bullet("**app**: the app it works in. When that app is in front, you do not have to say its name.")
                bullet("**Steps**: a numbered list. Each step is something you could say to Swoop: open Figma, click New design file, press r, type hello, draw a rectangle.")
                bullet("**If you see \"X\": step** does that step only when X is on screen at that moment.")
                bullet("**{size}** becomes the size you said (300 by 200 becomes 300x200); **{request}** is everything you said.")
            }
            Text(SkillLibrary.template).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Ink.title)
                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(red: 0.97, green: 0.968, blue: 0.985)))
                .textSelection(.enabled)
            Button("Copy template") {
                NSPasteboard.general.clearContents(); NSPasteboard.general.setString(SkillLibrary.template, forType: .string)
            }.buttonStyle(PillButton(dark: false))
        }
    }

    private func bullet(_ md: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Circle().fill(ConsoleSection.skills.tint).frame(width: 5, height: 5)
            Text(LocalizedStringKey(md)).font(.system(size: 12.5)).foregroundStyle(Ink.body).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func pick() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.allowedContentTypes = [.init(filenameExtension: "md") ?? .plainText]
        p.prompt = "Add"
        if p.runModal() == .OK { lib.add(p.urls) }
    }

    private func confirmRemove(_ s: Skill) {
        let a = NSAlert()
        a.messageText = "Remove the skill \u{201C}\(s.name)\u{201D}?"
        a.informativeText = "It goes to the Trash, so you can put it back."
        a.addButton(withTitle: "Remove"); a.addButton(withTitle: "Cancel")
        if a.runModal() == .alertFirstButtonReturn { lib.remove(s) }
    }
}
