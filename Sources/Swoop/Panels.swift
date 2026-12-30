import AppKit

/// A panel that takes the keyboard without activating Swoop, so the target app stays frontmost.
final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    var onKey: ((NSEvent) -> Bool)?
    override func keyDown(with event: NSEvent) {
        if onKey?(event) == true { return }
        super.keyDown(with: event)
    }
    override func cancelOperation(_ sender: Any?) { _ = onKey?(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!) }
}

private func makePanel(size: NSSize) -> KeyPanel {
    let p = KeyPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    p.isOpaque = false
    p.backgroundColor = .clear
    p.hasShadow = true
    p.level = .floating
    p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    p.isMovableByWindowBackground = true
    p.hidesOnDeactivate = false
    let fx = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
    fx.material = .hudWindow
    fx.state = .active
    fx.blendingMode = .behindWindow
    fx.wantsLayer = true
    fx.layer?.cornerRadius = 16
    fx.layer?.cornerCurve = .continuous
    fx.layer?.masksToBounds = true
    fx.appearance = NSAppearance(named: .darkAqua)
    p.contentView = fx
    return p
}

/// Spotlight-style field: type a request instead of speaking it.
final class CommandPanel: NSObject, NSTextFieldDelegate {
    private let panel = makePanel(size: NSSize(width: 640, height: 60))
    private let field = NSTextField()
    private let hint = NSTextField(labelWithString: "")
    var onSubmit: ((String) -> Void)?
    var onShow: (() -> Void)?
    var modeTitle: () -> String = { "" }
    private var history: [String] = []
    private var historyIndex = 0

    override init() {
        super.init()
        guard let content = panel.contentView else { return }
        let icon = NSImageView(image: NSImage(systemSymbolName: "cursorarrow.motionlines", accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = Overlay.accent
        icon.symbolConfiguration = .init(pointSize: 18, weight: .semibold)
        icon.frame = NSRect(x: 18, y: 18, width: 24, height: 24)
        content.addSubview(icon)

        field.frame = NSRect(x: 52, y: 15, width: 470, height: 30)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 21, weight: .semibold)
        field.textColor = .white
        field.placeholderAttributedString = NSAttributedString(string: "Tell Swoop what to do",
            attributes: [.foregroundColor: NSColor(white: 1, alpha: 0.35), .font: NSFont.systemFont(ofSize: 21, weight: .semibold)])
        field.delegate = self
        field.cell?.usesSingleLineMode = true
        content.addSubview(field)

        hint.frame = NSRect(x: 522, y: 21, width: 104, height: 18)
        hint.alignment = .right
        hint.font = .systemFont(ofSize: 11, weight: .semibold)
        hint.textColor = NSColor(white: 1, alpha: 0.4)
        content.addSubview(hint)
    }

    var isVisible: Bool { panel.isVisible }

    func toggle() { panel.isVisible ? hide() : show() }

    func show() {
        onShow?()
        hint.stringValue = modeTitle().uppercased()
        let screen = NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }) ?? NSScreen.main
        if let s = screen?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: s.midX - panel.frame.width / 2, y: s.minY + s.height * 0.72))
        }
        field.stringValue = ""
        historyIndex = history.count
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
    }

    func hide() { panel.orderOut(nil) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.insertNewline(_:)):
            let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            hide()
            if !text.isEmpty {
                history.append(text)
                onSubmit?(text)
            }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            hide(); return true
        case #selector(NSResponder.moveUp(_:)):
            if historyIndex > 0 { historyIndex -= 1; field.stringValue = history[historyIndex] }
            return true
        case #selector(NSResponder.moveDown(_:)):
            if historyIndex < history.count - 1 { historyIndex += 1; field.stringValue = history[historyIndex] } else { historyIndex = history.count; field.stringValue = "" }
            return true
        default:
            return false
        }
    }
}

/// The safety gate's question. Takes the keyboard so Return never reaches the target app.
final class ConfirmPanel {
    private let panel = makePanel(size: NSSize(width: 340, height: 92))
    private let title = NSTextField(labelWithString: "")
    private let sub = NSTextField(labelWithString: "\u{21A9} to do it   \u{238B} esc to cancel")
    private var resume: ((Bool) -> Void)?
    private var timer: Timer?

    init() {
        guard let content = panel.contentView else { return }
        title.frame = NSRect(x: 18, y: 46, width: 304, height: 26)
        title.font = .systemFont(ofSize: 17, weight: .bold)
        title.textColor = .white
        title.lineBreakMode = .byTruncatingTail
        content.addSubview(title)
        sub.frame = NSRect(x: 18, y: 18, width: 304, height: 18)
        sub.font = .systemFont(ofSize: 12, weight: .semibold)
        sub.textColor = NSColor(white: 1, alpha: 0.5)
        content.addSubview(sub)
        panel.onKey = { [weak self] e in
            switch e.keyCode {
            case 36, 76: self?.finish(true); return true
            case 53: self?.finish(false); return true
            default: return true
            }
        }
    }

    /// Ask on the main thread; answers false after 10 s.
    func ask(_ question: String, near p: CGPoint, completion: @escaping (Bool) -> Void) {
        DispatchQueue.main.async {
            self.finish(false)
            self.resume = completion
            self.title.stringValue = question
            let c = Overlay.cocoa(p)
            let screen = NSScreen.screens.first(where: { NSMouseInRect(c, $0.frame, false) }) ?? NSScreen.main!
            var o = NSPoint(x: c.x + 24, y: c.y - self.panel.frame.height - 24)
            o.x = min(max(o.x, screen.visibleFrame.minX + 8), screen.visibleFrame.maxX - self.panel.frame.width - 8)
            o.y = min(max(o.y, screen.visibleFrame.minY + 8), screen.visibleFrame.maxY - self.panel.frame.height - 8)
            self.panel.setFrameOrigin(o)
            self.panel.makeKeyAndOrderFront(nil)
            self.timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: false) { [weak self] _ in self?.finish(false) }
        }
    }

    func cancel() { DispatchQueue.main.async { self.finish(false) } }

    /// Read on the main thread (where ask and finish run).
    var isAsking: Bool { resume != nil }

    private func finish(_ ok: Bool) {
        timer?.invalidate(); timer = nil
        panel.orderOut(nil)
        let r = resume
        resume = nil
        r?(ok)
    }
}
