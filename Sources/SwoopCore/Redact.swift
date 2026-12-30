import Foundation

/// Blanks anything that looks like an API key or token before text leaves the Mac in an exported log.
/// Swoop never writes keys to its logs; this is the safety net.
public enum Redact {
    private static let patterns: [NSRegularExpression] = [
        "gsk_[A-Za-z0-9]{12,}",                 // Groq
        "nvapi-[A-Za-z0-9_\\-]{12,}",           // NVIDIA
        "sk-ant-[A-Za-z0-9_\\-]{12,}",          // Anthropic
        "sk-(proj-)?[A-Za-z0-9_\\-]{20,}",      // OpenAI style
        "gh[pousr]_[A-Za-z0-9]{20,}",           // GitHub tokens
        "(?i)(bearer|authorization:)\\s+[A-Za-z0-9._\\-]{16,}",
        "(?i)(\"?(api[_-]?key|token|secret)\"?\\s*[:=]\\s*\"?)[A-Za-z0-9._\\-]{12,}",
    ].compactMap { try? NSRegularExpression(pattern: $0) }

    public static func secrets(_ text: String) -> String {
        var out = text
        for p in patterns {
            let range = NSRange(out.startIndex..., in: out)
            // Keep a field name ("api_key": …) when the pattern captured one, blank only the value.
            out = p.numberOfCaptureGroups >= 2
                ? p.stringByReplacingMatches(in: out, range: range, withTemplate: "$1[key removed]")
                : p.stringByReplacingMatches(in: out, range: range, withTemplate: "[key removed]")
        }
        return out
    }
}
