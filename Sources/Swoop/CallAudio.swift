import AppKit
import ScreenCaptureKit
import CoreMedia

/// On a call, the other person's voice comes out of the meeting app. This listens to that app's sound only (no
/// pictures are kept, nothing is recorded) and keeps a level for every 50 ms, so hands-free can tell a phrase the
/// caller said (it came out of the speakers and into the mic) from one you said. Needs Screen Recording; while it
/// runs, macOS shows its recording indicator.
final class CallAudio: NSObject, SCStreamOutput, SCStreamDelegate {
    static let shared = CallAudio()

    private var stream: SCStream?
    private var watching: String?
    private var starting = false
    private let lock = NSLock()
    private var levels: [(t: TimeInterval, rms: Float)] = []
    private let queue = DispatchQueue(label: "swoop.callaudio", qos: .userInitiated)
    /// Louder than this in the meeting app's output: somebody on the call is talking.
    static let talking: Float = 0.008

    var running: Bool { lock.withLock { stream != nil } }
    var sampleCount: Int { lock.withLock { levels.count } }

    /// Starts listening to the first of these apps that is running (names as macOS shows them), if not already.
    func watch(_ appNames: [String]) {
        guard CGPreflightScreenCaptureAccess(), !appNames.isEmpty else { return }
        let busy = lock.withLock { starting || (stream != nil && appNames.contains(watching ?? "")) }
        guard !busy else { return }
        lock.withLock { starting = true }
        Task {
            defer { self.lock.withLock { self.starting = false } }
            guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false),
                  let display = content.displays.first,
                  let app = content.applications.first(where: { appNames.contains($0.applicationName) }) else { return }
            await self.stopNow()
            let filter = SCContentFilter(display: display, including: [app], exceptingWindows: [])
            let cfg = SCStreamConfiguration()
            cfg.capturesAudio = true
            cfg.excludesCurrentProcessAudio = true
            cfg.sampleRate = 16_000
            cfg.channelCount = 1
            cfg.width = 2; cfg.height = 2                                   // pictures are not wanted: as small and rare as possible
            cfg.minimumFrameInterval = CMTime(value: 1, timescale: 1)
            cfg.queueDepth = 3
            let s = SCStream(filter: filter, configuration: cfg, delegate: self)
            do {
                try s.addStreamOutput(self, type: .audio, sampleHandlerQueue: self.queue)
                try await s.startCapture()
                self.lock.withLock { self.stream = s; self.watching = app.applicationName; self.levels.removeAll() }
                DebugLog.note("call", "listening to \(app.applicationName)\u{2019}s sound to tell the caller\u{2019}s voice from yours")
            } catch {
                DebugLog.note("call", "could not listen to \(app.applicationName): \(error.localizedDescription)")
            }
        }
    }

    func stop() { Task { await stopNow() } }

    private func stopNow() async {
        let s: SCStream? = lock.withLock { let s = stream; stream = nil; watching = nil; return s }
        try? await s?.stopCapture()
    }

    /// The share (0...1) of the last `seconds` in which someone on the call was talking.
    func callerShare(last seconds: TimeInterval) -> Double {
        let since = ProcessInfo.processInfo.systemUptime - seconds
        let recent = lock.withLock { levels.filter { $0.t >= since } }
        guard !recent.isEmpty else { return 0 }
        return Double(recent.filter { $0.rms > CallAudio.talking }.count) / Double(recent.count)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sb.isValid else { return }
        var sum: Float = 0, n = 0
        try? sb.withAudioBufferList { list, _ in
            for buf in list {
                guard let p = buf.mData?.assumingMemoryBound(to: Float.self) else { continue }
                let count = Int(buf.mDataByteSize) / MemoryLayout<Float>.size
                for i in 0..<count { sum += p[i] * p[i] }
                n += count
            }
        }
        guard n > 0 else { return }
        let rms = (sum / Float(n)).squareRoot()
        let now = ProcessInfo.processInfo.systemUptime
        lock.withLock {
            levels.append((now, rms))
            if let first = levels.first, now - first.t > 30 { levels.removeAll { now - $0.t > 30 } }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        lock.withLock { if self.stream === stream { self.stream = nil; watching = nil } }
    }
}
