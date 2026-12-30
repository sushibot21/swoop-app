import Foundation
import AVFoundation

/// Whisper on Groq (whisper-large-v3-turbo): more accurate than the Mac's own recognizer for accents, names and
/// mixed languages, and fast (a few hundred milliseconds), but it hears whole phrases, not words as they come.
/// Used only when chosen under Speech recognition and a Groq key is saved. The audio of what you said is sent to
/// api.groq.com; nothing else is.
enum Groq {
    static let endpoint = URL(string: "https://api.groq.com/openai/v1/audio/transcriptions")!
    static let model = "whisper-large-v3-turbo"
    /// Whisper's habit on silence or noise: these alone are never a request.
    static let hallucinations: Set<String> = ["thank you", "thanks for watching", "thank you for watching", "you", "bye", "thanks",
                                              "please subscribe", "subtitles by the amara org community", "so", "okay", "uh", "um"]

    /// Text for 16 kHz mono 16-bit PCM, or nil (no key, too short or quiet, slow, or failed). Never logs audio or text.
    static func transcribe(_ pcm: Data, prompt: String, timeout: Double = 3.0) async -> String? {
        guard pcm.count >= 16000 * 2 * 3 / 10, loud(pcm), let key = Keychain.groqKey else { return nil }
        let boundary = "swoop-\(UUID().uuidString)"
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".data(using: .utf8)!)
        }
        field("model", model)
        field("response_format", "json")
        field("temperature", "0")
        field("language", "en")
        if !prompt.isEmpty { field("prompt", String(prompt.prefix(700))) }
        body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"speech.wav\"\r\nContent-Type: audio/wav\r\n\r\n".data(using: .utf8)!)
        body.append(wav(pcm))
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        var req = URLRequest(url: endpoint, timeoutInterval: timeout)
        req.httpMethod = "POST"
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let t0 = Date()
        do {
            let (data, resp) = try await URLSession.shared.upload(for: req, from: body)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            lastStatus = "\(code) in \(Int(Date().timeIntervalSince(t0) * 1000)) ms"
            guard code == 200, let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let text = o["text"] as? String else { return nil }
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = t.lowercased().trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespaces))
            if t.isEmpty || hallucinations.contains(key) { return nil }
            return t
        } catch {
            lastStatus = "failed: \((error as NSError).code) after \(Int(Date().timeIntervalSince(t0) * 1000)) ms"
            return nil
        }
    }

    /// For the status line: how the last request went (code and time only).
    nonisolated(unsafe) static var lastStatus = "not used yet"

    /// Enough sound to be speech, so silence is never sent.
    static func loud(_ pcm: Data) -> Bool {
        pcm.withUnsafeBytes { raw -> Bool in
            let s = raw.bindMemory(to: Int16.self)
            guard s.count > 0 else { return false }
            var peak: Int32 = 0
            var i = 0
            while i < s.count { peak = max(peak, abs(Int32(s[i]))); i += 8 }
            return peak > 900
        }
    }

    static func wav(_ pcm: Data) -> Data {
        var d = Data()
        func u32(_ v: UInt32) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 4)) }
        func u16(_ v: UInt16) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 2)) }
        d.append("RIFF".data(using: .ascii)!); u32(UInt32(36 + pcm.count)); d.append("WAVE".data(using: .ascii)!)
        d.append("fmt ".data(using: .ascii)!); u32(16); u16(1); u16(1); u32(16000); u32(32000); u16(2); u16(16)
        d.append("data".data(using: .ascii)!); u32(UInt32(pcm.count))
        d.append(pcm)
        return d
    }
}
