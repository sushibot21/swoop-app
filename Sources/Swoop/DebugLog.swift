import AppKit
import AVFoundation
import Speech
import SwoopCore

/// The detailed log for testing (Console › Diagnostics › Record detailed logs): what Swoop heard, what it decided,
/// what it did, how long each took, and every message it showed. Local only, at ~/Library/Logs/Swoop/debug.log,
/// rolled over at 5 MB. Keys never go in; exports are blanked again anyway (Redact).
enum DebugLog {
    nonisolated(unsafe) static var enabled = false
    private static let queue = DispatchQueue(label: "swoop.debuglog", qos: .utility)
    private static let stamp: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm:ss.SSS"; return f }()
    nonisolated(unsafe) private static var lastHeard = ""

    static var folder: URL { RunLog.file.deletingLastPathComponent() }
    static var file: URL { folder.appendingPathComponent("debug.log") }

    /// One line: time, area, text.
    static func note(_ area: String, _ text: String) {
        guard enabled else { return }
        let line = "\(stamp.string(from: Date())) [\(area)] \(Redact.secrets(text))\n"
        queue.async {
            let url = file
            if let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue, size > 5_000_000 {
                let old = folder.appendingPathComponent("debug.1.log")
                try? FileManager.default.removeItem(at: old)
                try? FileManager.default.moveItem(at: url, to: old)
            }
            let data = Data(line.utf8)
            if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(data); try? h.close() }
            else { try? data.write(to: url) }
        }
    }

    /// What hands-free heard, only when it changed (partials repeat a lot).
    static func heard(_ text: String) {
        guard enabled, text != lastHeard else { return }
        lastHeard = text
        note("hear", text)
    }

    /// Turns detailed logging on or off, with a header that says what is running.
    static func set(_ on: Bool, app: AppDelegate) {
        if on { enabled = true; note("start", "Detailed logging on. " + LogExport.summary(app: app).replacingOccurrences(of: "\n", with: " | ")) }
        else { note("stop", "Detailed logging off"); enabled = false }
    }

    static var sizeText: String {
        let n = ((try? FileManager.default.attributesOfItem(atPath: file.path)[.size]) as? NSNumber)?.doubleValue ?? 0
        return n == 0 ? "empty" : n < 1_000_000 ? String(format: "%.0f KB", n / 1000) : String(format: "%.1f MB", n / 1_000_000)
    }

    static func clear() {
        queue.async {
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.removeItem(at: folder.appendingPathComponent("debug.1.log"))
        }
    }
}

/// One zip on the Desktop to send when something goes wrong: the detailed log, recent runs, crash reports and a
/// summary of this Mac and Swoop's setup. Everything is passed through `Redact` first; a screenshot only on request.
enum LogExport {
    static func summary(app: AppDelegate) -> String {
        let c = app.config
        var model = [UInt8](repeating: 0, count: 64), len = 64
        sysctlbyname("hw.model", &model, &len, nil, 0)
        let mac = String(decoding: model.prefix(while: { $0 != 0 }), as: UTF8.self)
        let ram = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824
        func yes(_ b: Bool) -> String { b ? "yes" : "no" }
        return """
        Swoop \(Updater.commit) built \(Updater.built)
        macOS \(ProcessInfo.processInfo.operatingSystemVersionString), \(mac), \(String(format: "%.0f", ram)) GB
        Screens \(NSScreen.screens.map { "\(Int($0.frame.width))x\(Int($0.frame.height))" }.joined(separator: ", "))
        Listening \(yes(app.isListening)), mode \(c.mode.rawValue), model \(c.model), hearing \(c.transcriber), looking \(c.vision) / \(c.localVision)
        Permissions: accessibility \(yes(AX.trusted(prompt: false))), microphone \(yes(AVCaptureDevice.authorizationStatus(for: .audio) == .authorized)), \
        speech \(yes(SFSpeechRecognizer.authorizationStatus() == .authorized)), screen \(yes(CGPreflightScreenCaptureAccess()))
        Keys saved: groq \(yes(Keychain.has(Keychain.groqService))), nvidia \(yes(Keychain.has(Keychain.nvidiaService))), anthropic \(yes(Keychain.has()))
        Ollama models: \(Planner.ollamaModels().joined(separator: ", "))
        """
    }

    /// Builds the zip and returns where it is (main thread).
    static func export(app: AppDelegate, screenshot: Bool) -> URL? {
        let fm = FileManager.default
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd-HHmm"
        let name = "Swoop-logs-\(f.string(from: Date()))"
        let work = fm.temporaryDirectory.appendingPathComponent(name)
        try? fm.removeItem(at: work)
        try? fm.createDirectory(at: work, withIntermediateDirectories: true)
        func put(_ text: String, _ file: String) {
            try? Redact.secrets(text).write(to: work.appendingPathComponent(file), atomically: true, encoding: .utf8)
        }
        let logs = DebugLog.folder
        put(summary(app: app) + "\n\nSettings:\n" + ((try? String(contentsOf: logs.deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Application Support/Swoop/config.json"), encoding: .utf8)) ?? "(none)"), "about-this-mac.txt")
        for file in ["debug.1.log", "debug.log", "selftest.txt", "board-read.txt", "update-check.txt", "handsfree-sim.txt"] {
            if let t = try? String(contentsOf: logs.appendingPathComponent(file), encoding: .utf8) { put(t, file) }
        }
        // The last 500 requests, with their timings and steps.
        if let t = try? String(contentsOf: RunLog.file, encoding: .utf8) {
            put(t.split(separator: "\n", omittingEmptySubsequences: true).suffix(500).joined(separator: "\n"), "runs.jsonl")
        }
        // Crash reports from macOS, newest five.
        let reports = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports")
        let crashes = ((try? fm.contentsOfDirectory(at: reports, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("Swoop") }
            .sorted { ($0.lastPathComponent) > ($1.lastPathComponent) }
            .prefix(5)
        for c in crashes { if let t = try? String(contentsOf: c, encoding: .utf8) { put(t, "crash-" + c.lastPathComponent) } }
        if screenshot, fm.fileExists(atPath: logs.appendingPathComponent("last-look.jpg").path) {
            try? fm.copyItem(at: logs.appendingPathComponent("last-look.jpg"), to: work.appendingPathComponent("last-look.jpg"))
        }
        let desktop = fm.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")
        let zip = desktop.appendingPathComponent(name + ".zip")
        try? fm.removeItem(at: zip)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = ["-c", "-k", "--keepParent", work.path, zip.path]
        do { try p.run() } catch { return nil }
        p.waitUntilExit()
        try? fm.removeItem(at: work)
        DebugLog.note("export", "Logs exported to \(zip.lastPathComponent)")
        return p.terminationStatus == 0 ? zip : nil
    }
}
