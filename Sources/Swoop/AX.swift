import AppKit
import ApplicationServices
import SwoopCore

/// A flattened copy of the target app's front window, taken in one pass with batched attribute reads.
final class AXSnapshot {
    let pid: pid_t
    let appName: String
    let elements: [Element]           // filtered, ids index into refs
    let refs: [AXUIElement]           // every walked node
    let parents: [Int]
    let roles: [String]
    let focusedID: Int?
    let windowFrame: CGRect?
    let takenAt: UInt64
    let ms: Double
    let nodeCount: Int
    private let index: [Int: Int]

    init(pid: pid_t, appName: String, elements: [Element], refs: [AXUIElement], parents: [Int], roles: [String],
         focusedID: Int?, windowFrame: CGRect?, takenAt: UInt64, ms: Double) {
        self.pid = pid; self.appName = appName; self.elements = elements; self.refs = refs; self.parents = parents
        self.roles = roles; self.focusedID = focusedID; self.windowFrame = windowFrame; self.takenAt = takenAt; self.ms = ms
        self.nodeCount = refs.count
        var idx: [Int: Int] = [:]
        for (i, e) in elements.enumerated() { idx[e.id] = i }
        self.index = idx
    }

    func element(_ id: Int) -> Element? { index[id].map { elements[$0] } }

    /// For a snapshot of the whole screen: which window each run of ids came from (the first is the front window).
    struct Owner {
        let ids: Range<Int>
        let pid: pid_t
        let window: AXUIElement?
        let app: String
        let title: String
        let frame: CGRect
    }
    var owners: [Owner] = []
    func owner(of id: Int) -> Owner? { owners.first { $0.ids.contains(id) } }
    /// True when this element is in another window than the one in front.
    func elsewhere(_ id: Int) -> Bool { owners.count > 1 && !(owners.first?.ids.contains(id) ?? true) }

    /// Inside a table, list or outline row (folder names, file names): editable labels, not inputs.
    func insideRow(_ id: Int) -> Bool {
        var i = id < parents.count ? parents[id] : -1, hops = 0
        while i >= 0 && hops < 6 {
            if ["AXRow", "AXOutlineRow", "AXCell"].contains(roles[i]) { return true }
            i = parents[i]; hops += 1
        }
        return false
    }

    /// Inside a web page (Safari, Chrome, Teams, Slack...): those fields need real keystrokes.
    func inWebArea(_ id: Int) -> Bool {
        var i = id, hops = 0
        while i >= 0 && i < roles.count && hops < 60 {
            if roles[i] == "AXWebArea" { return true }
            i = parents[i]; hops += 1
        }
        return false
    }
    var ageSeconds: Double { Timeline.ms(takenAt, Timeline.now()) / 1000 }

    /// Short labels to bias speech recognition toward what is on screen.
    var vocabulary: [String] {
        var seen = Set<String>(), out: [String] = []
        for e in elements where e.kind != .field && !e.label.isEmpty && e.label.count <= 30 {
            if seen.insert(e.label).inserted { out.append(e.label) }
            if out.count >= 60 { break }
        }
        return out
    }
}

enum AX {
    static func trusted(prompt: Bool) -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([key: prompt] as CFDictionary)
    }

    static let attrs: [String] = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute,
        "AXPlaceholderValue", kAXPositionAttribute, kAXSizeAttribute, kAXEnabledAttribute, kAXChildrenAttribute,
        kAXHelpAttribute,
    ]
    private static let attrsCF = attrs as CFArray
    private static var manualAXPids = Set<pid_t>()
    private static let manualLock = NSLock()

    // MARK: Attribute helpers

    static func copy(_ el: AXUIElement, _ attr: String) -> AnyObject? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success else { return nil }
        return v
    }

    static func element(_ el: AXUIElement, _ attr: String) -> AXUIElement? {
        guard let v = copy(el, attr), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    static func string(_ v: AnyObject?) -> String {
        guard let v else { return "" }
        if let s = v as? String { return s }
        if let a = v as? NSAttributedString { return a.string }
        if let n = v as? NSNumber, CFGetTypeID(v) != CFBooleanGetTypeID() { return n.stringValue }
        return ""
    }

    static func isAXError(_ v: AnyObject) -> Bool {
        CFGetTypeID(v) == AXValueGetTypeID() && AXValueGetType(v as! AXValue) == .axError
    }

    static func point(_ v: AnyObject?) -> CGPoint? {
        guard let v, CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero
        return AXValueGetValue(v as! AXValue, .cgPoint, &p) ? p : nil
    }

    static func size(_ v: AnyObject?) -> CGSize? {
        guard let v, CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var s = CGSize.zero
        return AXValueGetValue(v as! AXValue, .cgSize, &s) ? s : nil
    }

    static func frame(_ el: AXUIElement) -> CGRect? {
        guard let p = point(copy(el, kAXPositionAttribute)), let s = size(copy(el, kAXSizeAttribute)) else { return nil }
        return CGRect(origin: p, size: s)
    }

    static func actions(_ el: AXUIElement) -> [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(el, &names) == .success, let a = names as? [String] else { return [] }
        return a
    }

    static func settable(_ el: AXUIElement, _ attr: String) -> Bool {
        var ok = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(el, attr as CFString, &ok) == .success && ok.boolValue
    }

    /// Batched read; missing attributes come back nil.
    static func copyMany(_ el: AXUIElement, _ names: [String]) -> [AnyObject?] {
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(el, names as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &values) == .success,
              let vals = values as? [AnyObject], vals.count == names.count else { return Array(repeating: nil, count: names.count) }
        return vals.map { isAXError($0) ? nil : $0 }
    }

    private static let actionQueue = DispatchQueue(label: "swoop.ax.actions", qos: .userInteractive, attributes: .concurrent)

    /// Send an action and wait briefly for the answer. nil = sent, but the app is still busy handling it
    /// (AppKit buttons block the reply until their highlight flash ends).
    static func performAsync(_ el: AXUIElement, _ action: String, waitMs: Int) -> Bool? {
        let done = DispatchSemaphore(value: 0)
        var ok = false
        actionQueue.async {
            ok = AXUIElementPerformAction(el, action as CFString) == .success
            done.signal()
        }
        if done.wait(timeout: .now() + .milliseconds(waitMs)) == .timedOut { return nil }
        return ok
    }

    @discardableResult static func perform(_ el: AXUIElement, _ action: String) -> Bool {
        AXUIElementPerformAction(el, action as CFString) == .success
    }

    @discardableResult static func set(_ el: AXUIElement, _ attr: String, _ value: CFTypeRef) -> Bool {
        AXUIElementSetAttributeValue(el, attr as CFString, value) == .success
    }

    /// Something you can type into right now: a text role, or any element whose selection can take text.
    static func isTextEntry(_ el: AXUIElement) -> Bool {
        let role = string(copy(el, kAXRoleAttribute))
        if ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField", "AXSecureTextField"].contains(role) { return true }
        return settable(el, kAXSelectedTextAttribute) || settable(el, kAXValueAttribute) && role == "AXWebArea"
    }

    /// An Element for something that was not in the snapshot (the live focus).
    static func describe(_ el: AXUIElement, id: Int) -> Element {
        let v = copyMany(el, [kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, "AXPlaceholderValue",
                              kAXPositionAttribute, kAXSizeAttribute])
        var frame = CGRect.zero
        if let p = point(v[5]), let s = size(v[6]) { frame = CGRect(origin: p, size: s) }
        let title = string(v[2]), desc = string(v[3])
        return Element(id: id, role: string(v[0]), subrole: string(v[1]), label: title.isEmpty ? desc : title,
                       placeholder: string(v[4]), frame: frame, focused: true)
    }

    /// A short signature of what the target app is showing: its front window and, for web-based apps,
    /// the page or conversation inside it. Changes when the user switches tab, chat or window.
    private static var webAreas: [pid_t: (window: AXUIElement, area: AXUIElement?)] = [:]
    private static let webLock = NSLock()

    static func context(pid: pid_t) -> String {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        guard let w = element(app, kAXFocusedWindowAttribute) ?? element(app, kAXMainWindowAttribute) else { return "" }
        var parts = [string(copy(w, kAXTitleAttribute))]
        if let doc = string(copy(w, kAXDocumentAttribute)) as String?, !doc.isEmpty { parts.append(doc) }
        // Same window as last time: read the remembered web area directly (one call, not a search).
        webLock.lock(); let cached = webAreas[pid]; webLock.unlock()
        if let c = cached, CFEqual(c.window, w) {
            guard let area = c.area else { return parts.joined(separator: " | ") }
            let v = copyMany(area, [kAXTitleAttribute, "AXURL", kAXSizeAttribute])
            if let sz = size(v[2]), sz.width > 0 {
                var url = string(v[1]); if url.isEmpty, let u = v[1] as? URL { url = u.absoluteString }
                parts.append(string(v[0]) + " " + url)
                return parts.joined(separator: " | ")
            }
        }
        // Web apps keep one window title; their visible web area carries the page (Teams chat, browser tab).
        var queue: [(AXUIElement, Int)] = [(w, 0)]
        var head = 0
        while head < queue.count && head < 400 {
            let (el, depth) = queue[head]; head += 1
            let v = copyMany(el, [kAXRoleAttribute, kAXTitleAttribute, "AXURL", kAXSizeAttribute, kAXChildrenAttribute])
            if string(v[0]) == "AXWebArea", let sz = size(v[3]), sz.width > 0, sz.height > 0 {
                var url = string(v[2])
                if url.isEmpty, let u = v[2] as? URL { url = u.absoluteString }
                parts.append(string(v[1]) + " " + url)
                webLock.lock(); webAreas[pid] = (w, el); webLock.unlock()
                return parts.joined(separator: " | ")
            }
            if depth < 14 { for c in (v[4] as? [AXUIElement] ?? []) { queue.append((c, depth + 1)) } }
        }
        webLock.lock(); webAreas[pid] = (w, nil); webLock.unlock()   // a native window: no web area to look for
        return parts.joined(separator: " | ")
    }

    /// The page in front as it is right now, for checks: the focused window's title and its document address
    /// (browsers keep the active tab's URL there). Never the remembered web area of `context`, which can still be the
    /// tab or page shown before. Without a document address, the visible web area is looked up afresh.
    static func page(pid: pid_t) -> String {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        guard let w = element(app, kAXFocusedWindowAttribute) ?? element(app, kAXMainWindowAttribute) else { return "" }
        var parts = [string(copy(w, kAXTitleAttribute))]
        let doc = string(copy(w, kAXDocumentAttribute))
        if !doc.isEmpty { parts.append(doc); return parts.joined(separator: " | ") }
        // The largest visible web area: Figma's window holds a thin one for its tab bar and the file itself below it.
        var queue: [(AXUIElement, Int)] = [(w, 0)]
        var head = 0
        var best: (area: CGFloat, text: String)?
        while head < queue.count && head < 600 {
            let (el, depth) = queue[head]; head += 1
            let v = copyMany(el, [kAXRoleAttribute, kAXTitleAttribute, "AXURL", kAXSizeAttribute, kAXChildrenAttribute])
            if string(v[0]) == "AXWebArea", let sz = size(v[3]), sz.width > 0, sz.height > 0 {
                var url = string(v[2])
                if url.isEmpty, let u = v[2] as? URL { url = u.absoluteString }
                if sz.width * sz.height > (best?.area ?? 0) { best = (sz.width * sz.height, string(v[1]) + " " + url) }
                continue
            }
            if depth < 14 { for c in (v[4] as? [AXUIElement] ?? []) { queue.append((c, depth + 1)) } }
        }
        if let best { parts.append(best.text) }
        return parts.joined(separator: " | ")
    }

    /// Walk up from an element looking for a web area.
    static func inWebArea(_ el: AXUIElement) -> Bool {
        var cur: AXUIElement? = el
        for _ in 0..<40 {
            guard let c = cur else { return false }
            if string(copy(c, kAXRoleAttribute)) == "AXWebArea" { return true }
            cur = element(c, kAXParentAttribute)
        }
        return false
    }

    /// The window and focus right now, in four reads (about a millisecond). See Stamp.
    static func stamp(pid: pid_t) -> Stamp {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        var title = "", role = ""
        var wf: CGRect?, ff: CGRect?
        if let w = element(app, kAXFocusedWindowAttribute) ?? element(app, kAXMainWindowAttribute) {
            let v = copyMany(w, [kAXTitleAttribute, kAXPositionAttribute, kAXSizeAttribute])
            title = string(v[0])
            if let p = point(v[1]), let s = size(v[2]) { wf = CGRect(origin: p, size: s) }
        }
        if let f = element(app, kAXFocusedUIElementAttribute) {
            let v = copyMany(f, [kAXRoleAttribute, kAXPositionAttribute, kAXSizeAttribute])
            role = string(v[0])
            if let p = point(v[1]), let s = size(v[2]) { ff = CGRect(origin: p, size: s) }
        }
        return Stamp(title: title, window: wf, focusRole: role, focus: ff)
    }

    /// The element read earlier is still showing where it was, and not newly disabled.
    static func stillThere(_ el: AXUIElement, _ e: Element) -> Bool {
        let v = copyMany(el, [kAXPositionAttribute, kAXSizeAttribute, kAXEnabledAttribute])
        guard let p = point(v[0]), let s = size(v[1]), s.width > 0, s.height > 0 else { return false }
        if abs(p.x - e.frame.minX) + abs(p.y - e.frame.minY) > 4 { return false }
        if e.enabled, let enabled = v[2] as? Bool, !enabled { return false }
        return true
    }

    /// Which app is on top at a screen point (Swoop's own overlay does not count).
    static func owner(at p: CGPoint) -> pid_t? {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(p.x), Float(p.y), &hit) == .success, let hit else { return nil }
        var pid: pid_t = 0
        guard AXUIElementGetPid(hit, &pid) == .success, pid != getpid() else { return nil }
        return pid
    }

    static func focusedElement(pid: pid_t) -> AXUIElement? {
        element(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute)
    }

    static func hasWindow(pid: pid_t) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        return element(app, kAXFocusedWindowAttribute) != nil || element(app, kAXMainWindowAttribute) != nil
    }

    /// Chromium, Electron and WebView2 apps (Chrome, Teams, Slack, VS Code...) build their tree only when asked.
    /// Returns true the first time, when the tree may still be building.
    @discardableResult
    static func enableManualAccessibility(_ app: AXUIElement, pid: pid_t) -> Bool {
        manualLock.lock()
        let fresh = manualAXPids.insert(pid).inserted
        manualLock.unlock()
        guard fresh, let running = NSRunningApplication(processIdentifier: pid) else { return false }
        if let bid = running.bundleIdentifier, bid.hasPrefix("com.apple.") { return false }
        _ = set(app, "AXManualAccessibility", kCFBooleanTrue)
        if isChromiumLike(running.bundleURL) { _ = set(app, "AXEnhancedUserInterface", kCFBooleanTrue) }
        return true
    }

    static func isChromiumLike(_ bundle: URL?) -> Bool {
        guard let fw = bundle?.appendingPathComponent("Contents/Frameworks"),
              let items = try? FileManager.default.contentsOfDirectory(atPath: fw.path) else { return false }
        let marks = ["Electron Framework", "MSWebView2", "Chromium Embedded", "Chrome Framework", "Edge Framework", "Brave Browser Framework",
                     "Vivaldi Framework", "Opera Framework", "Arc Framework", "Helium Framework", "Dia Framework", "Comet Framework"]
        return items.contains { item in marks.contains { item.contains($0) } }
    }

    // MARK: The whole screen

    /// Every app window you can see, front to back, from the window server (size, owner, title).
    static func visibleWindows() -> [(pid: pid_t, frame: CGRect, app: String, title: String)] {
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        let me = ProcessInfo.processInfo.processIdentifier
        var out: [(pid_t, CGRect, String, String)] = []
        for w in info {
            guard (w[kCGWindowLayer as String] as? Int) == 0, let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != me,
                  (w[kCGWindowAlpha as String] as? Double ?? 1) > 0.1,
                  let b = w[kCGWindowBounds as String] as? [String: Any], let r = CGRect(dictionaryRepresentation: b as CFDictionary),
                  r.width >= 240, r.height >= 160 else { continue }
            out.append((pid, r, w[kCGWindowOwnerName as String] as? String ?? "", w[kCGWindowName as String] as? String ?? ""))
        }
        return out.map { (pid: $0.0, frame: $0.1, app: $0.2, title: $0.3) }
    }

    /// The front window's snapshot plus the other windows on screen (up to three, quickly), as one snapshot with
    /// distinct ids. `owners` says which window each element is in. Covered windows are skipped.
    static func screenSnapshot(front base: AXSnapshot, budgetMs: Double = 380) -> AXSnapshot {
        let t0 = Timeline.now()
        var elements = base.elements, refs = base.refs, parents = base.parents, roles = base.roles
        let baseTitle = AX.context(pid: base.pid)
        var owners = [AXSnapshot.Owner(ids: 0..<base.refs.count, pid: base.pid, window: nil, app: base.appName,
                                       title: baseTitle, frame: base.windowFrame ?? .zero)]
        var shown: [CGRect] = [base.windowFrame ?? .zero]
        for w in visibleWindows() {
            if owners.count >= 4 || Timeline.ms(t0, Timeline.now()) > budgetMs { break }
            if let bf = base.windowFrame, w.pid == base.pid, abs(w.frame.minX - bf.minX) < 4, abs(w.frame.minY - bf.minY) < 4 { continue }
            // Mostly hidden behind windows already read: nothing to see there.
            let covered = shown.reduce(0.0) { $0 + Double(max(0, w.frame.intersection($1).width * w.frame.intersection($1).height)) }
            if covered > Double(w.frame.width * w.frame.height) * 0.8 { continue }
            guard let ax = Executor.windows(pid: w.pid).first(where: { win in
                guard let f = AX.frame(win) else { return false }
                return abs(f.minX - w.frame.minX) < 4 && abs(f.minY - w.frame.minY) < 4 && abs(f.width - w.frame.width) < 6
            }), let s = snapshot(pid: w.pid, maxNodes: 1500, budgetMs: 110, window: ax) else { continue }
            let off = refs.count
            for e in s.elements {
                elements.append(Element(id: e.id + off, role: e.role, subrole: e.subrole, label: e.label, value: e.value,
                                        placeholder: e.placeholder, frame: e.frame, enabled: e.enabled, focused: false))
            }
            refs += s.refs
            parents += s.parents.map { $0 >= 0 ? $0 + off : -1 }
            roles += s.roles
            owners.append(AXSnapshot.Owner(ids: off..<refs.count, pid: w.pid, window: ax, app: w.app.isEmpty ? s.appName : w.app,
                                           title: w.title, frame: w.frame))
            shown.append(w.frame)
        }
        let merged = AXSnapshot(pid: base.pid, appName: base.appName, elements: elements, refs: refs, parents: parents, roles: roles,
                                focusedID: base.focusedID, windowFrame: base.windowFrame, takenAt: base.takenAt, ms: base.ms + Timeline.ms(t0, Timeline.now()))
        merged.owners = owners
        return merged
    }

    /// "Microsoft Edge, left half: Dude Perfect - YouTube" for each window in a screen snapshot, front first.
    static func describe(_ owners: [AXSnapshot.Owner]) -> String {
        let screen = NSScreen.screens.first?.frame ?? .zero
        func place(_ f: CGRect) -> String {
            if f.width > screen.width * 0.8 { return "full screen" }
            let mid = f.midX
            return mid < screen.width * 0.4 ? "left side" : (mid > screen.width * 0.6 ? "right side" : "middle")
        }
        return owners.enumerated().map { i, o in
            "\(i == 0 ? "In front" : "Also on screen"): \(o.app), \(place(o.frame))\(o.title.isEmpty ? "" : ": " + String(o.title.prefix(70)))"
        }.joined(separator: "\n")
    }

    // MARK: Snapshot

    private struct Raw {
        var role = "", subrole = "", label = "", value = "", placeholder = ""
        var frame = CGRect.zero
        var enabled = true
        var parent = -1
    }

    static func snapshot(pid: pid_t, maxNodes: Int = 4000, budgetMs: Double = 260, window chosen: AXUIElement? = nil) -> AXSnapshot? {
        let t0 = Timeline.now()
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        if enableManualAccessibility(app, pid: pid) {
            // First contact with a web-based app: wait (up to 1.5 s) for it to build its tree.
            let until = Timeline.now() + 1_500_000_000
            repeat {
                usleep(120_000)
                if let first = snapshot(pid: pid, maxNodes: 600, budgetMs: 40), first.elements.count > 8 { break }
            } while Timeline.now() < until
        }
        guard let window = chosen ?? element(app, kAXFocusedWindowAttribute) ?? element(app, kAXMainWindowAttribute)
            ?? ((copy(app, kAXWindowsAttribute) as? [AXUIElement])?.first) else { return nil }
        let windowFrame = frame(window)
        let focused = element(app, kAXFocusedUIElementAttribute)
        let clip = windowFrame?.insetBy(dx: -20, dy: -20)

        var refs: [AXUIElement] = []
        var raws: [Raw] = []
        refs.reserveCapacity(512); raws.reserveCapacity(512)
        // Breadth first: every region of the window (sidebar, list, conversation, compose box) is reached
        // before the walk sinks into one deep subtree such as a long message history.
        var queue: [(AXUIElement, Int)] = [(window, -1)]
        var head = 0
        var focusedID: Int?

        while head < queue.count {
            let (el, parent) = queue[head]
            head += 1
            if refs.count >= maxNodes { break }
            if refs.count & 63 == 0, Timeline.ms(t0, Timeline.now()) > budgetMs { break }
            var values: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(el, attrsCF, AXCopyMultipleAttributeOptions(rawValue: 0), &values) == .success,
                  let vals = values as? [AnyObject], vals.count == attrs.count else { continue }
            func v(_ i: Int) -> AnyObject? { isAXError(vals[i]) ? nil : vals[i] }

            var r = Raw()
            r.role = string(v(0))
            r.subrole = string(v(1))
            let title = string(v(2)), desc = string(v(3))
            let value = string(v(4))
            r.placeholder = string(v(5))
            if let p = point(v(6)), let s = size(v(7)) { r.frame = CGRect(origin: p, size: s) }
            if let e = v(8) as? Bool { r.enabled = e }
            let children = v(9) as? [AXUIElement] ?? []
            let help = string(v(10))
            r.parent = parent

            // Off-window subtrees (scrolled-out rows, hidden web content) cost time and mislead grounding.
            if let clip, parent >= 0, r.frame.width > 0, r.frame.height > 0, !r.frame.intersects(clip) { continue }

            let kind = Element.kind(role: r.role, subrole: r.subrole)
            r.label = !title.isEmpty ? title : (!desc.isEmpty ? desc : (kind == .text ? value : ""))
            if r.label.isEmpty, kind == .field, let tui = element(el, kAXTitleUIElementAttribute) {
                r.label = string(copy(tui, kAXValueAttribute))
                if r.label.isEmpty { r.label = string(copy(tui, kAXTitleAttribute)) }
            }
            if r.label.isEmpty, kind.actionable, !help.isEmpty, help.count < 60 { r.label = help }
            r.value = (r.role == "AXSecureTextField" || r.subrole == "AXSecureTextField") ? "" : String(value.prefix(120))

            let id = refs.count
            refs.append(el)
            raws.append(r)
            if focusedID == nil, let f = focused, CFEqual(f, el) { focusedID = id }

            // Tables: walk only the rows that are on screen.
            var kids = children
            if r.role == "AXTable" || r.role == "AXOutline" || r.role == "AXList",
               let rows = copy(el, "AXVisibleRows") as? [AXUIElement], !rows.isEmpty {
                kids = rows
            }
            for child in kids { queue.append((child, id)) }
        }

        // Whatever has focus is always in the list, even when the budget ran out first.
        if focusedID == nil, let f = focused {
            var extra: [(AXUIElement, Int)] = [(f, -1)]
            var j = 0
            while j < extra.count && j < 40 {
                let (el, parent) = extra[j]; j += 1
                var values: CFArray?
                guard AXUIElementCopyMultipleAttributeValues(el, attrsCF, AXCopyMultipleAttributeOptions(rawValue: 0), &values) == .success,
                      let vals = values as? [AnyObject], vals.count == attrs.count else { continue }
                func v(_ i: Int) -> AnyObject? { isAXError(vals[i]) ? nil : vals[i] }
                var r = Raw()
                r.role = string(v(0)); r.subrole = string(v(1))
                let title = string(v(2)), desc = string(v(3))
                r.placeholder = string(v(5))
                if let p = point(v(6)), let sz = size(v(7)) { r.frame = CGRect(origin: p, size: sz) }
                if let e = v(8) as? Bool { r.enabled = e }
                r.label = !title.isEmpty ? title : desc
                r.value = (r.role == "AXSecureTextField" || r.subrole == "AXSecureTextField") ? "" : String(string(v(4)).prefix(120))
                r.parent = parent
                let id = refs.count
                refs.append(el); raws.append(r)
                if j == 1 { focusedID = id }
                if j < 8 { for c in (v(9) as? [AXUIElement] ?? []).prefix(8) { extra.append((c, id)) } }
            }
        }

        // Give unlabeled controls the text inside them ("<link><text>Pricing</text></link>").
        for i in stride(from: raws.count - 1, through: 0, by: -1) {
            let r = raws[i]
            guard Element.kind(role: r.role, subrole: r.subrole) == .text, !r.label.isEmpty else { continue }
            var p = r.parent, hops = 0
            while p >= 0, hops < 3 {
                let k = Element.kind(role: raws[p].role, subrole: raws[p].subrole)
                if k.actionable && k != .field {
                    if raws[p].label.count < 80 {
                        raws[p].label = raws[p].label.isEmpty ? r.label : r.label + " " + raws[p].label
                    }
                    break
                }
                p = raws[p].parent; hops += 1
            }
        }

        var elements: [Element] = []
        elements.reserveCapacity(raws.count / 2)
        for (i, r) in raws.enumerated() {
            let kind = Element.kind(role: r.role, subrole: r.subrole)
            let keep = kind.actionable || ((kind == .text || kind == .image) && !r.label.isEmpty)
            guard keep, r.frame.width > 0, r.frame.height > 0 else { continue }
            elements.append(Element(id: i, role: r.role, subrole: r.subrole, label: r.label, value: r.value,
                                    placeholder: r.placeholder, frame: r.frame, enabled: r.enabled, focused: i == focusedID))
        }
        let name = NSRunningApplication(processIdentifier: pid)?.localizedName ?? "App"
        let t1 = Timeline.now()
        return AXSnapshot(pid: pid, appName: name, elements: elements, refs: refs, parents: raws.map(\.parent),
                          roles: raws.map(\.role), focusedID: focusedID, windowFrame: windowFrame, takenAt: t1,
                          ms: Timeline.ms(t0, t1))
    }
}
