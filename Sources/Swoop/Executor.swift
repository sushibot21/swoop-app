import AppKit
import ApplicationServices
import Carbon.HIToolbox
import SwoopCore

enum Mode: String, CaseIterable {
    case dry, background, drive, guide
    var title: String {
        switch self {
        case .dry: return "Dry-run"
        case .background: return "Background"
        case .drive: return "Drive"
        case .guide: return "Guide"
        }
    }
    var blurb: String {
        switch self {
        case .dry: return "Shows where it would act. Touches nothing."
        case .background: return "Acts inside the app. Your pointer stays yours."
        case .drive: return "Uses the real mouse and keyboard. Move to take over."
        case .guide: return "Points and explains. You do the clicking."
        }
    }
}

struct Outcome {
    var ok: Bool
    var via: String
    var error: String? = nil
    static func fail(_ e: String) -> Outcome { Outcome(ok: false, via: "none", error: e) }
}

/// Turns commands into Accessibility actions (background) or real input events (drive).
/// Background prefers AX: it is the fastest path (one IPC round trip) and never moves the user's pointer.
final class Executor {
    static let tag: Int64 = 0x5357_4F4F   // marks our own events so the input monitor ignores them
    private let source = CGEventSource(stateID: .privateState)
    /// Per-call timings of the last command, for the run log.
    private(set) var trace: [String] = []
    func resetTrace() { trace = [] }
    @discardableResult func timed<T>(_ name: String, _ f: () -> T) -> T {
        let t = Timeline.now(); let r = f()
        trace.append(String(format: "%@ %.2f", name, Timeline.ms(t, Timeline.now()))); return r
    }

    // MARK: Clicks

    func click(node: Int, snap: AXSnapshot, count: Int, right: Bool, mode: Mode) -> Outcome {
        guard node < snap.refs.count, let e = snap.element(node) else { return .fail("stale_element") }
        let el = snap.refs[node]
        if mode == .drive {
            postClick(at: e.center, count: count, right: right, pid: nil)
            return Outcome(ok: true, via: "hid-click")
        }
        if count == 1 && !right {
            if e.kind == .field {
                if AX.set(el, kAXFocusedAttribute, kCFBooleanTrue) { return Outcome(ok: true, via: "ax-focus") }
            }
            // Walk up a few levels for something pressable or selectable.
            var i = node, hops = 0
            while i >= 0, hops < 4 {
                let ref = snap.refs[i]
                let role = snap.roles[i]
                if role == "AXRow" || role == "AXOutlineRow" {
                    if AX.settable(ref, kAXSelectedAttribute), AX.set(ref, kAXSelectedAttribute, kCFBooleanTrue) {
                        return Outcome(ok: true, via: "ax-select")
                    }
                }
                let acts = AX.actions(ref)
                if acts.contains(kAXPressAction) {
                    switch AX.performAsync(ref, kAXPressAction, waitMs: 3) {
                    case .some(true): return Outcome(ok: true, via: "ax-press")
                    case .none: return Outcome(ok: true, via: "ax-press (app still busy)")
                    case .some(false): break
                    }
                }
                if role == "AXCell" || role == "AXStaticText" || role == "AXImage" || role == "AXGroup" { i = snap.parents[i]; hops += 1; continue }
                break
            }
        }
        if right, AX.actions(el).contains(kAXShowMenuAction), AX.perform(el, kAXShowMenuAction) {
            return Outcome(ok: true, via: "ax-menu")
        }
        // Last resort: mouse events delivered to the app's process, pointer untouched.
        postClick(at: e.center, count: count, right: right, pid: snap.pid)
        return Outcome(ok: true, via: "pid-click")
    }

    /// Press at one point, move in small steps, release at the other.
    func drag(from a: CGPoint, to b: CGPoint, pid: pid_t, mode: Mode) -> Outcome {
        let target: pid_t? = mode == .drive ? nil : pid
        func post(_ type: CGEventType, _ p: CGPoint) {
            guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: .left) else { return }
            e.setIntegerValueField(.eventSourceUserData, value: Executor.tag)
            if let target { e.postToPid(target) } else { e.post(tap: .cghidEventTap) }
        }
        if target == nil { post(.mouseMoved, a) }
        post(.leftMouseDown, a)
        usleep(30_000)
        let steps = 12
        for i in 1...steps {
            let t = CGFloat(i) / CGFloat(steps)
            post(.leftMouseDragged, CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
            usleep(8_000)
        }
        post(.leftMouseUp, b)
        return Outcome(ok: true, via: mode == .drive ? "hid-drag" : "pid-drag")
    }

    func click(point p: CGPoint, pid: pid_t, count: Int, right: Bool, mode: Mode) -> Outcome {
        postClick(at: p, count: count, right: right, pid: mode == .drive ? nil : pid)
        return Outcome(ok: true, via: mode == .drive ? "hid-click" : "pid-click")
    }

    func focus(node: Int, snap: AXSnapshot, mode: Mode) -> Outcome {
        guard node < snap.refs.count, let e = snap.element(node) else { return .fail("stale_element") }
        if mode == .drive {
            postClick(at: e.center, count: 1, right: false, pid: nil)
            return Outcome(ok: true, via: "hid-click")
        }
        if timed("focus", { AX.set(snap.refs[node], kAXFocusedAttribute, kCFBooleanTrue) }) { return Outcome(ok: true, via: "ax-focus") }
        postClick(at: e.center, count: 1, right: false, pid: snap.pid)
        return Outcome(ok: true, via: "pid-click")
    }

    // MARK: Typing

    func setValue(node: Int, snap: AXSnapshot, text: String) -> Outcome {
        guard node < snap.refs.count else { return .fail("stale_element") }
        return AX.set(snap.refs[node], kAXValueAttribute, text as CFString) ? Outcome(ok: true, via: "ax-value") : .fail("value_not_settable")
    }

    static let codeWords = ["verification code", "one-time", "one time", "2fa", "otp", "passcode", "security code", "authentication code",
                            "sms code", "6-digit", "6 digit", "auth code", "password", "pin code"]

    /// Type into a field we just focused and already know from the tree: no extra lookups, one insert call.
    func type(_ text: String, into el: AXUIElement, known e: Element, web: Bool, pid: pid_t, mode: Mode) -> Outcome {
        if Risk.looksSecret(text) { return .fail("looks_like_a_secret") }
        if e.isSecure { return .fail("password_field") }
        let words = (e.label + " " + e.placeholder).lowercased()
        if Executor.codeWords.contains(where: words.contains) { return .fail("verification_code") }
        if web {
            // Web pages only see real keystrokes; an Accessibility insert would leave their state empty.
            timed("keys", { typeKeys(text, pid: mode == .drive ? nil : pid) })
            // Keystrokes queue up in the app; wait until they have landed before the next step can move focus.
            let landed = timed("landed", { Executor.waitForText(el, text, timeoutMs: 600) })
            return Outcome(ok: true, via: (mode == .drive ? "hid-keys" : "web-keys") + (landed ? "" : " (unconfirmed)"))
        }
        if mode != .drive, !text.contains("\n"), timed("insert", { AX.set(el, kAXSelectedTextAttribute, text as CFString) }) {
            return Outcome(ok: true, via: "ax-insert")
        }
        return type(text, pid: pid, mode: mode)
    }

    func type(_ text: String, pid: pid_t, mode: Mode) -> Outcome {
        if Risk.looksSecret(text) { return .fail("looks_like_a_secret") }
        if mode == .drive {
            typeKeys(text, pid: nil)
            return Outcome(ok: true, via: "hid-keys")
        }
        if let f = timed("focused?", { AX.focusedElement(pid: pid) }) {
            // One round trip for everything we need to know about the field.
            let v = timed("read", { AX.copyMany(f, [kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
                                    "AXPlaceholderValue", kAXHelpAttribute, "AXIdentifier"]) })
            let role = AX.string(v[0]), sub = AX.string(v[1])
            if role == "AXSecureTextField" || sub == "AXSecureTextField" { return .fail("password_field") }
            let words = v[2...].map { AX.string($0) }.joined(separator: " ").lowercased()
            if Executor.codeWords.contains(where: words.contains) { return .fail("verification_code") }
            if timed("web?", { AX.inWebArea(f) }) {
                timed("keys", { typeKeys(text, pid: pid) })
                let landed = timed("landed", { Executor.waitForText(f, text, timeoutMs: 600) })
                return Outcome(ok: true, via: "web-keys" + (landed ? "" : " (unconfirmed)"))
            }
            // Insert at the caret through the field editor: fires the app's change handlers like real typing.
            if !text.contains("\n"), timed("settable?", { AX.settable(f, kAXSelectedTextAttribute) }),
               timed("insert", { AX.set(f, kAXSelectedTextAttribute, text as CFString) }) {
                return Outcome(ok: true, via: "ax-insert")
            }
        }
        typeKeys(text, pid: pid)
        return Outcome(ok: true, via: "pid-keys")
    }

    // MARK: Keys

    func press(_ chord: [String], pid: pid_t, mode: Mode) -> Outcome {
        guard let key = chord.last, let code = Executor.keyCodes[key] else { return .fail("unknown_key") }
        var flags: CGEventFlags = []
        for m in chord.dropLast() {
            switch m {
            case "cmd": flags.insert(.maskCommand)
            case "shift": flags.insert(.maskShift)
            case "opt": flags.insert(.maskAlternate)
            case "ctrl": flags.insert(.maskControl)
            case "fn": flags.insert(.maskSecondaryFn)
            default: break
            }
        }
        if ["up", "down", "left", "right", "home", "end", "pageup", "pagedown", "fwddelete"].contains(key) {
            flags.insert(.maskSecondaryFn)
            if ["up", "down", "left", "right"].contains(key) { flags.insert(.maskNumericPad) }
        }
        if mode != .drive, chord.count == 1, key == "return" || key == "escape", let f = AX.focusedElement(pid: pid) {
            let action = key == "return" ? kAXConfirmAction : kAXCancelAction
            if AX.actions(f).contains(action), AX.perform(f, action) { return Outcome(ok: true, via: "ax-confirm") }
        }
        // Keystrokes queue in the app while Accessibility calls jump the queue: let the key land first.
        let focusBefore = key == "tab" ? AX.focusedElement(pid: pid) : nil
        postKey(code, flags: flags, pid: mode == .drive ? nil : pid)
        if key == "tab" {
            let deadline = Timeline.now() + 250_000_000
            repeat {
                usleep(4000)
                if let now = AX.focusedElement(pid: pid), let before = focusBefore, !CFEqual(now, before) { break }
            } while Timeline.now() < deadline
        } else {
            usleep(20_000)
        }
        return Outcome(ok: true, via: mode == .drive ? "hid-key" : "pid-key")
    }

    // MARK: Scroll

    func scroll(_ dir: ScrollDir, lines: Int, pid: pid_t, at p: CGPoint?, mode: Mode) -> Outcome {
        let n = Int32(max(1, min(200, lines)))
        let (dy, dx): (Int32, Int32) = {
            switch dir {
            case .up: return (n, 0)
            case .down: return (-n, 0)
            case .left: return (0, n)
            case .right: return (0, -n)
            }
        }()
        guard let ev = CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0) else {
            return .fail("event")
        }
        ev.setIntegerValueField(.eventSourceUserData, value: Executor.tag)
        if mode == .drive {
            ev.post(tap: .cghidEventTap)
            return Outcome(ok: true, via: "hid-scroll")
        }
        if let p { ev.location = p }
        ev.postToPid(pid)
        return Outcome(ok: true, via: "pid-scroll")
    }

    // MARK: Windows

    /// Standard, visible windows of an app, front first.
    static func windows(pid: pid_t) -> [AXUIElement] {
        let app = AXUIElementCreateApplication(pid)
        let all = AX.copy(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
        return all.filter {
            AX.string(AX.copy($0, kAXSubroleAttribute)) == "AXStandardWindow" && (AX.copy($0, kAXMinimizedAttribute) as? Bool) != true
        }
    }

    /// The usable area of the screen a window is on, in Accessibility (top-left) coordinates.
    static func usableArea(for win: AXUIElement?) -> CGRect {
        let primaryH = NSScreen.screens.first?.frame.height ?? 0
        var screen = NSScreen.main ?? NSScreen.screens.first!
        if let w = win, let f = AX.frame(w) {
            let c = CGPoint(x: f.midX, y: primaryH - f.midY)
            screen = NSScreen.screens.first(where: { NSMouseInRect(c, $0.frame, false) }) ?? screen
        }
        let v = screen.visibleFrame
        return CGRect(x: v.minX, y: primaryH - v.maxY, width: v.width, height: v.height)
    }

    @discardableResult
    static func place(_ win: AXUIElement, _ r: CGRect) -> Bool {
        var p = r.origin, s = r.size
        guard let pv = AXValueCreate(.cgPoint, &p), let sv = AXValueCreate(.cgSize, &s) else { return false }
        // Size, position, size again: some apps clamp the size until the window has moved.
        _ = AX.set(win, kAXSizeAttribute, sv)
        let ok = AX.set(win, kAXPositionAttribute, pv)
        _ = AX.set(win, kAXSizeAttribute, sv)
        AX.perform(win, kAXRaiseAction)
        return ok
    }

    // MARK: Open

    /// Opens an app, folder or URL. Returns the pid that should become the target.
    /// `browser`: a web address opens there (the browser in front) instead of the default browser.
    func open(_ name: String, browser: URL? = nil) -> (Outcome, pid_t?) {
        let ws = NSWorkspace.shared
        let schemeLike = name.range(of: #"^[a-z][a-z0-9+.-]{1,20}:"#, options: .regularExpression) != nil && !name.contains(" ")
        if schemeLike, let url = URL(string: name) {
            let done = DispatchSemaphore(value: 0)
            var pid: pid_t?
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = true
            if let browser, url.scheme == "https" || url.scheme == "http" {
                ws.open([url], withApplicationAt: browser, configuration: cfg) { app, _ in pid = app?.processIdentifier; done.signal() }
                _ = done.wait(timeout: .now() + 5)
                return (Outcome(ok: true, via: "open-url"), pid)
            }
            ws.open(url, configuration: cfg) { app, _ in pid = app?.processIdentifier; done.signal() }
            _ = done.wait(timeout: .now() + 5)
            return (Outcome(ok: true, via: "open-url"), pid)
        }
        let expanded = (name as NSString).expandingTildeInPath
        var isDir: ObjCBool = false
        if expanded.hasPrefix("/"), FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir), isDir.boolValue,
           !ws.isFilePackage(atPath: expanded) {
            ws.open(URL(fileURLWithPath: expanded))
            return (Outcome(ok: true, via: "open-folder"), NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.processIdentifier)
        }
        guard let url = AppIndex.shared.url(for: name) else { return (.fail("app_not_found"), nil) }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        let done = DispatchSemaphore(value: 0)
        var pid: pid_t?
        var failed = false
        ws.openApplication(at: url, configuration: cfg) { app, err in
            pid = app?.processIdentifier
            failed = err != nil
            done.signal()
        }
        if done.wait(timeout: .now() + 6) == .timedOut { return (.fail("open_timeout"), nil) }
        return failed ? (.fail("open_failed"), nil) : (Outcome(ok: true, via: "open-app"), pid)
    }

    // MARK: Raw events

    func postKey(_ code: CGKeyCode, flags: CGEventFlags, pid: pid_t?) {
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { continue }
            e.flags = flags
            e.setIntegerValueField(.eventSourceUserData, value: Executor.tag)
            if let pid { e.postToPid(pid) } else { e.post(tap: .cghidEventTap) }
        }
    }

    /// One key event per character, on the matching physical key, like a person typing.
    /// Web and Electron editors (Teams, Slack, Gmail) track their own state from key events
    /// and ignore multi-character events, leaving the placeholder up and the text unsent.
    func typeKeys(_ text: String, pid: pid_t?) {
        for ch in text {
            if ch == "\n" { postKey(CGKeyCode(kVK_Return), flags: [], pid: pid); continue }
            let (code, shift) = Executor.physicalKey[ch] ?? (0, false)
            let units = Array(String(ch).utf16)
            for down in [true, false] {
                guard let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { continue }
                e.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                e.flags = shift ? .maskShift : []
                e.setIntegerValueField(.eventSourceUserData, value: Executor.tag)
                if let pid { e.postToPid(pid) } else { e.post(tap: .cghidEventTap) }
            }
        }
    }

    /// Poll a field until its value contains the text (whitespace-insensitive), or time out.
    static func waitForText(_ el: AXUIElement, _ text: String, timeoutMs: Int) -> Bool {
        let want = text.filter { !$0.isWhitespace }
        guard !want.isEmpty else { return true }
        let deadline = Timeline.now() + UInt64(timeoutMs) * 1_000_000
        repeat {
            let have = AX.string(AX.copy(el, kAXValueAttribute)).filter { !$0.isWhitespace }
            if have.hasSuffix(want) || have.contains(want) { return true }
            usleep(3000)
        } while Timeline.now() < deadline
        return false
    }

    static let physicalKey: [Character: (CGKeyCode, Bool)] = {
        var m: [Character: (CGKeyCode, Bool)] = [:]
        for (k, code) in keyCodes where k.count == 1 {
            let c = Character(k)
            m[c] = (code, false)
            if c.isLetter { m[Character(k.uppercased())] = (code, true) }
        }
        m[" "] = (CGKeyCode(kVK_Space), false)
        let shifted: [Character: String] = ["!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6", "&": "7", "*": "8", "(": "9", ")": "0",
                                            "_": "-", "+": "=", "{": "[", "}": "]", "|": "\\", ":": ";", "\"": "'", "<": ",", ">": ".", "?": "/", "~": "`"]
        for (c, base) in shifted { if let code = keyCodes[base] { m[c] = (code, true) } }
        return m
    }()

    /// Hardware keys for volume, brightness and playback (NX_KEYTYPE_*), shown with the system's own HUD.
    func media(_ key: String, times: Int) -> Outcome {
        let types: [String: Int] = ["volumeup": 0, "volumedown": 1, "brightnessup": 2, "brightnessdown": 3, "mute": 7,
                                    "play": 16, "pause": 16, "resume": 16, "next": 17, "previous": 18]
        guard let t = types[key] else { return .fail("unknown_media_key") }
        for _ in 0..<max(1, min(16, times)) {
            for down in [true, false] {
                let flags = NSEvent.ModifierFlags(rawValue: down ? 0xA00 : 0xB00)
                let data1 = (t << 16) | ((down ? 0xA : 0xB) << 8)
                guard let ev = NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: flags, timestamp: 0,
                                                  windowNumber: 0, context: nil, subtype: 8, data1: data1, data2: -1),
                      let cg = ev.cgEvent else { continue }
                cg.setIntegerValueField(.eventSourceUserData, value: Executor.tag)
                cg.post(tap: .cghidEventTap)
            }
        }
        return Outcome(ok: true, via: "media-key")
    }

    /// Label, placeholder and description of the focused field, in one round trip.
    func focusedFieldText(pid: pid_t) -> String {
        guard let f = AX.focusedElement(pid: pid) else { return "" }
        return AX.copyMany(f, [kAXTitleAttribute, kAXDescriptionAttribute, "AXPlaceholderValue", kAXHelpAttribute])
            .map { AX.string($0) }.joined(separator: " ")
    }

    func postClick(at p: CGPoint, count: Int, right: Bool, pid: pid_t?) {
        let (down, up, button): (CGEventType, CGEventType, CGMouseButton) =
            right ? (.rightMouseDown, .rightMouseUp, .right) : (.leftMouseDown, .leftMouseUp, .left)
        if pid == nil, let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left) {
            move.setIntegerValueField(.eventSourceUserData, value: Executor.tag)
            move.post(tap: .cghidEventTap)
        }
        for n in 1...max(1, count) {
            for t in [down, up] {
                guard let e = CGEvent(mouseEventSource: source, mouseType: t, mouseCursorPosition: p, mouseButton: button) else { continue }
                e.setIntegerValueField(.mouseEventClickState, value: Int64(n))
                e.setIntegerValueField(.eventSourceUserData, value: Executor.tag)
                if let pid { e.postToPid(pid) } else { e.post(tap: .cghidEventTap) }
            }
        }
    }

    static let keyCodes: [String: CGKeyCode] = {
        var m: [String: Int] = [
            "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "e": kVK_ANSI_E, "f": kVK_ANSI_F,
            "g": kVK_ANSI_G, "h": kVK_ANSI_H, "i": kVK_ANSI_I, "j": kVK_ANSI_J, "k": kVK_ANSI_K, "l": kVK_ANSI_L,
            "m": kVK_ANSI_M, "n": kVK_ANSI_N, "o": kVK_ANSI_O, "p": kVK_ANSI_P, "q": kVK_ANSI_Q, "r": kVK_ANSI_R,
            "s": kVK_ANSI_S, "t": kVK_ANSI_T, "u": kVK_ANSI_U, "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X,
            "y": kVK_ANSI_Y, "z": kVK_ANSI_Z,
            "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3, "4": kVK_ANSI_4,
            "5": kVK_ANSI_5, "6": kVK_ANSI_6, "7": kVK_ANSI_7, "8": kVK_ANSI_8, "9": kVK_ANSI_9,
            "=": kVK_ANSI_Equal, "-": kVK_ANSI_Minus, "[": kVK_ANSI_LeftBracket, "]": kVK_ANSI_RightBracket,
            "'": kVK_ANSI_Quote, ";": kVK_ANSI_Semicolon, "\\": kVK_ANSI_Backslash, ",": kVK_ANSI_Comma,
            "/": kVK_ANSI_Slash, ".": kVK_ANSI_Period, "`": kVK_ANSI_Grave,
            "return": kVK_Return, "tab": kVK_Tab, "space": kVK_Space, "delete": kVK_Delete, "escape": kVK_Escape,
            "fwddelete": kVK_ForwardDelete, "home": kVK_Home, "end": kVK_End, "pageup": kVK_PageUp, "pagedown": kVK_PageDown,
            "left": kVK_LeftArrow, "right": kVK_RightArrow, "down": kVK_DownArrow, "up": kVK_UpArrow,
            "f1": kVK_F1, "f2": kVK_F2, "f3": kVK_F3, "f4": kVK_F4, "f5": kVK_F5, "f6": kVK_F6,
            "f7": kVK_F7, "f8": kVK_F8, "f9": kVK_F9, "f10": kVK_F10, "f11": kVK_F11, "f12": kVK_F12,
        ]
        m["enter"] = kVK_Return
        return m.mapValues { CGKeyCode($0) }
    }()
}
