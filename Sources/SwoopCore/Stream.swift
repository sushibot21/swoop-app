import Foundation

/// Events from the Messages API server-sent-event stream that the planner cares about.
public enum StreamEvent: Equatable, Sendable {
    case textDelta(String)
    case stop(String)          // message_delta stop_reason
    case outputTokens(Int)
    case messageStop
    case error(String)
    case usage(input: Int, cacheRead: Int, output: Int)
    case ignored
}

public enum SSE {
    /// Decode one `data: {...}` line (with or without the prefix). Non-data lines return nil.
    public static func decode(_ line: String) -> StreamEvent? {
        guard line.hasPrefix("data:") else { return nil }
        let json = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = obj["type"] as? String else { return .ignored }
        switch type {
        case "content_block_delta":
            if let d = obj["delta"] as? [String: Any], d["type"] as? String == "text_delta", let t = d["text"] as? String {
                return .textDelta(t)
            }
            return .ignored
        case "message_start":
            if let m = obj["message"] as? [String: Any], let u = m["usage"] as? [String: Any] {
                return .usage(input: u["input_tokens"] as? Int ?? 0, cacheRead: u["cache_read_input_tokens"] as? Int ?? 0, output: 0)
            }
            return .ignored
        case "message_delta":
            if let d = obj["delta"] as? [String: Any], let r = d["stop_reason"] as? String, r == "refusal" { return .stop(r) }
            if let u = obj["usage"] as? [String: Any], let n = u["output_tokens"] as? Int { return .outputTokens(n) }
            if let d = obj["delta"] as? [String: Any], let r = d["stop_reason"] as? String { return .stop(r) }
            return .ignored
        case "message_stop":
            return .messageStop
        case "error":
            let e = obj["error"] as? [String: Any]
            return .error((e?["message"] as? String) ?? "stream error")
        default:
            return .ignored
        }
    }
}

/// Collects streamed text and hands back each complete line as soon as its newline arrives.
public struct LineBuffer {
    var buf = ""
    public init() {}

    public mutating func feed(_ s: String) -> [String] {
        buf += s
        var lines: [String] = []
        while let nl = buf.firstIndex(of: "\n") {
            let line = String(buf[..<nl])
            buf = String(buf[buf.index(after: nl)...])
            if !line.trimmingCharacters(in: .whitespaces).isEmpty { lines.append(line) }
        }
        return lines
    }

    public mutating func flush() -> String? {
        let rest = buf.trimmingCharacters(in: .whitespacesAndNewlines)
        buf = ""
        return rest.isEmpty ? nil : rest
    }
}

/// Monotonic timing for the latency budget, in milliseconds from a start instant.
public final class Timeline {
    public let start: UInt64
    public private(set) var marks: [(name: String, ms: Double)] = []
    private let lock = NSLock()

    public init(start: UInt64 = Timeline.now()) { self.start = start }

    public static func now() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }
    public static func ms(_ a: UInt64, _ b: UInt64) -> Double { Double(Int64(b) - Int64(a)) / 1_000_000 }

    @discardableResult
    public func mark(_ name: String) -> Double {
        let ms = Timeline.ms(start, Timeline.now())
        lock.lock(); marks.append((name, ms)); lock.unlock()
        return ms
    }

    public func value(_ name: String) -> Double? {
        lock.lock(); defer { lock.unlock() }
        return marks.first { $0.name == name }?.ms
    }

    public var dictionary: [String: Double] {
        lock.lock(); defer { lock.unlock() }
        var d: [String: Double] = [:]
        for m in marks { d[m.name] = (m.ms * 1000).rounded() / 1000 }
        return d
    }

    public var table: String {
        lock.lock(); defer { lock.unlock() }
        return marks.map { String(format: "%-14@ %9.3f ms", $0.name as NSString, $0.ms) }.joined(separator: "\n")
    }
}
