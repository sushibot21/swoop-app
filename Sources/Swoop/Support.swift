import AppKit
import Security
import SwoopCore

// MARK: - Config

/// Settings, stored at ~/Library/Application Support/Swoop/config.json.
final class Config {
    var model = "claude-opus-5-5"     // "none" = instant commands only
    var effort = "low"
    var mode: Mode = .background
    var screenshots = "auto"          // auto | always | never
    var baseURL = "https://api.anthropic.com"
    var overlayInScreenshots = true   // screen recordings and screen shares show everything Swoop draws (chip, island, cursor, marks)
    var talk = "off"                  // speak Swoop's replies: "off", "voice" (when you spoke to it) or "always"
    var pace = "fast"                 // action speed: "fast" (no pauses), "balanced", "deliberate" (pauses so people can follow)
    var vision = "groq-first"         // looking at the screen: "groq-first" (Qwen on Groq when it has room, Gemma between) or "local"
    var localVision = "gemma4:e4b"    // the Gemma on this Mac that looks: "gemma4:e4b" (lighter, faster) or "gemma4:26b"
    var keepVision = true             // keep that Gemma loaded while Swoop listens ("Connecting" until it is)
    var showInDock = true             // a Dock icon while Swoop runs (click: listen on or off)
    var onboarded = false             // the onboarding screens were shown (they open once, on the first launch)
    var debugLog = false              // Console ' Diagnostics: a detailed log for testing (~/Library/Logs/Swoop/debug.log)
    var callListening = "everything"  // on a call: "everything" (the caller's voice is told apart and ignored) or "name" (only "Swoop, …")
    var transcriber = "apple"         // "apple": on this Mac, acts while you talk; "groq": Whisper on Groq, more accurate
    var island = true                 // the status island at the top centre of the screen
    var actLikeAPerson = true         // open apps through Spotlight and click visible controls, so each step can be followed
    var handsFreeOn = false           // hands-free was on when Swoop last ran: it comes back on after a restart
    var islandOnHover = true          // the island stays behind the notch and shows status only while the cursor is on it
    var statusChip = true             // the character + "Listening/Working" + stop under the notch while Swoop is active
    var chipAnchor = "center"         // where that chip sits: left, center or right of the top edge
    var islandIdle = false            // keep a small Swoop mark beside the notch at rest (off: hidden behind the notch until hovered)
    var sounds = true                 // a soft sound when hands-free listening starts and stops
    var allowAgents = true            // let MCP clients (Claude Code, Codex, Cursor) drive Swoop
    var confirmLevel: Risk.Level = .money   // ask only for money and permanent deletes
    var holdToTalk = false            // off: holding Option is common in design apps (measure, duplicate)
    var dailyTokenLimit = 0           // 0 = no cap on model tokens per day
    /// Apps Swoop never reads or acts in. Password managers by default.
    var blockedApps: [String] = ["com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop",
                                 "com.apple.keychainaccess", "com.lastpass.LastPass", "com.dashlane.dashlanephonefinal",
                                 "com.apple.Passwords"]

    static let models: [(id: String, title: String)] = [
        ("claude-opus-5-5", "Claude Opus 5.5"),
        ("claude-sonnet-5-5", "Claude Sonnet 5.5"),
        ("claude-haiku-5-5", "Claude Haiku 5.5"),
        ("none", "No model (instant commands only)"),
    ]

    static var dir: URL {
        let d = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Swoop")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    static var file: URL { dir.appendingPathComponent("config.json") }

    static func load() -> Config {
        let c = Config()
        guard let data = try? Data(contentsOf: file),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return c.applyingEnvironment() }
        if let v = o["model"] as? String { c.model = v }
        if let v = o["effort"] as? String { c.effort = v }
        if let v = o["mode"] as? String, let m = Mode(rawValue: v) { c.mode = m }
        if let v = o["screenshots"] as? String { c.screenshots = v }
        if let v = o["baseURL"] as? String, v.hasPrefix("https://") || v.hasPrefix("http://127.0.0.1") { c.baseURL = v }
        // Saved as "visibleInRecordings" since Dec 30: visible by default. The older key (hidden by default) is not read.
        if let v = o["visibleInRecordings"] as? Bool { c.overlayInScreenshots = v }
        if let v = o["talk"] as? String, ["voice", "always", "off"].contains(v) { c.talk = v }
        else if let v = o["speakReplies"] as? Bool, v { c.talk = "always" }
        if let v = o["transcriber"] as? String, ["apple", "groq"].contains(v) { c.transcriber = v }
        if let v = o["pace"] as? String, ["fast", "balanced", "deliberate"].contains(v) { c.pace = v }
        if let v = o["vision"] as? String, ["groq-first", "local"].contains(v) { c.vision = v }
        if let v = o["localVision"] as? String, !v.isEmpty { c.localVision = v }
        if let v = o["keepVision"] as? Bool { c.keepVision = v }
        if let v = o["showInDock"] as? Bool { c.showInDock = v }
        if let v = o["onboarded"] as? Bool { c.onboarded = v }
        if let v = o["debugLog"] as? Bool { c.debugLog = v }
        if let v = o["callListening"] as? String { c.callListening = v }
        if let v = o["island"] as? Bool { c.island = v }
        if let v = o["islandIdle"] as? Bool { c.islandIdle = v }
        if let v = o["islandOnHover"] as? Bool { c.islandOnHover = v }
        if let v = o["statusChip"] as? Bool { c.statusChip = v }
        if let v = o["chipAnchor"] as? String, ["left", "center", "right"].contains(v) { c.chipAnchor = v }
        if let v = o["handsFreeOn"] as? Bool { c.handsFreeOn = v }
        if let v = o["actLikeAPerson"] as? Bool { c.actLikeAPerson = v }
        if let v = o["sounds"] as? Bool { c.sounds = v }
        if let v = o["allowAgents"] as? Bool { c.allowAgents = v }
        if let v = o["confirmLevel"] as? String, let l = Risk.Level(rawValue: v) { c.confirmLevel = l }
        if let v = o["holdToTalk"] as? Bool { c.holdToTalk = v }
        if let v = o["dailyTokenLimit"] as? Int { c.dailyTokenLimit = max(0, v) }
        if let v = o["blockedApps"] as? [String] { c.blockedApps = v }
        return c.applyingEnvironment()
    }

    /// Test overrides: SWOOP_BASE_URL (https, or a local mock on 127.0.0.1), SWOOP_SCREENSHOTS, SWOOP_MODEL.
    private func applyingEnvironment() -> Config {
        let env = ProcessInfo.processInfo.environment
        if let v = env["SWOOP_BASE_URL"], v.hasPrefix("https://") || v.hasPrefix("http://127.0.0.1") { baseURL = v }
        if let v = env["SWOOP_SCREENSHOTS"], ["auto", "always", "never"].contains(v) { screenshots = v }
        if let v = env["SWOOP_MODEL"], !v.isEmpty { model = v }
        return self
    }

    func save() {
        let o: [String: Any] = ["model": model, "effort": effort, "mode": mode.rawValue, "screenshots": screenshots,
                                "baseURL": baseURL, "visibleInRecordings": overlayInScreenshots, "pace": pace, "vision": vision, "localVision": localVision, "keepVision": keepVision, "showInDock": showInDock, "onboarded": onboarded, "debugLog": debugLog, "callListening": callListening, "talk": talk, "transcriber": transcriber, "island": island,
                                "islandIdle": islandIdle, "islandOnHover": islandOnHover, "statusChip": statusChip, "chipAnchor": chipAnchor, "handsFreeOn": handsFreeOn, "actLikeAPerson": actLikeAPerson, "sounds": sounds, "allowAgents": allowAgents, "confirmLevel": confirmLevel.rawValue, "holdToTalk": holdToTalk,
                                "dailyTokenLimit": dailyTokenLimit, "blockedApps": blockedApps]
        if let data = try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: Config.file, options: .atomic)
        }
    }
}

// MARK: - Keychain

/// API keys: the private key file (KeyFile) first; the Keychain only to move a key saved by an older Swoop. Never in logs.
enum Keychain {
    static let service = "Swoop Anthropic API key"
    static let nvidiaService = "Swoop NVIDIA API key"
    static let account = "default"

    /// Whether a key is stored, without reading it: no Keychain password prompt.
    static func has(_ service: String = service) -> Bool {
        if KeyFile.get(service) != nil { return true }
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnAttributes as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        return SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess
    }

    /// Each key is read from the Keychain once per launch, so macOS asks at most once (and never again after
    /// "Always Allow").
    nonisolated(unsafe) private static var cache: [String: String] = [:]
    private static let cacheLock = NSLock()

    /// Only what was already read this launch: never asks the Keychain (no password prompt).
    static func cached(_ service: String) -> String? { cacheLock.withLock { cache[service] } }

    static func read(_ service: String = service) -> String? {
        if let c = cacheLock.withLock({ cache[service] }) { return c }
        if let k = KeyFile.get(service) {
            cacheLock.withLock { cache[service] = k }
            return k
        }
        // An older Swoop kept it in the Keychain: read it there one last time (at most one prompt) and move it to the file.
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        let s = String(data: d, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let s, !s.isEmpty else { return nil }
        cacheLock.withLock { cache[service] = s }
        KeyFile.set(service, s)
        return s
    }

    /// Saved to the private key file (the user's choice: no Keychain prompts after updates).
    @discardableResult static func save(_ key: String, _ service: String = service) -> Bool {
        cacheLock.withLock { cache[service] = key }
        return KeyFile.set(service, key)
    }

    static func delete(_ service: String = service) {
        cacheLock.withLock { cache[service] = nil }
        KeyFile.set(service, nil)
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account]
        SecItemDelete(q as CFDictionary)
    }

    /// Environment first (when launched from a terminal), then the Keychain.
    static var apiKey: String? {
        if let k = ProcessInfo.processInfo.environment["ANTHROPIC_API_KEY"], !k.isEmpty { return k }
        return read()
    }

    /// NVIDIA's hosted models (build.nvidia.com): environment first, then the Keychain.
    static var nvidiaKey: String? {
        if let k = ProcessInfo.processInfo.environment["NVIDIA_API_KEY"], !k.isEmpty { return k }
        return read(nvidiaService)
    }

    static var hasNvidiaKey: Bool {
        if let k = ProcessInfo.processInfo.environment["NVIDIA_API_KEY"], !k.isEmpty { return true }
        return has(nvidiaService)
    }

    /// Groq (console.groq.com), for Whisper transcription: environment first, then the Keychain.
    static let groqService = "Swoop Groq API key"
    static var groqKey: String? {
        if let k = ProcessInfo.processInfo.environment["GROQ_API_KEY"], !k.isEmpty { return k }
        return read(groqService)
    }
    static var hasGroqKey: Bool {
        if let k = ProcessInfo.processInfo.environment["GROQ_API_KEY"], !k.isEmpty { return true }
        return has(groqService)
    }
}

/// API keys in a file only this user account can read (0600), excluded from backups:
/// ~/Library/Application Support/Swoop/keys.json. Chosen over the Keychain because the Keychain asks for the Mac
/// password again after every update of a self-built app. Never logged, printed or committed.
enum KeyFile {
    static var url: URL { Config.dir.appendingPathComponent("keys.json") }
    private static let lock = NSLock()

    private static func load() -> [String: String] {
        guard let d = try? Data(contentsOf: url), let o = try? JSONSerialization.jsonObject(with: d) as? [String: String] else { return [:] }
        return o
    }

    static func get(_ service: String) -> String? {
        lock.withLock { load()[service].flatMap { $0.isEmpty ? nil : $0 } }
    }

    /// nil removes the key. The file is created owner-only before anything is written into it, and written in place,
    /// so it is never readable by others, not even for a moment.
    @discardableResult static func set(_ service: String, _ value: String?) -> Bool {
        lock.withLock {
            var m = load()
            m[service] = value
            guard let data = try? JSONSerialization.data(withJSONObject: m, options: [.sortedKeys]) else { return false }
            let fm = FileManager.default
            if !fm.fileExists(atPath: url.path) {
                guard fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { return false }
            }
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            guard let h = try? FileHandle(forWritingTo: url) else { return false }
            defer { try? h.close() }
            do {
                try h.truncate(atOffset: 0)
                try h.write(contentsOf: data)
            } catch { return false }
            var u = url
            var rv = URLResourceValues()
            rv.isExcludedFromBackup = true
            try? u.setResourceValues(rv)
            return true
        }
    }
}

// MARK: - Run log

/// One JSON line per request with every timing mark: ~/Library/Logs/Swoop/runs.jsonl
enum RunLog {
    static var file: URL {
        let d = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Swoop")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d.appendingPathComponent("runs.jsonl")
    }
    private static let queue = DispatchQueue(label: "swoop.log", qos: .utility)

    static func write(_ entry: [String: Any]) {
        queue.async {
            var e = entry
            e["at"] = ISO8601DateFormatter().string(from: Date())
            guard var data = try? JSONSerialization.data(withJSONObject: e, options: [.sortedKeys]) else { return }
            DebugLog.note("run", String(decoding: data, as: UTF8.self))
            LiveLog.shared.run(data)
            data.append(0x0A)
            if let h = try? FileHandle(forWritingTo: file) {
                h.seekToEndOfFile(); h.write(data); try? h.close()
            } else {
                try? data.write(to: file)
            }
        }
    }
}

// MARK: - App index

/// Installed and running apps by name, scanned once at launch.
final class AppIndex {
    static let shared = AppIndex()
    private var matcher = AppMatcher()
    private var urls: [String: URL] = [:]   // display name -> bundle URL
    private let lock = NSLock()

    func refresh() {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        var found: [(String, URL)] = []
        for dir in ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
                    home + "/Applications", "/System/Library/CoreServices/Applications"] {
            guard let items = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for item in items where item.hasSuffix(".app") {
                let path = dir + "/" + item
                let display = fm.displayName(atPath: path).replacingOccurrences(of: ".app", with: "")
                found.append((display, URL(fileURLWithPath: path)))
                let plain = String(item.dropLast(4))
                if plain != display { found.append((plain, URL(fileURLWithPath: path))) }
            }
        }
        found.append(("Finder", URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")))
        lock.lock()
        for (n, u) in found where urls[n] == nil { urls[n] = u; matcher.add(n) }
        lock.unlock()
    }

    func resolve(_ name: String) -> String? {
        lock.lock()
        // Running apps first: they include apps outside the scanned folders.
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            if let n = app.localizedName, urls[n] == nil, let u = app.bundleURL { urls[n] = u; matcher.add(n) }
        }
        let hit = matcher.resolve(name)
        lock.unlock()
        return hit
    }

    func url(for name: String) -> URL? {
        let display = resolve(name) ?? name
        lock.lock(); defer { lock.unlock() }
        return urls[display]
    }

    var runningNames: [String] {
        NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap(\.localizedName)
    }
}

// MARK: - Usage

/// Model token use per day, so a task never quietly eats a week of budget.
enum Usage {
    private static let lock = NSLock()
    static var file: URL { Config.dir.appendingPathComponent("usage.json") }
    static var todayKey: String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f.string(from: Date())
    }

    static func add(input: Int, cached: Int, output: Int) {
        lock.lock(); defer { lock.unlock() }
        var all = (try? JSONSerialization.jsonObject(with: Data(contentsOf: file))) as? [String: [String: Int]] ?? [:]
        var d = all[todayKey] ?? [:]
        d["requests", default: 0] += 1
        d["input", default: 0] += input
        d["cached", default: 0] += cached
        d["output", default: 0] += output
        all[todayKey] = d
        if let data = try? JSONSerialization.data(withJSONObject: all, options: [.sortedKeys]) { try? data.write(to: file, options: .atomic) }
    }

    static func today() -> (requests: Int, tokens: Int) {
        lock.lock(); defer { lock.unlock() }
        let all = (try? JSONSerialization.jsonObject(with: Data(contentsOf: file))) as? [String: [String: Int]] ?? [:]
        let d = all[todayKey] ?? [:]
        return (d["requests"] ?? 0, (d["input"] ?? 0) + (d["cached"] ?? 0) + (d["output"] ?? 0))
    }

    static func short(_ n: Int) -> String { n >= 1000 ? String(format: "%.1fk", Double(n) / 1000) : "\(n)" }
}

// MARK: - Speech out

import AVFoundation

/// Optional spoken replies, on this Mac. Stops the moment you talk or press Esc twice.
/// Swoop's voice. Sentences queue behind each other and never block what Swoop is doing, so it can talk while it
/// clicks and draws. Captions follow word by word. Uses the best English voice this Mac has (Premium, then Enhanced).
final class Speaker: NSObject, AVSpeechSynthesizerDelegate {
    static let shared = Speaker()
    static let ended = Notification.Name("SwoopSpeechEnded")
    private let synth = AVSpeechSynthesizer()
    private let lock = NSLock()
    private var queued = 0
    private var lastEnded = Date.distantPast
    /// Caption: the sentence and how many characters have been spoken. (nil, 0) when speech ends.
    var onCaption: ((String?, Int) -> Void)?

    override init() {
        super.init()
        synth.delegate = self
    }

    static let voice: AVSpeechSynthesisVoice? = {
        let all = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("en") }
        let local = Locale.current.identifier.replacingOccurrences(of: "_", with: "-")
        func rank(_ v: AVSpeechSynthesisVoice) -> Int {
            var r = 0
            switch v.quality {
            case .premium: r += 300
            case .enhanced: r += 200
            default: r += 0
            }
            if v.language == local { r += 30 } else if v.language == "en-US" || v.language == "en-GB" { r += 20 }
            if v.voiceTraits.contains(.isNoveltyVoice) { r -= 500 }
            return r
        }
        return all.max { rank($0) < rank($1) } ?? AVSpeechSynthesisVoice(language: "en-US")
    }()

    /// Queue a sentence. `interrupt` drops whatever is being said first.
    func say(_ text: String, interrupt: Bool = false) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        if interrupt { stop() }
        let u = AVSpeechUtterance(string: t)
        u.voice = Speaker.voice
        u.rate = 0.52
        u.pitchMultiplier = 1.0
        u.postUtteranceDelay = 0.05
        lock.withLock { queued += 1 }
        synth.speak(u)
    }

    func stop() {
        lock.withLock { queued = 0 }
        synth.stopSpeaking(at: .immediate)
    }

    var isSpeaking: Bool { synth.isSpeaking || lock.withLock { queued > 0 } }

    /// Speaking now or within the last moment: the microphone may still be hearing Swoop's own voice.
    var recentlySpoke: Bool { isSpeaking || Date().timeIntervalSince(lock.withLock { lastEnded }) < 0.6 }

    /// Out loud through the Mac's speakers (or a TV), where the microphone hears it, rather than headphones.
    var echoRisk: Bool { Mic.outputIsSpeaker() }

    func speechSynthesizer(_ s: AVSpeechSynthesizer, didStart u: AVSpeechUtterance) {
        onCaption?(u.speechString, 0)
    }

    func speechSynthesizer(_ s: AVSpeechSynthesizer, willSpeakRangeOfSpeechString r: NSRange, utterance u: AVSpeechUtterance) {
        let n = (u.speechString as NSString).substring(to: min(r.location + r.length, (u.speechString as NSString).length)).count
        onCaption?(u.speechString, n)
    }

    func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) { finished(u) }
    func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) { finished(u) }

    private func finished(_ u: AVSpeechUtterance) {
        let left: Int = lock.withLock { queued = max(0, queued - 1); lastEnded = Date(); return queued }
        if left == 0 {
            onCaption?(u.speechString, u.speechString.count)
            onCaption?(nil, 0)
            NotificationCenter.default.post(name: Speaker.ended, object: nil)
        }
    }
}
