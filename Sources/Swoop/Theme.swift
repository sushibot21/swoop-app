import SwiftUI

// The light theme shared by onboarding and the Console: white surfaces, soft pastel light, floating cards, black and
// soft buttons, and the character in a white tile.

enum Ink {
    static let title = Color(red: 0.07, green: 0.07, blue: 0.09)
    static let body = Color(red: 0.42, green: 0.43, blue: 0.48)
    static let faint = Color(red: 0.93, green: 0.93, blue: 0.95)
    static let faintHover = Color(red: 0.89, green: 0.89, blue: 0.92)
    static let tile = Color.white
}

struct Glow: View {
    let colors: [Color]
    var body: some View {
        GeometryReader { g in
            let w = g.size.width
            ZStack {
                cloud(colors[0], w * 1.0).offset(x: -w * 0.3, y: -110)
                cloud(colors[1], w * 0.95).offset(x: w * 0.04, y: -10)
                cloud(colors[2], w * 0.95).offset(x: w * 0.36, y: -90)
            }
            .frame(width: w, height: g.size.height)
            .overlay(LinearGradient(stops: [.init(color: .white.opacity(0), location: 0.3), .init(color: .white.opacity(0.7), location: 0.7),
                                            .init(color: .white, location: 0.92)], startPoint: .top, endPoint: .bottom))
            .clipped()
        }
        .allowsHitTesting(false)
    }
    /// A soft cloud of colour: a radial gradient (soft edges everywhere, no blur needed).
    private func cloud(_ c: Color, _ d: CGFloat) -> some View {
        Circle().fill(RadialGradient(colors: [c, c.opacity(0.55), c.opacity(0)], center: .center, startRadius: 0, endRadius: d / 2))
            .frame(width: d, height: d)
    }
}

struct InkButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Hovering { hover in
            configuration.label
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 22).frame(height: 42)
                .background(RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(hover ? Color(red: 0.2, green: 0.2, blue: 0.23) : Color(red: 0.11, green: 0.11, blue: 0.13)))
                .shadow(color: .black.opacity(hover ? 0.26 : 0.18), radius: hover ? 12 : 8, y: hover ? 6 : 4)
                .offset(y: hover && !configuration.isPressed ? -1 : 0)
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .animation(.spring(response: 0.22, dampingFraction: 1), value: configuration.isPressed)
        }
    }
}

struct SoftButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Hovering { hover in
            configuration.label
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Ink.title)
                .padding(.horizontal, 20).frame(height: 42)
                .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(hover ? Ink.faintHover : Ink.faint))
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .animation(.spring(response: 0.22, dampingFraction: 1), value: configuration.isPressed)
        }
    }
}

extension View {
    func floating(_ radius: CGFloat = 22) -> some View {
        background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Ink.tile))
            .shadow(color: Color(red: 0.25, green: 0.2, blue: 0.45).opacity(0.14), radius: 24, y: 12)
            .shadow(color: .black.opacity(0.04), radius: 2, y: 1)
    }
}

struct CharacterTile: View {
    let face: FaceModel
    var size: CGFloat
    var body: some View {
        CharacterView(model: face)
            .frame(width: size * 0.98, height: size * 0.98)
            .frame(width: size, height: size)
            .floating(size * 0.25)
    }
}

/// The right ⌥ key pressed twice, then Swoop's real status chip (the same `ChipView` as under the notch) arriving,
/// listening and filling with your words, then tucking away again.

/// The pastel light for each onboarding page and Console section.
enum Palette {
    static let sky = Color(red: 0.62, green: 0.82, blue: 1), lilac = Color(red: 0.8, green: 0.72, blue: 1)
    static let peri = Color(red: 0.62, green: 0.7, blue: 1), mint = Color(red: 0.66, green: 0.95, blue: 0.86)
    static let lime = Color(red: 0.84, green: 0.96, blue: 0.7), pink = Color(red: 1, green: 0.8, blue: 0.9)

    static func onboarding(_ p: OnboardingModel.Page) -> [Color] {
        switch p {
        case .hello: return [sky, lilac, peri]
        case .wake: return [mint, lime, sky]
        case .setup: return [pink, lilac, sky]
        case .ready: return [lilac, pink, peri]
        }
    }
    static func console(_ s: ConsoleSection) -> [Color] {
        switch s {
        case .overview: return [sky, lilac, peri]
        case .keys: return [sky, lime, mint]
        case .permissions: return [pink, lilac, sky]
        case .models: return [lilac, peri, sky]
        case .behaviour: return [mint, lime, sky]
        case .skills: return [pink, lime, sky]
        case .updates: return [lilac, pink, peri]
        case .diagnostics: return [sky, mint, peri]
        }
    }
}

/// A small rounded button for actions inside cards: black (the main one) or soft grey.
struct PillButton: ButtonStyle {
    var dark = true
    func makeBody(configuration: Configuration) -> some View {
        Hovering { hover in
            configuration.label
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(dark ? Color.white : Ink.title)
                .padding(.horizontal, 13).frame(height: 28)
                .background(Capsule().fill(dark ? (hover ? Color(red: 0.2, green: 0.2, blue: 0.23) : Color(red: 0.11, green: 0.11, blue: 0.13))
                                                : (hover ? Ink.faintHover : Ink.faint)))
                .scaleEffect(configuration.isPressed ? 0.96 : 1)
                .animation(.spring(response: 0.22, dampingFraction: 1), value: configuration.isPressed)
        }
    }
}

// MARK: Hover

private struct HoverKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// True while the pointer is over the button this sits in (set by the button styles).
    var swoopHover: Bool {
        get { self[HoverKey.self] }
        set { self[HoverKey.self] = newValue }
    }
}

/// Tracks the pointer over a button and springs its look; children read it as `swoopHover` (the arrows nudge).
struct Hovering<Content: View>: View {
    @ViewBuilder let content: (Bool) -> Content
    @State private var on = false
    var body: some View {
        content(on)
            .environment(\.swoopHover, on)
            .onHover { h in withAnimation(.spring(response: 0.26, dampingFraction: 1)) { on = h } }
    }
}

/// The arrow in Next and Back buttons: it nudges the way it points while the pointer is on the button.
struct NextArrow: View {
    var back = false
    @Environment(\.swoopHover) private var hover
    var body: some View {
        Image(systemName: back ? "arrow.left" : "arrow.right")
            .offset(x: hover ? (back ? -3 : 3) : 0)
    }
}

/// A small icon in a tinted rounded square (section icons, card rows).
struct TintIcon: View {
    let name: String, tint: Color
    var size: CGFloat = 26
    var body: some View {
        Image(systemName: name).font(.system(size: size * 0.46, weight: .semibold)).foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.3, style: .continuous).fill(tint.opacity(0.13)))
    }
}

// MARK: Minimal controls

/// A small switch: violet track when on, faint grey when off, white knob that springs across.
struct MiniSwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label
            Spacer(minLength: 12)
            Capsule()
                .fill(configuration.isOn ? SwoopStyle.violet : Color.black.opacity(0.11))
                .frame(width: 32, height: 19)
                .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                    Circle().fill(.white).frame(width: 15, height: 15).padding(2)
                        .shadow(color: .black.opacity(0.16), radius: 1.5, y: 1)
                }
                .contentShape(Capsule())
                .onTapGesture { withAnimation(.spring(response: 0.28, dampingFraction: 1)) { configuration.isOn.toggle() } }
        }
    }
}

/// A slim segmented choice: a faint track with a white pill that slides to the chosen option.
struct Segments<T: Hashable>: View {
    let options: [(T, String)]
    @Binding var value: T
    @Namespace private var ns
    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.0) { o in
                let on = o.0 == value
                Text(o.1)
                    .font(.system(size: 12, weight: on ? .semibold : .regular))
                    .foregroundStyle(on ? Ink.title : Ink.body)
                    .padding(.horizontal, 11).frame(height: 24)
                    .background {
                        if on {
                            Capsule().fill(.white).shadow(color: .black.opacity(0.09), radius: 3, y: 1)
                                .matchedGeometryEffect(id: "pill", in: ns)
                        }
                    }
                    .contentShape(Capsule())
                    .onTapGesture { withAnimation(.spring(response: 0.3, dampingFraction: 1)) { value = o.0 } }
            }
        }
        .padding(2)
        .background(Capsule().fill(Ink.faint))
        .fixedSize()
    }
}

/// A quiet menu for long lists: the current choice and a small chevron, no bezel.
struct MiniMenu<T: Hashable>: View {
    let options: [(T, String)]
    @Binding var value: T
    var body: some View {
        Menu {
            ForEach(options, id: \.0) { o in
                Button { value = o.0 } label: {
                    if o.0 == value { Label(o.1, systemImage: "checkmark") } else { Text(o.1) }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(options.first { $0.0 == value }?.1 ?? "").lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 8.5, weight: .bold)).foregroundStyle(Ink.body)
            }
            .font(.system(size: 12.5, weight: .medium)).foregroundStyle(Ink.title)
            .padding(.horizontal, 12).frame(height: 28)
            .background(Capsule().fill(Ink.faint))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
    }
}

/// Frosted glass for floating panels: Liquid Glass where the system has it, a soft material otherwise, with a
/// light rim so it reads on white.
struct GlassPanel: View {
    var radius: CGFloat = 20
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            if #available(macOS 26.0, *) {
                shape.fill(Color.white.opacity(0.01)).glassEffect(.regular, in: shape)
            } else {
                shape.fill(.ultraThinMaterial)
            }
            shape.fill(Color.white.opacity(0.38))
            shape.strokeBorder(Color.white.opacity(0.85), lineWidth: 1)
        }
        .shadow(color: Color(red: 0.25, green: 0.2, blue: 0.45).opacity(0.10), radius: 18, y: 8)
    }
}
