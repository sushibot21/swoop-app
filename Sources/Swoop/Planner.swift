import Foundation
import AppKit
import SwoopCore

/// The model path: one streaming Messages API request per turn, each finished line handed off at once.
/// Each turn is a fresh single-message request (task + what was done + current element list),
/// which keeps requests small and time to first token low.
final class Planner {
    let config: Config
    private let session: URLSession
    private var lastWarm: UInt64 = 0

    init(config: Config) {
        self.config = config
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 30
        c.httpMaximumConnectionsPerHost = 4
        c.waitsForConnectivity = false
        session = URLSession(configuration: c)
    }

    static let ollamaBase = "http://127.0.0.1:11434"
    static let nvidiaBase = "https://integrate.api.nvidia.com/v1"
    static let groqBase = "https://api.groq.com/openai/v1"
    var isLocal: Bool { config.model.hasPrefix("ollama:") }
    var isNvidia: Bool { config.model.hasPrefix("nvidia:") }
    var isGroq: Bool { config.model.hasPrefix("groq:") }
    var groqModel: String { String(config.model.dropFirst("groq:".count)) }

    /// Groq's hosted language models (same key as Groq Whisper): large models at very high speed.
    static let groqModels: [(id: String, title: String)] = [
        ("groq:openai/gpt-oss-120b", "GPT-OSS 120B (Groq)"),
        ("groq:openai/gpt-oss-20b", "GPT-OSS 20B (Groq)"),
        ("groq:qwen/qwen3.8-27b", "Qwen 3.8 27B (Groq)"),
    ]
    /// Planning tries these in order on Groq (fast, no long reasoning first) and keeps the first that answers.
    nonisolated(unsafe) static var groqPlanner: String?
    static let groqPlannerOrder = ["openai/gpt-oss-120b", "llama-3.3-70b-versatile", "qwen/qwen3.8-27b", "qwen/qwen3-32b",
                                   "moonshotai/kimi-k2-instruct", "openai/gpt-oss-20b", "llama-3.1-8b-instant"]
    /// Model ids this Groq key can use (fetched once), and what happened to each planning attempt.
    nonisolated(unsafe) static var groqAvailable: [String]?
    nonisolated(unsafe) static var groqAttempts: [String] = []

    static func fetchGroqModels() async -> [String]? {
        guard let key = Keychain.groqKey else { return nil }
        var r = URLRequest(url: URL(string: groqBase + "/models")!)
        r.timeoutInterval = 4
        r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        guard let (data, resp) = try? await URLSession.shared.data(for: r), (resp as? HTTPURLResponse)?.statusCode == 200,
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let list = o["data"] as? [[String: Any]] else { return nil }
        let ids = list.compactMap { $0["id"] as? String }.sorted()
        groqAvailable = ids
        return ids
    }
    var localModel: String { String(config.model.dropFirst("ollama:".count)) }
    var nvidiaModel: String { String(config.model.dropFirst("nvidia:".count)) }
    var available: Bool {
        config.model != "none" && (isLocal || (isGroq ? Keychain.hasGroqKey : isNvidia ? Keychain.hasNvidiaKey : Keychain.apiKey != nil))
    }

    /// NVIDIA's hosted models worth trying for planning (fast, instruction-following, no vision needed).
    static let nvidiaModels: [(id: String, title: String)] = [
        ("nvidia:nvidia/nemotron-3.5-lightning-30b-a3b", "Nemotron 3.5 Lightning (NVIDIA API)"),
        ("nvidia:nvidia/nemotron-3.5-bolt-e4b", "Nemotron 3.5 Bolt (NVIDIA API)"),
        ("nvidia:google/gemma-3-12b-it", "Gemma 3 12B (NVIDIA API)"),
        ("nvidia:qwen/qwen4-35b-a3b", "Qwen4 35B-A3B (NVIDIA API)"),
        ("nvidia:z-ai/glm-5.3-flash", "GLM 5.3 Flash (NVIDIA API)"),
        ("nvidia:minimaxai/minimax-m3.1-flash", "MiniMax M3.1 Flash (NVIDIA API)"),
    ]

    /// When a hosted model is slow, rate limited or down, the turn runs on this Mac instead.
    var fallbackLocal: String? {
        let installed = Planner.ollamaModelsCached
        return ["gemma4:e4b", "gemma3:4b", "qwen3:14b"].first(where: installed.contains) ?? installed.first
    }
    nonisolated(unsafe) static var ollamaModelsCached: [String] = []
    private var lastLocalWarm: UInt64 = 0

    /// Installed Ollama models, or [] when Ollama is not running.
    static func ollamaModels() -> [String] {
        var r = URLRequest(url: URL(string: ollamaBase + "/api/tags")!)
        r.timeoutInterval = 1.5
        let done = DispatchSemaphore(value: 0)
        var names: [String] = []
        URLSession.shared.dataTask(with: r) { data, _, _ in
            if let data, let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let ms = o["models"] as? [[String: Any]] {
                names = ms.compactMap { $0["name"] as? String }
            }
            done.signal()
        }.resume()
        _ = done.wait(timeout: .now() + 2)
        return names
    }

    private func baseRequest(_ path: String, key: String) -> URLRequest {
        var r = URLRequest(url: URL(string: config.baseURL + path)!)
        r.setValue(key, forHTTPHeaderField: "x-api-key")
        r.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        r.setValue("application/json", forHTTPHeaderField: "content-type")
        return r
    }

    /// Open the TLS connection while the user is still talking, so the real request skips the handshake.
    func prewarm() {
        if isLocal {
            // Load the model into memory (and keep it there) while the user is still talking.
            let now = Timeline.now()
            guard Timeline.ms(lastLocalWarm, now) > 120_000 else { return }
            lastLocalWarm = now
            var r = URLRequest(url: URL(string: Planner.ollamaBase + "/api/generate")!)
            r.httpMethod = "POST"
            r.httpBody = try? JSONSerialization.data(withJSONObject: ["model": localModel, "keep_alive": "30m"])
            session.dataTask(with: r).resume()
            return
        }
        if isNvidia {
            // Open the TLS connection to NVIDIA while the user is talking; keep the local fallback loaded too.
            let now = Timeline.now()
            // Only once the key has been read for a real request: warming must never bring up a Keychain prompt.
            guard Timeline.ms(lastWarm, now) > 20_000,
                  let key = ProcessInfo.processInfo.environment["NVIDIA_API_KEY"] ?? Keychain.cached(Keychain.nvidiaService)
                    ?? KeyFile.get(Keychain.nvidiaService) else { return }
            lastWarm = now
            var r = URLRequest(url: URL(string: Planner.nvidiaBase + "/models")!)
            r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            session.dataTask(with: r).resume()
            if Planner.ollamaModelsCached.isEmpty { DispatchQueue.global(qos: .utility).async { Planner.ollamaModelsCached = Planner.ollamaModels() } }
            return
        }
        guard available, let key = Keychain.apiKey else { return }
        let now = Timeline.now()
        guard Timeline.ms(lastWarm, now) > 20_000 else { return }
        lastWarm = now
        var r = baseRequest("/v1/models?limit=1", key: key)
        r.httpMethod = "GET"
        session.dataTask(with: r).resume()
    }

    struct TurnResult {
        var via: String?              // set when the turn ran somewhere other than the chosen model
        var stopReason: String?
        var firstTokenMs: Double?
        var usage: (input: Int, cacheRead: Int)?
        var outputTokens = 0
    }

    enum PlannerError: LocalizedError {
        case noKey, http(Int, String), stream(String)
        var errorDescription: String? {
            switch self {
            case .noKey: return "No API key. Add one from the menu bar."
            case .http(let code, let msg): return code == 401 ? "API key rejected" : "API error \(code): \(msg)"
            case .stream(let msg): return msg
            }
        }
    }

    func body(text: String, image: Data?) -> [String: Any] {
        var content: [[String: Any]] = []
        if let image {
            content.append(["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": image.base64EncodedString()]])
        }
        content.append(["type": "text", "text": text])
        var b: [String: Any] = [
            "model": config.model,
            "max_tokens": 4096,
            "stream": true,
            "system": [["type": "text", "text": Prompt.system, "cache_control": ["type": "ephemeral"]]],
            "messages": [["role": "user", "content": content]],
            "output_config": ["effort": config.effort],
        ]
        if config.model.hasPrefix("claude-haiku") {
            // Haiku can skip thinking entirely at this effort: the fastest first token.
            b["thinking"] = ["type": "disabled"]
        } else {
            // Opus/Sonnet 5.5: a declined request is retried on a fallback model inside the same call.
            b["fallbacks"] = "default"
        }
        return b
    }

    /// Stream one turn. `onLine` runs for every complete command line, in order, as it arrives.
    /// Diagnostics only: the self-test replays fixed model turns (no network), and can change the test app
    /// after the window was read, to check that Swoop looks again.
    nonisolated(unsafe) static var script: [[String]]?
    nonisolated(unsafe) static var beforeLines: [Int: () async -> Void] = [:]
    nonisolated(unsafe) static var scriptTurn = 0

    func turn(text: String, image: Data?, cancelled: @escaping () -> Bool, onLine: (String) async -> Void) async throws -> TurnResult {
        if Planner.script != nil {
            let n = Planner.scriptTurn
            Planner.scriptTurn += 1
            if let hook = Planner.beforeLines[n] { await hook() }
            let lines = Planner.script!.isEmpty ? ["done"] : Planner.script!.removeFirst()
            for l in lines { await onLine(l) }
            return TurnResult(stopReason: "end_turn")
        }
        if isLocal, image == nil || Planner.visionModels.contains(localModel) {
            return try await localTurn(text: text, image: image, cancelled: cancelled, onLine: onLine)
        }
        // A turn with a screenshot goes to the local vision model: the cloud step models here read text only, and
        // the picture stays on this Mac.
        if let image, config.vision == "groq-first", !Planner.groqVisionGone, Date() >= Planner.groqVisionNextOK {
            switch await groqLook(system: Prompt.system, text: text, image: image, maxTokens: 300) {
            case .ok(let lines):
                Planner.groqVisionNextOK = Date().addingTimeInterval(20)
                for l in lines { await onLine(l) }
                var r = TurnResult(stopReason: "end_turn")
                r.via = "groq:\(Planner.groqVisionModel) (to see the screen)"
                return r
            case .limited(let wait): Planner.groqVisionNextOK = Date().addingTimeInterval(min(max(wait, 5), 120))
            case .gone: Planner.groqVisionGone = true
            case .failed: Planner.groqVisionNextOK = Date().addingTimeInterval(20)
            }
        }
        if image != nil, let vm = await Planner.visionModel() {
            var r = try await localTurn(text: text, image: image, cancelled: cancelled, onLine: onLine, model: vm)
            r.via = "ollama:\(vm) (to see the screen)"
            return r
        }
        if isLocal { return try await localTurn(text: text, image: nil, cancelled: cancelled, onLine: onLine) }
        if isNvidia { return try await nvidiaTurnWithFallback(text: text, image: image, cancelled: cancelled, onLine: onLine) }
        if isGroq {
            guard let key = Keychain.groqKey else { throw PlannerError.noKey }
            var delivered = false
            do {
                return try await compatTurn(base: Planner.groqBase, key: key, model: groqModel, provider: "Groq", system: Prompt.system,
                                            text: text, cancelled: cancelled, extra: Planner.groqExtra(groqModel)) { l in delivered = true; await onLine(l) }
            } catch {
                guard !delivered, !cancelled(), let local = fallbackLocal else { throw error }
                var r = try await localTurn(text: text, image: image, cancelled: cancelled, onLine: onLine, model: local)
                r.via = "ollama:\(local) (fallback: \(Planner.short(error)))"
                return r
            }
        }
        guard let key = Keychain.apiKey else { throw PlannerError.noKey }
        var r = baseRequest("/v1/messages", key: key)
        r.httpMethod = "POST"
        if !config.model.hasPrefix("claude-haiku") {
            r.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
        }
        r.httpBody = try JSONSerialization.data(withJSONObject: body(text: text, image: image))
        let t0 = Timeline.now()
        let (bytes, response) = try await session.bytes(for: r)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            var raw = ""
            for try await line in bytes.lines { raw += line; if raw.count > 2000 { break } }
            let msg = ((try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any]).flatMap { ($0["error"] as? [String: Any])?["message"] as? String } ?? raw
            throw PlannerError.http(http.statusCode, String(msg.prefix(200)))
        }
        var result = TurnResult()
        var buffer = LineBuffer()
        for try await line in bytes.lines {
            if cancelled() { break }
            guard let ev = SSE.decode(line) else { continue }
            switch ev {
            case .textDelta(let t):
                if result.firstTokenMs == nil { result.firstTokenMs = Timeline.ms(t0, Timeline.now()) }
                for l in buffer.feed(t) { await onLine(l) }
            case .stop(let reason):
                result.stopReason = reason
            case .usage(let input, let cacheRead, _):
                result.usage = (input, cacheRead)
            case .outputTokens(let n):
                result.outputTokens = n
            case .error(let msg):
                throw PlannerError.stream(msg)
            case .messageStop:
                if let rest = buffer.flush() { await onLine(rest) }
            case .ignored:
                break
            }
        }
        if let rest = buffer.flush() { await onLine(rest) }
        return result
    }

    // MARK: Ollama (on this Mac)

    func localTurn(text: String, image: Data?, cancelled: @escaping () -> Bool, onLine: (String) async -> Void,
                   allowThinkFlag: Bool = true, model: String? = nil, system: String = Prompt.system) async throws -> TurnResult {
        var user: [String: Any] = ["role": "user", "content": text]
        if let image { user["images"] = [image.base64EncodedString()] }
        var body: [String: Any] = [
            "model": model ?? localModel,
            "messages": [["role": "system", "content": system], user],
            "stream": true,
            "keep_alive": image == nil ? "30m" : (config.keepVision ? "60m" : "5m"),   // kept loaded while Swoop listens, when chosen
            "options": ["temperature": 0.1, "num_predict": 240, "num_ctx": image == nil ? 4096 : 8192],
        ]
        if allowThinkFlag { body["think"] = false }   // thinking models answer straight away
        var r = URLRequest(url: URL(string: Planner.ollamaBase + "/api/chat")!)
        r.httpMethod = "POST"
        r.timeoutInterval = 60
        r.setValue("application/json", forHTTPHeaderField: "content-type")
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        let t0 = Timeline.now()
        let (bytes, response) = try await session.bytes(for: r)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            var raw = ""
            for try await line in bytes.lines { raw += line; if raw.count > 1000 { break } }
            if allowThinkFlag && raw.lowercased().contains("think") {
                return try await localTurn(text: text, image: image, cancelled: cancelled, onLine: onLine, allowThinkFlag: false, model: model, system: system)
            }
            throw PlannerError.http(http.statusCode, "Ollama: " + String(raw.prefix(200)))
        }
        var result = TurnResult()
        var buffer = LineBuffer()
        var inThink = false
        func filtered(_ line: String) -> String? {
            // Skip anything a model writes inside <think>...</think>.
            var l = line
            if inThink {
                guard let end = l.range(of: "</think>") else { return nil }
                l = String(l[end.upperBound...]); inThink = false
            }
            if let start = l.range(of: "<think>") {
                if let end = l.range(of: "</think>", range: start.upperBound..<l.endIndex) {
                    l = String(l[..<start.lowerBound]) + String(l[end.upperBound...])
                } else { l = String(l[..<start.lowerBound]); inThink = true }
            }
            l = l.replacingOccurrences(of: "```", with: "")
            return l.trimmingCharacters(in: .whitespaces).isEmpty ? nil : l
        }
        for try await line in bytes.lines {
            if cancelled() { break }
            guard let o = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { continue }
            if let err = o["error"] as? String { throw PlannerError.stream("Ollama: " + err) }
            if let m = o["message"] as? [String: Any], let c = m["content"] as? String, !c.isEmpty {
                if result.firstTokenMs == nil { result.firstTokenMs = Timeline.ms(t0, Timeline.now()) }
                for l in buffer.feed(c) { if let f = filtered(l) { await onLine(f) } }
            }
            if o["done"] as? Bool == true {
                result.usage = (o["prompt_eval_count"] as? Int ?? 0, 0)
                result.outputTokens = o["eval_count"] as? Int ?? 0
                result.stopReason = o["done_reason"] as? String
                break
            }
        }
        if let rest = buffer.flush(), let f = filtered(rest) { await onLine(f) }
        return result
    }

    // MARK: NVIDIA (hosted, chat-completions API)

    /// One turn on NVIDIA's API. If it fails before any command arrived (rate limit, error, no answer within a few
    /// seconds), the same turn runs on the local model instead, so a slow or busy API never leaves you waiting.
    private func nvidiaTurnWithFallback(text: String, image: Data?, cancelled: @escaping () -> Bool, onLine: (String) async -> Void) async throws -> TurnResult {
        var delivered = false
        do {
            return try await nvidiaTurn(text: text, cancelled: cancelled) { l in delivered = true; await onLine(l) }
        } catch {
            guard !delivered, !cancelled(), let local = fallbackLocal else { throw error }
            var r = try await localTurn(text: text, image: image, cancelled: cancelled, onLine: onLine, model: local)
            r.via = "ollama:\(local) (fallback: \(Planner.short(error)))"
            return r
        }
    }

    static func short(_ e: Error) -> String {
        if let p = e as? PlannerError, case .http(let code, _) = p { return code == 429 ? "rate limited" : "HTTP \(code)" }
        if (e as NSError).code == NSURLErrorTimedOut { return "no answer in time" }
        return String(e.localizedDescription.prefix(60))
    }

    func nvidiaTurn(text: String, cancelled: @escaping () -> Bool, noThinking: Bool = true, onLine: (String) async -> Void) async throws -> TurnResult {
        guard let key = Keychain.nvidiaKey else { throw PlannerError.noKey }
        // Reasoning models answer straight away (the flag name varies by model family).
        let extra: [String: Any] = noThinking ? ["chat_template_kwargs": ["enable_thinking": false, "thinking": false]] : [:]
        return try await compatTurn(base: Planner.nvidiaBase, key: key, model: nvidiaModel, provider: "NVIDIA", system: Prompt.system,
                                    text: text, cancelled: cancelled, extra: extra, onLine: onLine)
    }

    /// Groq request options that keep reasoning models quick and their reasoning out of the answer.
    static func groqExtra(_ model: String) -> [String: Any] {
        if model.contains("gpt-oss") { return ["reasoning_effort": "low"] }
        if model.contains("qwen3") { return ["reasoning_format": "hidden"] }
        return [:]
    }

    /// One streaming turn on a chat-completions API (NVIDIA, Groq). Text only: screenshots stay on this Mac.
    /// An option the model rejects (400) is dropped and the request sent once more.
    func compatTurn(base: String, key: String, model: String, provider: String, system: String, text: String, maxTokens: Int = 300,
                    cancelled: @escaping () -> Bool, extra: [String: Any] = [:], onLine: (String) async -> Void) async throws -> TurnResult {
        var r = URLRequest(url: URL(string: base + "/chat/completions")!)
        r.httpMethod = "POST"
        r.timeoutInterval = 6   // silent this long: give up and let the local model answer
        r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "content-type")
        r.setValue("text/event-stream", forHTTPHeaderField: "accept")
        var body: [String: Any] = [
            "model": model,
            "messages": [["role": "system", "content": system], ["role": "user", "content": text]],
            "stream": true,
            "temperature": 0.1,
            "max_tokens": maxTokens,
            "stream_options": ["include_usage": true],
        ]
        for (k, v) in extra { body[k] = v }
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        let t0 = Timeline.now()
        let (bytes, response) = try await session.bytes(for: r)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            var raw = ""
            for try await line in bytes.lines { raw += line; if raw.count > 1000 { break } }
            if !extra.isEmpty, http.statusCode == 400 {
                return try await compatTurn(base: base, key: key, model: model, provider: provider, system: system, text: text,
                                            maxTokens: maxTokens, cancelled: cancelled, extra: [:], onLine: onLine)
            }
            throw PlannerError.http(http.statusCode, "\(provider): " + String(raw.prefix(200)))
        }
        var result = TurnResult()
        var buffer = LineBuffer()
        var think = ThinkFilter()
        for try await line in bytes.lines {
            if cancelled() { break }
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" { break }
            guard let o = (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? [String: Any] else { continue }
            if let u = o["usage"] as? [String: Any] {
                result.usage = (u["prompt_tokens"] as? Int ?? 0, 0)
                result.outputTokens = u["completion_tokens"] as? Int ?? 0
            }
            guard let choice = (o["choices"] as? [[String: Any]])?.first else { continue }
            if let fr = choice["finish_reason"] as? String { result.stopReason = fr }
            if let d = choice["delta"] as? [String: Any], let c = d["content"] as? String, !c.isEmpty {
                if result.firstTokenMs == nil { result.firstTokenMs = Timeline.ms(t0, Timeline.now()) }
                for l in buffer.feed(c) { if let f = think.filter(l) { await onLine(f) } }
            }
        }
        if let rest = buffer.flush(), let f = think.filter(rest) { await onLine(f) }
        return result
    }

    // MARK: Planning

    /// Split a request into ordered small steps. Groq when a Groq key is saved (fast, large models), else the chosen
    /// model's provider. nil when no planner answers in time; the request then runs as before.
    func plan(_ turnText: String) async -> (steps: [String], via: String)? {
        var lines: [String] = []
        func collect(_ l: String) async { lines.append(l) }
        if let key = Keychain.groqKey {
            if Planner.groqAvailable == nil { _ = await Planner.fetchGroqModels() }
            var order = Planner.groqPlanner.map { [$0] } ?? Planner.groqPlannerOrder
            if let have = Planner.groqAvailable, Planner.groqPlanner == nil { order = order.filter(have.contains) }
            for m in order {
                lines = []
                let t0 = Date()
                defer { Planner.groqAttempts.append("\(m): \(lines.isEmpty ? "no answer" : "ok") in \(Int(Date().timeIntervalSince(t0) * 1000)) ms"); if Planner.groqAttempts.count > 10 { Planner.groqAttempts.removeFirst() } }
                do {
                    _ = try await compatTurn(base: Planner.groqBase, key: key, model: m, provider: "Groq", system: Plan.system, text: turnText,
                                             maxTokens: 400, cancelled: { false }, extra: Planner.groqExtra(m), onLine: collect)
                    let steps = Plan.steps(lines)
                    if !steps.isEmpty { Planner.groqPlanner = m; return (steps, "groq:" + m) }
                } catch {
                    if let p = error as? PlannerError, case .http(let code, _) = p, code == 404 || code == 400 { continue }   // not on this account
                    break
                }
            }
        }
        if isNvidia, let key = Keychain.nvidiaKey {
            lines = []
            if (try? await compatTurn(base: Planner.nvidiaBase, key: key, model: nvidiaModel, provider: "NVIDIA", system: Plan.system, text: turnText,
                                      maxTokens: 400, cancelled: { false },
                                      extra: ["chat_template_kwargs": ["enable_thinking": false, "thinking": false]], onLine: collect)) != nil {
                let steps = Plan.steps(lines)
                if !steps.isEmpty { return (steps, config.model) }
            }
        }
        return nil
    }
}

extension Planner {
    /// Local models that can see, best first. Gemma 4 26B follows the reply format and picks the right mark (tested on a
    /// Figma canvas: 2 of 3 right, E4B 1 of 3 cleanly); warm it answers in 0.5-2 s. E4B is the lighter fallback.
    static let visionModels = ["gemma4:26b", "gemma4:e4b", "gemma3:12b", "gemma3:4b", "qwen2.5vl:7b", "llava:7b"]
    nonisolated(unsafe) static var visionResolved: String??

    /// The installed local vision model, or nil (Ollama not running or none installed). Checked once per launch.
    static func visionModel() async -> String? {
        if let v = visionResolved { return v }
        var r = URLRequest(url: URL(string: ollamaBase + "/api/tags")!)
        r.timeoutInterval = 1.5
        guard let (data, _) = try? await URLSession.shared.data(for: r),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = obj["models"] as? [[String: Any]] else { return nil }   // not cached: Ollama may start later
        let names = Set(models.compactMap { $0["name"] as? String })
        let chosen = Config.load().localVision
        let pick = names.contains(chosen) ? chosen : visionModels.first(where: names.contains)
        visionResolved = .some(pick)
        return pick
    }

    /// Answer a question with a screenshot (local vision model, Answer.system). Lines, or nil.
    func visionAnswer(_ turnText: String, image: Data) async -> (lines: [String], via: String)? {
        await look(system: Answer.system, text: turnText, image: image)
    }
}

extension Planner {
    /// Answer a question about the screen (Answer.system): Groq first (fast, large), else the NVIDIA step model.
    /// Returns the model's lines, or nil when nobody answered.
    func answer(_ turnText: String) async -> (lines: [String], via: String)? {
        await quick(system: Answer.system, text: turnText, maxTokens: 300)
    }

    /// One short text-only turn on the fastest large model there is (Groq, else NVIDIA): answers and checks.
    func quick(system: String, text turnText: String, maxTokens: Int) async -> (lines: [String], via: String)? {
        var lines: [String] = []
        func collect(_ l: String) async { lines.append(l) }
        if let key = Keychain.groqKey {
            if Planner.groqAvailable == nil { _ = await Planner.fetchGroqModels() }
            var order = Planner.groqPlanner.map { [$0] } ?? Planner.groqPlannerOrder
            if let have = Planner.groqAvailable, Planner.groqPlanner == nil { order = order.filter(have.contains) }
            for m in order {
                lines = []
                do {
                    _ = try await compatTurn(base: Planner.groqBase, key: key, model: m, provider: "Groq", system: system, text: turnText,
                                             maxTokens: maxTokens, cancelled: { false }, extra: Planner.groqExtra(m), onLine: collect)
                    if !lines.isEmpty { return (lines, "groq:" + m) }
                } catch {
                    if let p = error as? PlannerError, case .http(let code, _) = p, code == 404 || code == 400 { continue }
                    break
                }
            }
        }
        if isNvidia, let key = Keychain.nvidiaKey {
            lines = []
            if (try? await compatTurn(base: Planner.nvidiaBase, key: key, model: nvidiaModel, provider: "NVIDIA", system: system, text: turnText,
                                      maxTokens: maxTokens, cancelled: { false },
                                      extra: ["chat_template_kwargs": ["enable_thinking": false, "thinking": false]], onLine: collect)) != nil,
               !lines.isEmpty {
                return (lines, config.model)
            }
        }
        return nil
    }
}

/// Drops anything a model writes inside <think>...</think>, and code fences.
struct ThinkFilter {
    private var inThink = false
    mutating func filter(_ line: String) -> String? {
        var l = line
        if inThink {
            guard let end = l.range(of: "</think>") else { return nil }
            l = String(l[end.upperBound...]); inThink = false
        }
        if let start = l.range(of: "<think>") {
            if let end = l.range(of: "</think>", range: start.upperBound..<l.endIndex) {
                l = String(l[..<start.lowerBound]) + String(l[end.upperBound...])
            } else { l = String(l[..<start.lowerBound]); inThink = true }
        }
        l = l.replacingOccurrences(of: "```", with: "")
        return l.trimmingCharacters(in: .whitespaces).isEmpty ? nil : l
    }
}

// MARK: Looking at the screen: Qwen on Groq when its free allowance has room, Gemma on this Mac in between

extension Planner {
    static let groqVisionModel = "qwen/qwen3.8-27b"
    nonisolated(unsafe) static var groqVisionNextOK = Date.distantPast   // Groq's free tier: about one look every 20 s
    nonisolated(unsafe) static var groqVisionGone = false                // not on this account (any more)
    nonisolated(unsafe) static var lastLookVia = ""

    enum GroqLook { case ok([String]), limited(Double), gone, failed }

    /// One look on Groq's Qwen (the picture leaves the Mac). Never waits on a limit: says how long to stay away instead.
    func groqLook(system: String, text: String, image: Data, maxTokens: Int) async -> GroqLook {
        guard let key = Keychain.groqKey else { return .gone }
        var r = URLRequest(url: URL(string: Planner.groqBase + "/chat/completions")!)
        r.httpMethod = "POST"
        r.timeoutInterval = 12
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        var body: [String: Any] = ["model": Planner.groqVisionModel, "temperature": 0.1, "max_tokens": maxTokens, "stream": false,
                                   "messages": [["role": "system", "content": system],
                                                ["role": "user", "content": [["type": "text", "text": text],
                                                                             ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + image.base64EncodedString()]]]]]]
        for (k, v) in Planner.groqExtra(Planner.groqVisionModel) { body[k] = v }
        r.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, resp) = try? await session.data(for: r) else { return .failed }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let msg = ((obj?["error"] as? [String: Any])?["message"] as? String) ?? ""
        if code == 429 || msg.lowercased().contains("rate limit") {
            let wait = msg.range(of: #"in ([0-9.]+)s"#, options: .regularExpression).flatMap { Double(msg[$0].dropFirst(3).dropLast()) } ?? 20
            return .limited(wait)
        }
        if code == 404 || msg.contains("does not exist") || msg.contains("must be a string") { return .gone }
        guard code == 200, let content = ((obj?["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any])?["content"] as? String else { return .failed }
        var filter = ThinkFilter()
        let lines = content.split(separator: "\n").compactMap { filter.filter(String($0)) }
        return lines.isEmpty ? .failed : .ok(lines)
    }

    /// A look at the screen: Qwen on Groq first when chosen and its allowance has room, otherwise the local Gemma, at once.
    func look(system: String, text: String, image: Data, maxTokens: Int = 240) async -> (lines: [String], via: String)? {
        if config.vision == "groq-first", !Planner.groqVisionGone, Date() >= Planner.groqVisionNextOK {
            switch await groqLook(system: system, text: text, image: image, maxTokens: maxTokens) {
            case .ok(let lines):
                Planner.groqVisionNextOK = Date().addingTimeInterval(20)
                Planner.lastLookVia = "groq:" + Planner.groqVisionModel
                return (lines, "groq:" + Planner.groqVisionModel + " (looked)")
            case .limited(let wait): Planner.groqVisionNextOK = Date().addingTimeInterval(min(max(wait, 5), 120))
            case .gone: Planner.groqVisionGone = true
            case .failed: Planner.groqVisionNextOK = Date().addingTimeInterval(20)
            }
        }
        guard let vm = await Planner.visionModel() else { return nil }
        var lines: [String] = []
        do {
            _ = try await localTurn(text: text, image: image, cancelled: { false }, onLine: { lines.append($0) }, model: vm, system: system)
        } catch { return nil }
        Planner.lastLookVia = "ollama:" + vm
        return lines.isEmpty ? nil : (lines, "ollama:" + vm + " (looked)")
    }

    /// Ollama answering on this Mac.
    static func ollamaUp() async -> Bool {
        var r = URLRequest(url: URL(string: ollamaBase + "/api/tags")!)
        r.timeoutInterval = 1
        return (try? await URLSession.shared.data(for: r)) != nil
    }

    static var ollamaInstalled: Bool { FileManager.default.fileExists(atPath: "/Applications/Ollama.app") }

    /// Starts Ollama quietly (the app, in the background) when it is installed but not running; true once it answers.
    static func ensureOllama() async -> Bool {
        if await ollamaUp() { return true }
        let app = URL(fileURLWithPath: "/Applications/Ollama.app")
        guard FileManager.default.fileExists(atPath: app.path) else { return false }
        let c = NSWorkspace.OpenConfiguration(); c.activates = false; c.hides = true
        _ = try? await NSWorkspace.shared.openApplication(at: app, configuration: c)
        for _ in 0..<40 where !(await ollamaUp()) { try? await Task.sleep(nanoseconds: 250_000_000) }
        return await ollamaUp()
    }

    /// Ollama running and the chosen Gemma loaded and kept loaded (while Swoop listens). True when it answers.
    static func warmVision(keep: Bool) async -> Bool {
        guard await ensureOllama() else { return false }
        visionResolved = nil
        guard let vm = await visionModel() else { return false }
        var r = URLRequest(url: URL(string: ollamaBase + "/api/generate")!)
        r.httpMethod = "POST"
        r.timeoutInterval = 60
        r.httpBody = try? JSONSerialization.data(withJSONObject: ["model": vm, "prompt": "", "keep_alive": keep ? "60m" : "5m"])
        return (try? await URLSession.shared.data(for: r)) != nil
    }

    /// Lets the local Gemma go (frees its memory) when Swoop stops listening.
    static func releaseVision() {
        Task.detached {
            guard let vm = await visionModel() else { return }
            var r = URLRequest(url: URL(string: ollamaBase + "/api/generate")!)
            r.httpMethod = "POST"
            r.httpBody = try? JSONSerialization.data(withJSONObject: ["model": vm, "keep_alive": 0])
            _ = try? await URLSession.shared.data(for: r)
        }
    }
}
