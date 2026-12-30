import AppKit
import Carbon.HIToolbox

/// Global input: double-tap Option for hands-free, hold right Option to talk, Esc twice to stop, and
/// noticing when the user touches the mouse or keyboard (Drive mode yields to them).
/// Our own events carry a tag and are ignored.
final class InputMonitor {
    var onTalkDown: (() -> Void)?
    var onTalkUp: (() -> Void)?
    var onTalkCancel: (() -> Void)?
    var onDoubleEscape: (() -> Void)?
    /// The user clicked or scrolled (main thread). Used to clear drawings once the screen moves under them.
    var onPointerAction: (() -> Void)?
    var onDoubleOption: (() -> Void)?
    var pushToTalkEnabled: () -> Bool = { true }
    private(set) var lastUserInput: UInt64 = 0
    /// Main thread. True while a request runs: ⌘⇧. then stops it instead of reaching the app.
    var stopShortcutActive = false
    var onStopShortcut: (() -> Void)?
    private(set) var lastUserAction: UInt64 = 0     // a real click or key press (not just moving the mouse)
    private(set) var stats = (flags: 0, optionDown: 0, taps: 0, doubleTaps: 0, keyDowns: 0, lastCode: 0, lastRaw: 0, dupes: 0, lastDoubleGapMs: 0)
    private var keyIsDown: [UInt16: Bool] = [:]       // per tap key, so a repeated edge is seen as one
    private var skipUp: Set<UInt16> = []              // the up of a press that was a duplicate
    private var lastUpAt: TimeInterval = 0
    private var tapsIgnoredUntil: TimeInterval = 0    // just toggled: a stray extra tap does not count
    private var optionHeld = false

    private var monitors: [Any] = []
    private var talking = false
    private var lastEsc: TimeInterval = 0
    private var optionDownAt: TimeInterval = 0
    private var otherInputWhileOption = false
    private var lastTapAt: TimeInterval = 0
    private var holdWork: DispatchWorkItem?
    private static let leftOptionMask: UInt = 0x20    // NX_DEVICELALTKEYMASK
    private static let rightOptionMask: UInt = 0x40   // NX_DEVICERALTKEYMASK
    static let holdDelay = 0.22                         // longer than a tap: push to talk
    static let tapMax = 0.4
    static let doubleTapGap = 0.5

    fileprivate var tap: CFMachPort?
    private var usingTap = false
    var source: String {
        let tapOn = tap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false
        return usingTap ? "hardware tap (\(tapOn ? "on" : "off")) + event monitor" : "event monitor"
    }
    private var recent: [(code: UInt16, type: UInt, time: TimeInterval)] = []

    /// Keys straight from the hardware event stream, ahead of other apps' taps (voice apps that grab Option
    /// would otherwise hand later listeners hollow events). Events pass through untouched.
    private func startTap() -> Bool {
        let mask = (1 << CGEventType.flagsChanged.rawValue) | (1 << CGEventType.keyDown.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let t = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
                                        eventsOfInterest: CGEventMask(mask), callback: { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let me = Unmanaged<InputMonitor>.fromOpaque(refcon).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let t = me.tap { CGEvent.tapEnable(tap: t, enable: true) }
                return Unmanaged.passUnretained(event)
            }
            // ⌘⇧. stops Swoop while it is doing something (Skydive's stop shortcut). Otherwise it is left to the app.
            if type == .keyDown, me.stopShortcutActive, event.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_ANSI_Period) {
                let f = event.flags
                if f.contains(.maskCommand), f.contains(.maskShift), !f.contains(.maskControl), !f.contains(.maskAlternate) {
                    DispatchQueue.main.async { me.onStopShortcut?() }
                    return nil
                }
            }
            if let ns = NSEvent(cgEvent: event) { DispatchQueue.main.async { me.handle(ns, fromTap: true) } }
            return Unmanaged.passUnretained(event)
        }, userInfo: refcon) else { return false }
        let src = CFMachPortCreateRunLoopSource(nil, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        tap = t
        return true
    }

    func start() {
        usingTap = startTap()
        let global: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .mouseMoved, .scrollWheel, .leftMouseDragged]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: global, handler: { [weak self] e in self?.handle(e) }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown], handler: { [weak self] e in self?.handle(e); return e }) {
            monitors.append(m)
        }
    }

    private func handle(_ e: NSEvent, fromTap: Bool = false) {
        if e.cgEvent?.getIntegerValueField(.eventSourceUserData) == Executor.tag { return }
        // Both listeners run; the same key event can arrive from each. Count it once.
        if e.type == .flagsChanged || e.type == .keyDown {
            if let t = tap, !CGEvent.tapIsEnabled(tap: t) { CGEvent.tapEnable(tap: t, enable: true) }
            let key = (code: e.keyCode, type: UInt(e.type.rawValue), time: e.timestamp)
            if recent.contains(where: { $0.code == key.code && $0.type == key.type && abs($0.time - key.time) < 0.0005 }) { return }
            recent.append(key)
            if recent.count > 16 { recent.removeFirst(recent.count - 16) }
        }
        switch e.type {
        case .flagsChanged:
            stats.flags += 1
            stats.lastCode = Int(e.keyCode)
            stats.lastRaw = Int(e.modifierFlags.rawValue & 0xFFFF_FFFF)
            let code = e.keyCode
            // Double-tap works on the right Option or right Command key only; the left ones stay free for shortcuts.
            let tapKeys: [UInt16: (mask: UInt, flag: NSEvent.ModifierFlags)] = [
                UInt16(kVK_RightOption): (0x40, .option), UInt16(kVK_RightCommand): (0x10, .command),
            ]
            if code == UInt16(kVK_Option) || code == UInt16(kVK_Command) {
                // A left-hand modifier is yours (paste, zoom, shortcuts): Swoop does nothing with it.
                otherInputWhileOption = true; lastTapAt = 0
                return
            }
            guard let key = tapKeys[code] else {
                // Blank modifier events (no key code, no flags) are injected by other apps: not a key press, ignore.
                let realModifiers: Set<UInt16> = [UInt16(kVK_Shift), UInt16(kVK_RightShift), UInt16(kVK_Control), UInt16(kVK_RightControl),
                                                  UInt16(kVK_Function), UInt16(kVK_CapsLock)]
                if realModifiers.contains(code) { otherInputWhileOption = true; lastTapAt = 0 }
                return
            }
            // Which-side bits are missing on some keyboards and when another app taps the event:
            // then fall back to the plain modifier flag.
            let sideBits = e.modifierFlags.rawValue & (key.flag == .option ? 0x60 : 0x18)
            let down = sideBits != 0 ? (e.modifierFlags.rawValue & key.mask) != 0 : e.modifierFlags.contains(key.flag)
            let now = ProcessInfo.processInfo.systemUptime
            // One physical tap must count once. The same edge can arrive twice (both listeners, or another app
            // re-posting it): a key cannot go down while it is down, or up while it is up.
            let wasDown = keyIsDown[code] ?? false
            if down == wasDown && !(down && now - optionDownAt > 2) { stats.dupes += 1; return }
            keyIsDown[code] = down
            if !down, skipUp.remove(code) != nil { lastUpAt = now; return }
            // Pressed again a few milliseconds after letting go: a copy of the last press, not a second tap.
            if down && now - lastUpAt < 0.04 { stats.dupes += 1; skipUp.insert(code); return }
            optionHeld = down
            if down {
                stats.optionDown += 1
                optionDownAt = now
                otherInputWhileOption = false
                if code == UInt16(kVK_RightOption) && pushToTalkEnabled() {
                    // Held past a tap: push to talk.
                    let w = DispatchWorkItem { [weak self] in
                        guard let self, !self.otherInputWhileOption, !self.talking else { return }
                        self.talking = true
                        self.lastTapAt = 0
                        self.onTalkDown?()
                    }
                    holdWork = w
                    DispatchQueue.main.asyncAfter(deadline: .now() + InputMonitor.holdDelay, execute: w)
                }
            } else {
                holdWork?.cancel(); holdWork = nil
                lastUpAt = now
                if talking { talking = false; onTalkUp?(); return }
                // A clean tap: two in a row toggles hands-free.
                if now - optionDownAt < InputMonitor.tapMax && !otherInputWhileOption && now >= tapsIgnoredUntil {
                    stats.taps += 1
                    if lastTapAt > 0 && now - lastTapAt < InputMonitor.doubleTapGap {
                        stats.doubleTaps += 1
                        stats.lastDoubleGapMs = Int((now - lastTapAt) * 1000)
                        lastTapAt = 0
                        tapsIgnoredUntil = now + 0.6
                        onDoubleOption?()
                    } else {
                        lastTapAt = now
                    }
                } else {
                    lastTapAt = 0
                }
            }
        case .keyDown:
            stats.keyDowns += 1
            lastUserInput = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            lastUserAction = lastUserInput
            otherInputWhileOption = true
            lastTapAt = 0
            if talking {
                // Right Option was a modifier for typing, not push to talk.
                talking = false
                onTalkCancel?()
                return
            }
            if e.keyCode == UInt16(kVK_Escape) {
                let t = ProcessInfo.processInfo.systemUptime
                if t - lastEsc < 1.0 { lastEsc = 0; onDoubleEscape?() } else { lastEsc = t }
            }
        default:
            lastUserInput = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            if e.type == .leftMouseDown || e.type == .rightMouseDown {
                lastUserAction = lastUserInput
            }
            if e.type == .leftMouseDown || e.type == .rightMouseDown || e.type == .scrollWheel { onPointerAction?() }
            // Zooming, clicking or dragging with a modifier held (Figma, browsers) is never a tap.
            if [.leftMouseDown, .rightMouseDown, .scrollWheel, .leftMouseDragged].contains(e.type) {
                otherInputWhileOption = true; lastTapAt = 0
            }
        }
    }
}

/// A system-wide hotkey through Carbon (no Input Monitoring permission needed).
enum Hotkey {
    private static var handlers: [UInt32: () -> Void] = [:]
    private static var installed = false
    private static var refs: [EventHotKeyRef?] = []

    static func register(id: UInt32, keyCode: Int, modifiers: Int, handler: @escaping () -> Void) {
        handlers[id] = handler
        if !installed {
            installed = true
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
                var hk = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                  MemoryLayout<EventHotKeyID>.size, nil, &hk)
                let id = hk.id
                DispatchQueue.main.async { Hotkey.handlers[id]?() }
                return noErr
            }, 1, &spec, nil, nil)
        }
        var ref: EventHotKeyRef?
        let hkID = EventHotKeyID(signature: OSType(0x5357_4F4F), id: id)
        RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), hkID, GetApplicationEventTarget(), 0, &ref)
        refs.append(ref)
    }
}
