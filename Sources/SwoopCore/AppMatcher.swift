import Foundation

/// Fuzzy app-name resolution: "chrome" -> Google Chrome, "settings" -> System Settings, "safary" -> Safari.
public struct AppMatcher: Sendable {
    /// normalized name -> display name
    public private(set) var names: [String: String] = [:]

    public static let aliases: [String: String] = [
        "settings": "System Settings", "system preferences": "System Settings", "preferences": "System Settings",
        "chrome": "Google Chrome", "vscode": "Visual Studio Code", "vs code": "Visual Studio Code",
        "email": "Mail", "e mail": "Mail", "imessage": "Messages", "texts": "Messages",
        "word": "Microsoft Word", "excel": "Microsoft Excel", "powerpoint": "Microsoft PowerPoint",
        "outlook": "Microsoft Outlook", "teams": "Microsoft Teams", "team": "Microsoft Teams", "ms teams": "Microsoft Teams",
        "microsoft team": "Microsoft Teams", "edge": "Microsoft Edge",
        "cloud": "Claude", "claud": "Claude", "clod": "Claude", "cloud app": "Claude", "claude ai": "Claude", "files": "Finder", "facetime": "FaceTime",
        "app store": "App Store", "calculator": "Calculator", "activity monitor": "Activity Monitor",
    ]

    public init(names: [String] = []) {
        for n in names { add(n) }
    }

    public mutating func add(_ display: String) {
        let k = Norm.text(display)
        if !k.isEmpty, names[k] == nil { names[k] = display }
    }

    public func resolve(_ raw: String) -> String? {
        var q = Norm.text(raw)
        for sfx in [" app", " application", " window"] where q.hasSuffix(sfx) { q = String(q.dropLast(sfx.count)) }
        guard !q.isEmpty, q.count <= 40 else { return nil }
        if let hit = names[q] { return hit }
        if let alias = AppMatcher.aliases[q], let hit = names[Norm.text(alias)] { return hit }
        for prefix in ["microsoft ", "google ", "adobe "] { if let hit = names[prefix + q] { return hit } }
        if q.count >= 4 {
            // "visual studio" -> Visual Studio Code; prefer the shortest name that starts with the query.
            if let k = names.keys.filter({ $0.hasPrefix(q + " ") }).min(by: { $0.count < $1.count }) { return names[k] }
            // Speech slips: "safary", "figmah".
            var best: (String, Double)?
            for k in names.keys where abs(k.count - q.count) <= 2 {
                let s = Norm.similarity(q, k)
                if s >= 0.8, s > (best?.1 ?? 0) { best = (k, s) }
            }
            if let b = best { return names[b.0] }
        }
        return nil
    }
}


/// Well-known sites by name, for "youtube on the right" in a browser.
public enum Sites {
    static let known: [String: String] = [
        "youtube": "https://www.youtube.com", "you tube": "https://www.youtube.com", "spotify": "https://open.spotify.com",
        "gmail": "https://mail.google.com", "google": "https://www.google.com", "github": "https://github.com", "figma": "https://www.figma.com",
        "netflix": "https://www.netflix.com", "linkedin": "https://www.linkedin.com", "twitter": "https://x.com", "x": "https://x.com",
        "reddit": "https://www.reddit.com", "chatgpt": "https://chatgpt.com", "claude": "https://claude.ai", "notion": "https://www.notion.so",
        "google maps": "https://maps.google.com", "maps": "https://maps.google.com", "amazon": "https://www.amazon.com",
        "instagram": "https://www.instagram.com", "facebook": "https://www.facebook.com", "whatsapp": "https://web.whatsapp.com",
        "outlook web": "https://outlook.office.com", "google docs": "https://docs.google.com", "google drive": "https://drive.google.com",
        "groq": "https://console.groq.com/keys", "groq console": "https://console.groq.com/keys", "groq api": "https://console.groq.com/keys",
        "nvidia build": "https://build.nvidia.com", "wikipedia": "https://www.wikipedia.org", "dribbble": "https://dribbble.com", "behance": "https://www.behance.net",
        "pinterest": "https://www.pinterest.com", "medium": "https://medium.com", "hacker news": "https://news.ycombinator.com",
    ]
    static let browsers = ["edge", "chrome", "safari", "firefox", "arc", "brave", "opera", "vivaldi", "orion", "zen", "dia", "comet", "chromium"]

    public static func url(_ name: String) -> String? {
        let n = Norm.text(name)
        if let u = known[n] { return u }
        return InstantParser.url(n)
    }

    public static func isBrowser(_ appName: String) -> Bool {
        let n = Norm.text(appName)
        return browsers.contains { n == $0 || n.hasSuffix(" " + $0) || n.hasPrefix($0 + " ") }
    }
}
