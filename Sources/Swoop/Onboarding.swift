import AppKit
import SwiftUI
import SwoopCore

/// The first-launch welcome: a light card with soft pastel light behind one floating hero per page (the character's
/// tile, the wake keys, a permissions card, the key card, a few things to try). The character reacts on each page.
/// Opens once; again from the Console.
final class OnboardingWindow {
    static let shared = OnboardingWindow()
    private var window: NSWindow?

    /// A borderless window that can still take the keyboard (Return for Next, Esc to close).
    final class CardWindow: NSWindow {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { true }
    }

    static let size = NSSize(width: 600, height: 580)

    func show(app: AppDelegate) {
        if window == nil {
            let w = CardWindow(contentRect: NSRect(origin: .zero, size: OnboardingWindow.size), styleMask: [.borderless], backing: .buffered, defer: false)
            w.isOpaque = false
            w.backgroundColor = .clear
            w.hasShadow = true
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            w.appearance = NSAppearance(named: .aqua)
            let model = OnboardingModel(app: app, close: { [weak self] in self?.close() })
            w.contentView = NSHostingView(rootView: OnboardingView(model: model))
            w.center()
            window = w
        }
        NSApp.activate()
        // A welcome nobody sees is no welcome: it floats above other apps (Swoop may have started in the background).
        window?.level = .floating
        window?.orderFrontRegardless()
        window?.makeKey()
    }

    /// Slides the card to the right edge of its screen so System Settings (which opens on the left) is not covered,
    /// and the Swoop icon to drag stays in reach.
    func moveAside() {
        guard let w = window, let s = w.screen ?? NSScreen.main else { return }
        let f = w.frame
        let x = s.visibleFrame.maxX - f.width - 28
        guard abs(f.minX - x) > 4 else { return }
        w.setFrame(NSRect(x: x, y: f.minY, width: f.width, height: f.height), display: true, animate: true)
    }

    func close() {
        window?.orderOut(nil)
        window = nil
    }
}

final class OnboardingModel: ObservableObject {
    enum Page: Int, CaseIterable { case hello, wake, setup, ready }
    let app: AppDelegate
    let console: ConsoleModel
    let setup: SetupModel
    let face = FaceModel()
    let close: () -> Void
    @Published var page: Page = .hello
    @Published var forward = true
    /// Rendered offscreen (--ui-sheet): show the chip mid-sentence instead of playing the demo.
    var preview = false

    init(app: AppDelegate, close: @escaping () -> Void) {
        self.app = app
        self.close = close
        console = ConsoleModel(app: app)
        setup = SetupModel(console: console)
        face.face.sleepAfter = .infinity
        face.onLight = true
    }

    func go(_ p: Page) {
        forward = p.rawValue > page.rawValue
        withAnimation(.spring(response: 0.55, dampingFraction: 1)) { page = p }
        face.sleep(false)
        if p == .ready { DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { self.face.cheer() } }
    }
    func next() { if let p = Page(rawValue: page.rawValue + 1) { go(p) } }
    func back() { if let p = Page(rawValue: page.rawValue - 1) { go(p) } }

    func finish(listen: Bool) {
        app.config.onboarded = true
        app.config.save()
        if listen { app.setListening(true) }
        close()
    }
}

// MARK: The card

struct OnboardingView: View {
    @ObservedObject var model: OnboardingModel

    var body: some View {
        ZStack(alignment: .top) {
            Color.white
            Glow(colors: Palette.onboarding(model.page))
                .frame(height: 380)
                .animation(.easeInOut(duration: 0.9), value: model.page)
            VStack(spacing: 0) {
                if model.page == .setup {
                    // Setup has its own title and a card of steps where the hero and the words go.
                    VStack(spacing: 14) {
                        SetupPage(model: model.setup)
                        Dots(page: model.page)
                    }
                    .transition(heroTransition)
                    .frame(height: 446, alignment: .top)
                    .padding(.top, 30)
                } else {
                    ZStack { hero(model.page).id(model.page).transition(heroTransition) }
                        .frame(height: 300)
                        .padding(.top, 34)
                    Dots(page: model.page).padding(.top, 6)
                    ZStack { words(model.page).id(model.page).transition(wordsTransition) }
                        .frame(height: 118, alignment: .top)
                        .padding(.top, 22)
                }
                buttons.padding(.top, 8)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 48)
            CloseButton { model.finish(listen: false) }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.top, 18).padding(.trailing, 18)
        }
        .frame(width: OnboardingWindow.size.width, height: OnboardingWindow.size.height)
        .clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 30, style: .continuous).strokeBorder(Color.black.opacity(0.06)))
        .environment(\.colorScheme, .light)
    }

    private var heroTransition: AnyTransition {
        .asymmetric(insertion: .offset(x: model.forward ? 36 : -36).combined(with: .opacity).combined(with: .scale(scale: 0.96)),
                    removal: .offset(x: model.forward ? -36 : 36).combined(with: .opacity).combined(with: .scale(scale: 0.96)))
    }
    private var wordsTransition: AnyTransition {
        .asymmetric(insertion: .offset(y: 10).combined(with: .opacity), removal: .opacity)
    }

    @ViewBuilder private func hero(_ p: OnboardingModel.Page) -> some View {
        switch p {
        case .hello: CharacterTile(face: model.face, size: 150)
        case .wake: WakeHero(face: model.face, preview: model.preview)
        case .setup: EmptyView()
        case .ready: ReadyHero(face: model.face)
        }
    }

    @ViewBuilder private func words(_ p: OnboardingModel.Page) -> some View {
        switch p {
        case .hello: Words(title: "Meet Swoop", text: "Talk to your Mac. Swoop clicks, types and finds things for you, while you keep talking.")
        case .wake: Words(title: "Wake it with a double-tap", text: "Double-tap right \u{2325} or right \u{2318}, then just talk. Double-tap again when you are done.")
        case .setup: EmptyView()
        case .ready: Words(title: "You\u{2019}re all set", text: "Wake Swoop and try one of these. Then say thank you.")
        }
    }

    private var buttons: some View {
        HStack(spacing: 10) {
            if model.page != .hello {
                Button { model.back() } label: { HStack(spacing: 6) { NextArrow(back: true); Text("Back") } }
                    .buttonStyle(SoftButton())
            }
            if model.page == .ready {
                Button { model.finish(listen: true) } label: { HStack(spacing: 6) { Text("Start listening"); NextArrow() } }
                    .buttonStyle(InkButton()).keyboardShortcut(.defaultAction)
            } else {
                Button { model.next() } label: { HStack(spacing: 6) { Text(model.page == .hello ? "Get started" : "Next"); NextArrow() } }
                    .buttonStyle(InkButton()).keyboardShortcut(.defaultAction)
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 1), value: model.page)
    }
}

/// Soft pastel light behind the hero: blurred colour clouds that drift to new colours on each page, fading to white.
private struct Words: View {
    let title: String, text: String
    var body: some View {
        VStack(spacing: 10) {
            Text(title).font(.system(size: 26, weight: .semibold)).tracking(-0.4).foregroundStyle(Ink.title)
            Text(text).font(.system(size: 15)).foregroundStyle(Ink.body).multilineTextAlignment(.center)
                .lineSpacing(3).frame(maxWidth: 400)
        }
    }
}

private struct Dots: View {
    let page: OnboardingModel.Page
    var body: some View {
        HStack(spacing: 5) {
            ForEach(OnboardingModel.Page.allCases, id: \.self) { p in
                Capsule().fill(p == page ? Ink.title : Color.black.opacity(0.14)).frame(width: p == page ? 16 : 6, height: 6)
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 1), value: page)
    }
}

private struct CloseButton: View {
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Ink.title.opacity(0.7))
                .frame(width: 30, height: 30).background(Circle().fill(.white.opacity(0.85)))
                .shadow(color: .black.opacity(0.08), radius: 4, y: 2)
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.cancelAction)
    }
}

/// A white floating surface with a soft shadow (tiles and cards).
// MARK: Heroes

/// The character in a white app tile, like the icon on the Dock.
private struct WakeHero: View {
    let face: FaceModel
    let preview: Bool
    @State private var pressed = false
    @State private var loop: Task<Void, Never>?
    private let driver = ChipDriver()

    var body: some View {
        VStack(spacing: 6) {
            RealChip(driver: driver, preview: preview)
                .frame(width: StatusChip.size.width, height: StatusChip.size.height)
            HStack(spacing: 14) {
                Keycap(symbol: "\u{2325}", label: "right option", pressed: pressed)
                Keycap(symbol: "\u{2318}", label: "right command", pressed: false)
            }
        }
        .onAppear {
            guard !preview else { return }
            loop = Task { @MainActor in
                let said = ["open", "open YouTube", "open YouTube and play", "open YouTube and play lo-fi"]
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 900_000_000)
                    for _ in 0..<2 {
                        withAnimation(.spring(response: 0.12, dampingFraction: 1)) { pressed = true }
                        try? await Task.sleep(nanoseconds: 110_000_000)
                        withAnimation(.spring(response: 0.22, dampingFraction: 1)) { pressed = false }
                        try? await Task.sleep(nanoseconds: 120_000_000)
                    }
                    guard let chip = driver.view else { continue }
                    driver.stopped = false
                    chip.alphaValue = 1
                    chip.enter(.listening)
                    try? await Task.sleep(nanoseconds: 1_100_000_000)
                    // Your words as you say them, with a voice behind them (until you press stop).
                    for w in said where !driver.stopped {
                        chip.apply(.hearing(w), animated: true)
                        for i in 0..<5 {
                            chip.level(i % 2 == 0 ? 0.65 : 0.2)
                            try? await Task.sleep(nanoseconds: 90_000_000)
                        }
                    }
                    chip.level(0.02)
                    if !driver.stopped { try? await Task.sleep(nanoseconds: 1_300_000_000) }
                    driver.stop()
                    try? await Task.sleep(nanoseconds: 1_600_000_000)
                }
            }
        }
        .onDisappear { loop?.cancel() }
    }
}

/// Holds the demo chip; its stop button (and a click on the character) tucks it away, as it ends listening for real.
final class ChipDriver {
    weak var view: ChipView?
    var stopped = false
    func stop() {
        guard !stopped else { return }
        stopped = true
        view?.leave {}
    }
}

/// The real chip, on the light card (black pill, white words).
private struct RealChip: NSViewRepresentable {
    let driver: ChipDriver
    let preview: Bool
    func makeNSView(context: Context) -> ChipView {
        let v = ChipView(frame: NSRect(origin: .zero, size: StatusChip.size))
        v.setTone(light: true, immediately: true)
        if preview { v.apply(.hearing("open YouTube and play lo-fi"), animated: false) } else { v.alphaValue = 0 }
        v.onStop = { [driver] in driver.stop() }
        v.onToggle = { [driver] in driver.stop() }
        driver.view = v
        return v
    }
    func updateNSView(_ v: ChipView, context: Context) {}
}

private struct Keycap: View {
    let symbol: String, label: String, pressed: Bool
    var body: some View {
        VStack(spacing: 4) {
            Text(symbol).font(.system(size: 34, weight: .medium)).foregroundStyle(Color(red: 0.55, green: 0.6, blue: 0.68))
            Text(label).font(.system(size: 10, weight: .medium)).foregroundStyle(Ink.body.opacity(0.8))
        }
        .frame(width: 96, height: 96)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(.white))
        .shadow(color: Color(red: 0.25, green: 0.3, blue: 0.4).opacity(pressed ? 0.08 : 0.16), radius: pressed ? 6 : 18, y: pressed ? 2 : 9)
        .offset(y: pressed ? 3 : 0)
        .scaleEffect(pressed ? 0.97 : 1)
    }
}

/// A few things to try, with the character hopping on the corner of the card.
private struct ReadyHero: View {
    let face: FaceModel
    var body: some View {
        ZStack(alignment: .topTrailing) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Try saying").font(.system(size: 13, weight: .semibold)).foregroundStyle(Ink.title).padding(.bottom, 6)
                ForEach(["Open YouTube and play lo-fi", "Circle the Send button", "Turn on dark mode"], id: \.self) { s in
                    HStack(spacing: 10) {
                        Image(systemName: "waveform").font(.system(size: 11, weight: .semibold)).foregroundStyle(SwoopStyle.violet)
                            .frame(width: 24, height: 24).background(RoundedRectangle(cornerRadius: 7).fill(SwoopStyle.violet.opacity(0.12)))
                        Text("\u{201C}\(s)\u{201D}").font(.system(size: 13)).foregroundStyle(Ink.title)
                    }
                    .padding(.vertical, 6)
                }
            }
            .padding(18)
            .frame(width: 300, alignment: .leading)
            .floating(18)
            CharacterTile(face: face, size: 72).offset(x: 30, y: -30)
        }
    }
}
