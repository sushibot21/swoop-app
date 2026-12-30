import AppKit
import SwiftUI
import SwoopCore

/// Onboarding's setup, one step at a time: permissions (System Settings opened at the exact pane, with Swoop to drag
/// into the list), the Groq and NVIDIA keys (masked dialogs), and the Gemma vision model (installed through Ollama with
/// progress). Each step checks itself; the next one opens when it is done or skipped.
final class SetupModel: ObservableObject {
    enum Step: String, CaseIterable, Identifiable {
        case accessibility, voice, screen, groq, nvidia, gemma
        var id: String { rawValue }
        var title: String {
            switch self {
            case .accessibility: return "Accessibility"
            case .voice: return "Microphone and speech"
            case .screen: return "Screen Recording"
            case .groq: return "Groq key"
            case .nvidia: return "NVIDIA key"
            case .gemma: return "Gemma, the eyes"
            }
        }
        var detail: String {
            switch self {
            case .accessibility: return "So Swoop can see and press buttons in your apps. Open Settings, drag Swoop into the list, then switch it on."
            case .voice: return "So Swoop can hear you and understand you, on this Mac."
            case .screen: return "So Swoop can look at the screen when a task needs it. Drag Swoop into the list. Swoop may ask to reopen after."
            case .groq: return "Free. Faster hearing with Whisper and faster looking with Qwen."
            case .nvidia: return "Nemotron for the steps that need judgment."
            case .gemma: return "A vision model that runs on this Mac in Ollama, so screenshots never leave it."
            }
        }
        var optional: Bool { self != .accessibility && self != .voice }
        var icon: (String, Color) {
            switch self {
            case .accessibility: return ("accessibility", Color(red: 0.36, green: 0.42, blue: 0.95))
            case .voice: return ("mic.fill", Color(red: 0.95, green: 0.45, blue: 0.55))
            case .screen: return ("rectangle.dashed", Color(red: 0.2, green: 0.7, blue: 0.6))
            case .groq: return ("bolt.fill", .orange)
            case .nvidia: return ("cpu", Color(red: 0.3, green: 0.68, blue: 0.2))
            case .gemma: return ("eye.fill", SwoopStyle.violet)
            }
        }
    }

    let console: ConsoleModel
    @Published var skipped: Set<Step> = []
    @Published var gemmaInstalled = false
    @Published var pulling = false
    @Published var pullProgress = 0.0
    @Published var pullText = ""
    @Published var pullError: String?
    /// Rendered offscreen (--ui-sheet): two steps done, Screen Recording open.
    var preview = false
    private var timer: Timer?

    init(console: ConsoleModel) {
        self.console = console
        refreshGemma()
        let t = Timer(timeInterval: 3, repeats: true) { [weak self] _ in
            guard let self, !self.pulling else { return }
            self.refreshGemma()
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    var gemmaName: String { console.config.localVision }
    var gemmaTitle: String { gemmaName == "gemma4:26b" ? "Gemma 4 26B" : "Gemma 4 E4B" }

    func done(_ s: Step) -> Bool {
        if preview { return s == .accessibility || s == .voice }
        switch s {
        case .accessibility: return console.permissions["accessibility"] == true
        case .voice: return console.permissions["microphone"] == true && console.permissions["speech"] == true
        case .screen: return console.permissions["screen"] == true
        case .groq: return console.keys["groq"] == true
        case .nvidia: return console.keys["nvidia"] == true
        case .gemma: return gemmaInstalled
        }
    }

    /// The step to do now: the first one neither done nor skipped.
    var current: Step? { Step.allCases.first { !done($0) && !skipped.contains($0) } }

    func skip(_ s: Step) { withAnimation(.spring(response: 0.45, dampingFraction: 1)) { _ = skipped.insert(s) } }

    func refreshGemma() {
        Task { @MainActor in
            var r = URLRequest(url: URL(string: Planner.ollamaBase + "/api/tags")!)
            r.timeoutInterval = 1.5
            guard let (data, _) = try? await URLSession.shared.data(for: r),
                  let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let ms = o["models"] as? [[String: Any]] else { return }
            let names = ms.compactMap { $0["name"] as? String }
            let has = names.contains { $0 == gemmaName || $0.hasPrefix(gemmaName + ":") || $0 == gemmaName + ":latest" }
            if has != gemmaInstalled { withAnimation(.spring(response: 0.45, dampingFraction: 1)) { gemmaInstalled = has } }
        }
    }

    /// Settings at the exact privacy pane, with the onboarding card moved aside so the list shows.
    func openSettings(_ pane: String) {
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") { NSWorkspace.shared.open(u) }
        OnboardingWindow.shared.moveAside()
    }

    /// Pulls the Gemma through Ollama's own API, with progress. Starts Ollama first when it is installed but not running.
    func installGemma() {
        guard !pulling else { return }
        pulling = true; pullError = nil; pullProgress = 0; pullText = "Starting Ollama\u{2026}"
        let name = gemmaName
        Task { @MainActor in
            defer { pulling = false; refreshGemma() }
            guard await Planner.ensureOllama() else { pullError = "Ollama didn\u{2019}t start. Open it once, then try again."; return }
            var r = URLRequest(url: URL(string: Planner.ollamaBase + "/api/pull")!)
            r.httpMethod = "POST"
            r.timeoutInterval = 7200
            r.httpBody = try? JSONSerialization.data(withJSONObject: ["model": name, "stream": true])
            do {
                let (bytes, _) = try await URLSession.shared.bytes(for: r)
                for try await line in bytes.lines {
                    guard let d = line.data(using: .utf8), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { continue }
                    if let e = o["error"] as? String { pullError = e; return }
                    let status = o["status"] as? String ?? ""
                    if let total = (o["total"] as? NSNumber)?.doubleValue, let got = (o["completed"] as? NSNumber)?.doubleValue, total > 0 {
                        pullProgress = got / total
                        pullText = String(format: "Downloading %.1f of %.1f GB", got / 1e9, total / 1e9)
                    } else if !status.isEmpty {
                        pullText = status.prefix(1).uppercased() + status.dropFirst()
                    }
                    if status == "success" { withAnimation(.spring(response: 0.45, dampingFraction: 1)) { gemmaInstalled = true } }
                }
            } catch {
                pullError = "The download stopped: \(error.localizedDescription)"
            }
        }
    }
}

/// The setup page: a title, then the steps on one card. The open step shows its actions; the rest stay one line.
struct SetupPage: View {
    @ObservedObject var model: SetupModel
    @ObservedObject var console: ConsoleModel

    init(model: SetupModel) {
        self.model = model
        self.console = model.console
    }

    var body: some View {
        VStack(spacing: 14) {
            VStack(spacing: 6) {
                Text("Set Swoop up").font(.system(size: 24, weight: .semibold)).tracking(-0.4).foregroundStyle(Ink.title)
                Text(model.current == nil ? "All done. You can change any of this later in the Console."
                                          : "One step at a time. The optional ones can be skipped.")
                    .font(.system(size: 13.5)).foregroundStyle(Ink.body)
            }
            VStack(spacing: 2) {
                ForEach(SetupModel.Step.allCases) { s in
                    StepRow(step: s, model: model, open: s == model.current)
                }
            }
            .padding(10)
            .frame(width: 470)
            .floating(18)
        }
        .animation(.spring(response: 0.45, dampingFraction: 1), value: model.current)
        .animation(.spring(response: 0.45, dampingFraction: 1), value: model.skipped)
    }
}

private struct StepRow: View {
    let step: SetupModel.Step
    @ObservedObject var model: SetupModel
    let open: Bool

    var body: some View {
        let done = model.done(step), skipped = model.skipped.contains(step)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                badge(done: done, skipped: skipped)
                Text(step.title).font(.system(size: 13.5, weight: open ? .semibold : .medium)).foregroundStyle(done || skipped ? Ink.body : Ink.title)
                Spacer()
                if done { Text("Done").font(.system(size: 12, weight: .medium)).foregroundStyle(Color(red: 0.2, green: 0.62, blue: 0.36)) }
                else if skipped { Text("Skipped").font(.system(size: 12)).foregroundStyle(Ink.body) }
                else if step.optional && !open { Text("Optional").font(.system(size: 12)).foregroundStyle(Ink.body.opacity(0.8)) }
            }
            if open {
                VStack(alignment: .leading, spacing: 10) {
                    Text(step.detail).font(.system(size: 12.5)).foregroundStyle(Ink.body).fixedSize(horizontal: false, vertical: true)
                    actions
                }
                .padding(.leading, 34)
                .transition(.opacity.combined(with: .offset(y: -4)))
            }
        }
        .padding(.horizontal, 10).padding(.vertical, open ? 12 : 8)
        .background {
            if open { RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color(red: 0.965, green: 0.962, blue: 0.985)) }
        }
    }

    private func badge(done: Bool, skipped: Bool) -> some View {
        let n = (SetupModel.Step.allCases.firstIndex(of: step) ?? 0) + 1
        return ZStack {
            if done {
                Circle().fill(Color(red: 0.2, green: 0.72, blue: 0.4))
                Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
            } else if skipped {
                Circle().fill(Ink.faint)
                Image(systemName: "minus").font(.system(size: 10, weight: .bold)).foregroundStyle(Ink.body)
            } else if open {
                Circle().fill(Color(red: 0.11, green: 0.11, blue: 0.13))
                Text("\(n)").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
            } else {
                Circle().strokeBorder(Color.black.opacity(0.14), lineWidth: 1.2)
                Text("\(n)").font(.system(size: 11, weight: .semibold)).foregroundStyle(Ink.body)
            }
        }
        .frame(width: 22, height: 22)
    }

    @ViewBuilder private var actions: some View {
        HStack(spacing: 8) {
            switch step {
            case .accessibility:
                Button("Open Settings") { _ = AX.trusted(prompt: false); model.openSettings("Privacy_Accessibility") }.buttonStyle(PillButton())
                AppDragTile()
            case .voice:
                Button("Allow") { Listener.requestPermissions { _ in DispatchQueue.main.async { model.console.refresh() } } }.buttonStyle(PillButton())
                Button("Open Settings") { model.openSettings("Privacy_Microphone") }.buttonStyle(PillButton(dark: false))
            case .screen:
                Button("Open Settings") { _ = CGRequestScreenCaptureAccess(); model.openSettings("Privacy_ScreenCapture") }.buttonStyle(PillButton())
                AppDragTile()
            case .groq:
                Button("Add key") { model.console.app.askForKey("groq"); model.console.refresh() }.buttonStyle(PillButton())
                Link("Get a free key", destination: URL(string: "https://console.groq.com/keys")!).font(.system(size: 12.5))
            case .nvidia:
                Button("Add key") { model.console.app.askForKey("nvidia"); model.console.refresh() }.buttonStyle(PillButton())
                Link("Get a key", destination: URL(string: "https://build.nvidia.com")!).font(.system(size: 12.5))
            case .gemma:
                gemmaActions
            }
            Spacer(minLength: 0)
            if step.optional && !model.pulling {
                Button("Skip") { model.skip(step) }.buttonStyle(.plain).font(.system(size: 12.5)).foregroundStyle(Ink.body)
            }
        }
    }

    @ViewBuilder private var gemmaActions: some View {
        if model.pulling {
            VStack(alignment: .leading, spacing: 5) {
                ProgressView(value: model.pullProgress).progressViewStyle(.linear).tint(SwoopStyle.violet).frame(width: 220)
                Text(model.pullText).font(.system(size: 11.5)).foregroundStyle(Ink.body)
            }
        } else if !Planner.ollamaInstalled {
            Link(destination: URL(string: "https://ollama.com/download")!) {
                Text("Get Ollama").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 13).frame(height: 28).background(Capsule().fill(Color(red: 0.11, green: 0.11, blue: 0.13)))
            }
            Text("then come back").font(.system(size: 12)).foregroundStyle(Ink.body)
        } else {
            Button("Install \(model.gemmaTitle)") { model.installGemma() }.buttonStyle(PillButton())
            if let e = model.pullError { Text(e).font(.system(size: 11.5)).foregroundStyle(.orange).lineLimit(2) }
        }
    }
}

/// Swoop's own app icon to drag into a System Settings privacy list (that adds it there), like Skydive's setup.
struct AppDragTile: View {
    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)).resizable().frame(width: 24, height: 24)
            Text("Drag Swoop").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Ink.title)
            Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .bold)).foregroundStyle(Ink.body)
        }
        .padding(.horizontal, 9).frame(height: 32)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.white))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(SwoopStyle.violet.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
        .onDrag { NSItemProvider(contentsOf: Bundle.main.bundleURL) ?? NSItemProvider() }
        .help("Drag this into the list in System Settings")
    }
}
