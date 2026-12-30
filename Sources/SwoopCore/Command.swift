import Foundation
import CoreGraphics

/// What kind of control a phrase like "the send button" or "the name field" points at.
public enum RoleHint: String, Sendable {
    case any, button, field, search, link, tab, menu, checkbox
}

/// Where an action lands. Labels are resolved against the Accessibility tree at run time.
public enum Target: Equatable, Sendable {
    case pointer                    // wherever the mouse is
    case element(Int)               // #id from the element list the model saw
    case label(String, RoleHint)    // "Search", .search
    case nth(String, RoleHint, Int) // "the second Designing with AI" (1-based; -1 = last)
    case point(Double, Double)      // screenshot pixels (model) or screen points (instant)
}

/// Window arrangements Swoop does directly (Accessibility positions and sizes, no shortcuts).
public enum Layout: Equatable, Sendable {
    case left, right, maximize
    case minimize                     // the front window into the Dock
    case maximizeSide(Bool)           // of an app's windows side by side, the left (true) or right one fills the screen
    case hide(String?)                // hide an app (the front one when nil)
    case sideBySide(String?)          // two windows of one app (front app when nil)
    case split(String, String, String?)  // left, right (apps or sites, decided at run time), browser if named
    case side(String, Bool)           // one app or site to the left (true) or right half
}

public enum ScrollDir: String, Sendable {
    case up, down, left, right
}

/// Marks drawn on the screen by hand, like a person showing you something. They never touch the app.
public enum InkShape: String, Sendable, CaseIterable {
    case circle, underline, arrow, box, highlight, write, note, label
}

/// Files through Spotlight and Finder.
public enum FileAction: String, Sendable {
    case open, reveal, search, latestDownload, revealLatestDownload
}

/// Ink colours by name (the model and the grammar use words, never hex).
public enum InkColor {
    public static let names: Set<String> = ["red", "orange", "yellow", "green", "blue", "purple", "pink", "white", "black"]
}

/// Mac settings Swoop changes itself. Privacy and security panes are never on this list.
public enum SystemAction {
    public static let simple: Set<String> = ["dark", "light", "toggledark", "lock", "screenshot", "screenshotarea", "screenshotwindow", "sleepdisplay"]
    public static let panes: [String: String] = [
        "bluetooth": "com.apple.BluetoothSettings",
        "wifi": "com.apple.wifi-settings-extension",
        "network": "com.apple.Network-Settings.extension",
        "sound": "com.apple.Sound-Settings.extension",
        "displays": "com.apple.Displays-Settings.extension",
        "battery": "com.apple.Battery-Settings.extension",
        "keyboard": "com.apple.Keyboard-Settings.extension",
        "trackpad": "com.apple.Trackpad-Settings.extension",
        "mouse": "com.apple.Mouse-Settings.extension",
        "notifications": "com.apple.Notifications-Settings.extension",
        "focus": "com.apple.Focus-Settings.extension",
        "wallpaper": "com.apple.Wallpaper-Settings.extension",
        "appearance": "com.apple.Appearance-Settings.extension",
        "dock": "com.apple.Desktop-Settings.extension",
        "general": "com.apple.systempreferences.GeneralSettings",
        "softwareupdate": "com.apple.Software-Update-Settings.extension",
        "printers": "com.apple.Print-Scanner-Settings.extension",
    ]
    public static func isValid(_ s: String) -> Bool {
        if simple.contains(s) { return true }
        if s.hasPrefix("settings:") { return panes[String(s.dropFirst(9))] != nil }
        return false
    }
}

public enum Command: Equatable, Sendable {
    case click(Target, count: Int, right: Bool)
    case focus(Target)
    case type(String, into: Target?)
    case press([String])            // canonical chord: modifiers (ctrl, opt, shift, cmd) then one key
    case scroll(ScrollDir, Int)     // lines
    case open(String)               // app name, folder or URL
    case wait(Int)                  // milliseconds
    case say(String)
    case done(String?)
    case point(Target, String?)     // show where, do not act (Guide)
    case setValue(Target, String)   // replace a field's whole value
    case choose(Int)                // answer "which one?" (1-based; -1 = last)
    case drag(Target, Target)       // press, move, release (draw in a canvas, move a file)
    case windows(Layout)
    case draw(String)               // a shape in a design app: rectangle, square, ellipse, circle, line, arrow, frame
    case quit(String)               // quit an app by name
    case media(String, Int)         // volumeup, volumedown, mute, brightnessup, brightnessdown, play, next, previous; repeat count
    case ink(InkShape, Target, text: String?, color: String?)   // draw on the screen; nothing is clicked
    case erase                      // remove what Swoop drew
    case files(FileAction, String)  // Spotlight: open or reveal a file, or search in a Finder window
    case system(String)             // SystemAction: appearance, lock, screenshots, display sleep, "settings:<pane>"
    case clearText(Target?)         // empty a text field (the focused one, else the likeliest input); never sends
    case eraseOrClear               // "erase that": the drawings if there are any, else the text being typed
    case openThing(String)          // "open X" where X is no app or site: a control by that name, else (in a browser) go there
    case folder(String)             // downloads, documents, desktop, applications, home, recents: in Finder
    case setting(String, String)    // Swoop's own settings by voice: ("talk", "off" | "voice")
    case about(String)              // questions about Swoop itself: "model", "who", "help"
    case memory(String, String)     // "add"/"forget" a note, "list" or "reset" them (Swoop's memory across launches)
    case recap                      // "what did you do": the last request and its steps
    case focusWindow(String?, Bool) // bring the left (true) or right window of an app (the front one when nil) to the front
    case calc(String, String)       // a sum: Calculator keys ("10*2=", "*2=", "\u{1b}" clears) and the worked answer ("10 × 2 = 20")
    case sticky([String])           // sticky notes on the FigJam board in front, one per text ("" = an empty one, left open for typing)
    case stickyHere(String)         // one sticky where the mouse pointer is
    case note(String, String)       // Notes: "add" a line, "start"/"stop" taking notes of what is said, "show" today's note
    case share(String)              // in the meeting app: "screen", "window" (the one in front), an app's window, or "stop"
    case fileOp(String, String, [String])  // Finder chores: "mkdir" (place, names), "move" (place, [kind, folder]), "tidy" (place, [])
    case shortcut(String)           // run an Apple Shortcut by (roughly) its name
    case ask(String, String)        // hand a question to an assistant app or site: ("ChatGPT", "three names for a coffee shop")
    case watch(String)              // watch the app in front for something ("Mira replies"); "" stops watching
    case closeAllTabs(String?)      // every tab of the front window of that app (the front app when nil), until the window goes
    case hovered(String)            // the thing under the mouse pointer: "close", "open", "copy", "select"
    case playSong(String)           // Spotify: search for it and press that song's own Play button ("" = the first song showing)
    case figmaNew(String)           // Figma: a new "design", "figjam" or "slides" file from Home's own New buttons
    case figjam(String, [String])   // FigJam: ("tool", [name]), ("shape", [Shape, text?]), ("text", [text]), ("section", [name?]),
                                    // ("table", []), ("connect", [a, b]), ("stamp", [Stamp, on?]), ("comment", [text, on?])

    /// The same command aimed at another target (used to answer "which one?").
    public func retargeted(_ t: Target) -> Command {
        switch self {
        case .click(_, let c, let r): return .click(t, count: c, right: r)
        case .focus: return .focus(t)
        case .type(let s, _): return .type(s, into: t)
        case .setValue(_, let s): return .setValue(t, s)
        case .point(_, let n): return .point(t, n)
        case .ink(let shape, _, let text, let color): return .ink(shape, t, text: text, color: color)
        case .clearText: return .clearText(t)
        default: return self
        }
    }

    /// Refers to a #id from an element list.
    public var usesElementID: Bool {
        switch self {
        case .click(.element, _, _), .focus(.element), .type(_, .some(.element)), .setValue(.element, _), .point(.element, _),
             .ink(_, .element, _, _): return true
        default: return false
        }
    }

    /// Commands that can change what is on screen, so a cached element list goes stale.
    public var changesScreen: Bool {
        switch self {
        case .click, .open, .scroll: return true
        case .press(let keys): return keys != ["shift"] // any key press may change UI
        case .files, .folder, .clearText: return true
        case .system(let s): return s != "dark" && s != "light" && s != "toggledark"
        default: return false
        }
    }

    /// Needs no window and moves no focus, so it can run at the same time as another request
    /// ("turn it down" while Swoop is still typing an email).
    public var runsAlongside: Bool {
        switch self {
        case .media, .erase, .setting, .about: return true
        case .system(let s): return s == "dark" || s == "light" || s == "toggledark"
        default: return false
        }
    }

    /// Short human description for the on-screen bubble.
    public func describe(label: String? = nil) -> String {
        func q(_ s: String) -> String { "\u{201C}\(s)\u{201D}" }
        switch self {
        case .click(let t, let count, let right):
            let verb = right ? "Right-click" : (count == 2 ? "Double-click" : "Click")
            if let label, !label.isEmpty { return "\(verb) \(q(label))" }
            if case .label(let s, _) = t { return "\(verb) \(q(s))" }
            if case .nth(let s, _, let n) = t { return "\(verb) \(q(s)) #\(n == -1 ? "last" : String(n))" }
            return verb
        case .focus(let t):
            if let label, !label.isEmpty { return "Focus \(q(label))" }
            if case .label(let s, _) = t { return "Focus \(q(s))" }
            return "Focus"
        case .type(let text, _):
            let short = text.count > 40 ? String(text.prefix(40)) + "\u{2026}" : text
            return "Type \(q(short))"
        case .press(let keys): return "Press " + Keys.display(keys)
        case .scroll(let d, let n): return "Scroll \(d.rawValue) \(n)"
        case .open(let name): return "Open \(name)"
        case .wait(let ms): return "Wait \(ms) ms"
        case .say(let s): return s
        case .done(let s): return s ?? "Done"
        case .choose(let n):
            return n == -1 ? "The last one" : "Number \(n)"
        case .drag: return "Drag"
        case .draw(let shape): return "Draw a \(shape.split(separator: " ").first.map(String.init) ?? shape)"
        case .quit(let app): return "Quit \(app)"
        case .windows(let l):
            switch l {
            case .left: return "Window to the left half"
            case .right: return "Window to the right half"
            case .maximize: return "Window fills the screen"
            case .minimize: return "Minimise the window"
            case .maximizeSide(let left): return "Fill the screen with the \(left ? "left" : "right") window"
            case .hide(let app): return "Hide " + (app ?? "this app")
            case .sideBySide(let app): return "Two \(app ?? "") windows side by side".replacingOccurrences(of: "  ", with: " ")
            case .split(let a, let b, let br): return "\(a.capitalized) left, \(b.capitalized) right" + (br.map { " in \($0)" } ?? "")
            case .side(let a, let left): return "\(a.capitalized) on the \(left ? "left" : "right")"
            }
        case .setValue(_, let text):
            return "Set to \u{201C}\(text.prefix(40))\u{201D}"
        case .media(let key, let n):
            let names = ["volumeup": "Volume up", "volumedown": "Volume down", "mute": "Mute", "brightnessup": "Brightness up",
                         "brightnessdown": "Brightness down", "play": "Play/pause", "pause": "Pause", "resume": "Play", "next": "Next track",
                         "previous": "Previous track"]
            return (names[key] ?? key) + (n > 1 ? " \u{00D7}\(n)" : "")
        case .point(let t, let note):
            if let note, !note.isEmpty { return note }
            if let label, !label.isEmpty { return "Here: \(q(label))" }
            if case .label(let s, _) = t { return "Here: \(q(s))" }
            return "Here"
        case .ink(let shape, let t, let text, _):
            var name = label ?? ""
            if name.isEmpty, case .label(let s, _) = t { name = s }
            let on = name.isEmpty ? "" : " " + q(name)
            switch shape {
            case .circle: return "Circle" + on
            case .underline: return "Underline" + on
            case .arrow: return "Arrow to" + (on.isEmpty ? " here" : on)
            case .box: return "Box" + on
            case .highlight: return "Highlight" + on
            case .write: return "Write " + q(String((text ?? "").prefix(40)))
            case .note: return text.map { String($0.prefix(60)) } ?? "Note"
            case .label: return "Answer: " + q(String((text ?? "").prefix(60)))
            }
        case .erase: return "Erase drawings"
        case .files(let a, let name):
            switch a {
            case .open: return "Open file \(q(name))"
            case .reveal: return "Show \(q(name)) in Finder"
            case .search: return "Search Finder for \(q(name))"
            case .latestDownload: return "Open the latest download"
            case .revealLatestDownload: return "Show the latest download"
            }
        case .clearText: return "Clear the text"
        case .eraseOrClear: return "Erase"
        case .openThing(let s): return "Open \(s)"
        case .folder(let f): return "Go to \(f.capitalized)"
        case .setting(let k, let v): return k == "talk" ? (v == "off" ? "Stop talking back" : "Talk back") : "\(k): \(v)"
        case .about: return "About Swoop"
        case .memory(let a, let t):
            switch a {
            case "add": return "Remember \(q(String(t.prefix(60))))"
            case "forget": return "Forget \(q(String(t.prefix(60))))"
            case "reset": return "Forget everything"
            default: return "What I remember"
            }
        case .recap: return "What I did"
        case .sticky(let texts): return texts == [""] ? "New sticky" : texts.count == 1 ? "Sticky \(q(String(texts[0].prefix(50))))" : "\(texts.count) stickies"
        case .stickyHere(let t): return t.isEmpty ? "New sticky here" : "Sticky \(q(String(t.prefix(50)))) here"
        case .note(let a, let t):
            switch a {
            case "add": return "Note \(q(String(t.prefix(60))))"
            case "start": return "Take notes"
            case "stop": return "Stop taking notes"
            default: return "Show my notes"
            }
        case .fileOp(let action, let place, let args):
            let at = place.isEmpty ? "" : place == "here" ? " here" : " in \(place.capitalized)"
            switch action {
            case "mkdir": return args.count == 1 ? "New folder \(q(args[0]))\(at)" : "New folders \(args.map(q).joined(separator: ", "))\(at)"
            case "move": return "Move the \(args.first ?? "files")\(at) into \(q(args.last ?? ""))"
            default: return "Tidy up \(place == "here" ? "this folder" : place.capitalized) by type"
            }
        case .shortcut(let name): return "Run the shortcut \(q(name))"
        case .ask(let app, let question): return "Ask \(app) \(q(String(question.prefix(50))))"
        case .watch(let what): return what.isEmpty ? "Stop watching" : "Watch for \(q(String(what.prefix(50))))"
        case .closeAllTabs(let app): return "Close all the tabs" + (app.map { " in \($0)" } ?? "")
        case .figjam(let action, let args):
            switch action {
            case "tool": return "Use the \(args.first ?? "tool")"
            case "shape": return "Add a \((args.first ?? "shape").lowercased())" + (args.count > 1 ? " saying \(q(args[1]))" : "")
            case "text": return args.isEmpty ? "Add text" : "Add text \(q(args[0]))"
            case "section": return "Add a section" + (args.first.map { " called \(q($0))" } ?? "")
            case "table": return "Add a table"
            case "connect": return "Connect \(q(args.first ?? "")) to \(q(args.last ?? ""))"
            case "stamp": return "\(args.first ?? "") stamp" + (args.count > 1 ? " on \(q(args[1]))" : "")
            case "comment": return "Comment \(q(args.first ?? ""))" + (args.count > 1 ? " on \(q(args[1]))" : "")
            default: return "FigJam: \(action)"
            }
        case .figmaNew(let kind): return "New " + ["figjam": "FigJam board", "slides": "Slides deck", "design": "Figma design file"][kind, default: kind]
        case .playSong(let song): return song.isEmpty ? "Play the first song" : "Play \(q(song)) on Spotify"
        case .hovered(let a): return ["close": "Close what I\u{2019}m pointing at", "open": "Open what I\u{2019}m pointing at",
                                      "copy": "Copy what I\u{2019}m pointing at", "select": "Select what I\u{2019}m pointing at"][a] ?? a
        case .share(let what):
            switch what {
            case "stop": return "Stop sharing"
            case "screen": return "Share my screen"
            case "window": return "Share this window"
            default: return "Share \(what.capitalized)"
            }
        case .focusWindow(let app, let left): return "Bring the \(left ? "left" : "right") \(app ?? "window") to the front"
        case .calc(let keys, let shown):
            if keys == "\u{1b}" { return "Clear the calculator" }
            return shown.isEmpty ? "Calculator: \(keys)" : shown
        case .system(let s):
            let names = ["dark": "Dark mode", "light": "Light mode", "toggledark": "Switch appearance", "lock": "Lock screen",
                         "screenshot": "Screenshot", "screenshotarea": "Screenshot of an area", "screenshotwindow": "Screenshot of a window",
                         "sleepdisplay": "Display off"]
            if s.hasPrefix("settings:") { return "Open \(s.dropFirst(9)) settings" }
            return names[s] ?? s
        }
    }
}

/// One control from the target app's Accessibility tree, flattened.
public struct Element: Sendable, Equatable {
    public enum Kind: String, Sendable {
        case button, field, link, tab, menu, check, row, text, image, other
        public var actionable: Bool {
            switch self {
            case .button, .field, .link, .tab, .menu, .check, .row: return true
            default: return false
            }
        }
    }

    public let id: Int
    public let role: String
    public let subrole: String
    public let label: String
    public let value: String
    public let placeholder: String
    public let frame: CGRect        // global screen points, top-left origin
    public let enabled: Bool
    public let focused: Bool
    public let kind: Kind
    public let isSearch: Bool
    public let isSecure: Bool
    // Normalized once at snapshot time so grounding stays in microseconds.
    public let normLabel: String
    public let normPlaceholder: String
    public let normValue: String
    public let labelTokens: [String]

    public init(id: Int, role: String, subrole: String = "", label: String, value: String = "",
                placeholder: String = "", frame: CGRect, enabled: Bool = true, focused: Bool = false) {
        self.id = id
        self.role = role
        self.subrole = subrole
        self.label = label
        self.value = value
        self.placeholder = placeholder
        self.frame = frame
        self.enabled = enabled
        self.focused = focused
        let kind = Element.kind(role: role, subrole: subrole)
        self.kind = kind
        self.isSecure = role == "AXSecureTextField" || subrole == "AXSecureTextField"
        self.normLabel = Norm.text(label)
        self.normPlaceholder = Norm.text(placeholder)
        self.normValue = kind == .field ? "" : Norm.text(String(value.prefix(80)))
        self.labelTokens = normLabel.split(separator: " ").map(String.init)
        self.isSearch = kind == .field && (subrole == "AXSearchField"
            || normPlaceholder.contains("search") || normLabel.contains("search"))
        let nl = Norm.text(label)
        self.isAccessory = ["more options", "more actions", "options for", "actions for", "menu for", "show more", "more for", "settings for", "open menu for"]
            .contains { nl.hasPrefix($0) }
        self.label8 = Padded(normLabel)
        self.placeholder8 = Padded(normPlaceholder)
        self.value8 = Padded(normValue)
        if kind != .field || isSecure { searchScore = 0 }
        else if subrole == "AXSearchField" { searchScore = 1.0 }
        else if isSearch { searchScore = 0.95 }
        else if normPlaceholder.contains("find") || normLabel.contains("find") || normLabel.contains("filter") { searchScore = 0.8 }
        else { searchScore = 0 }
    }

    // Byte forms for the fast grounding pass (memmem over " label ").
    public let label8: Padded
    public let placeholder8: Padded
    public let value8: Padded
    public let searchScore: Double
    /// "More options for X", "Actions for X": a menu button next to the thing itself.
    public let isAccessory: Bool

    public var center: CGPoint { CGPoint(x: frame.midX, y: frame.midY) }

    public static func kind(role: String, subrole: String) -> Kind {
        switch role {
        case "AXButton", "AXMenuButton", "AXPopUpButton", "AXDisclosureTriangle", "AXIncrementor", "AXColorWell", "AXDockItem":
            return subrole == "AXTabButton" ? .tab : .button
        case "AXTextField", "AXTextArea", "AXComboBox", "AXSecureTextField", "AXSearchField":
            return .field
        case "AXLink": return .link
        case "AXTab": return .tab
        case "AXRadioButton": return subrole == "AXTabButton" ? .tab : .check
        case "AXCheckBox", "AXSwitch", "AXToggle": return .check
        case "AXMenuItem", "AXMenuBarItem": return .menu
        case "AXRow", "AXCell", "AXOutlineRow": return .row
        case "AXStaticText", "AXHeading": return .text
        case "AXImage": return .image
        default: return .other
        }
    }
}
