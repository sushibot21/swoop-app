import AppKit
import AVFoundation
import SwoopCore

/// Swoop's few sounds: soft system sounds at a low volume, never chimes.
/// Listening stops with "Bottle" and starts with the same sound played backwards (`SoundShape.reversed`).
enum Sounds {
    enum Kind { case start, stop, notice }

    static let volume: Float = 0.18
    nonisolated(unsafe) private static var opening: NSSound?

    /// Builds the opening sound once at launch, off the main thread, so the first double-tap plays it at once.
    static func prepare() {
        DispatchQueue.global(qos: .utility).async {
            guard let url = makeOpening() else { return }
            DispatchQueue.main.async { opening = NSSound(contentsOf: url, byReference: false) }
        }
    }

    static func play(_ kind: Kind) {
        let s: NSSound?
        switch kind {
        case .start: s = opening ?? NSSound(named: "Pop")   // Pop only until the opening sound is ready
        case .stop: s = NSSound(named: "Bottle")
        case .notice: s = NSSound(named: "Pop")
        }
        guard let s else { return }
        s.stop()
        s.volume = volume
        s.play()
    }

    /// Bottle, tail trimmed, reversed and eased at both ends, written to ~/Library/Caches/Swoop/opening.caf.
    private static func makeOpening() -> URL? {
        let src = URL(fileURLWithPath: "/System/Library/Sounds/Bottle.aiff")
        guard let f = try? AVAudioFile(forReading: src),
              let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)),
              (try? f.read(into: buf)) != nil, let data = buf.floatChannelData else { return nil }
        let n = Int(buf.frameLength), chs = Int(f.processingFormat.channelCount)
        let channels = (0..<chs).map { Array(UnsafeBufferPointer(start: data[$0], count: n)) }
        let shaped = SoundShape.reversed(channels, sampleRate: f.processingFormat.sampleRate)
        let m = shaped.first?.count ?? 0
        guard m > 0, let out = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(m)),
              let od = out.floatChannelData else { return nil }
        out.frameLength = AVAudioFrameCount(m)
        for c in 0..<chs { shaped[c].withUnsafeBufferPointer { od[c].update(from: $0.baseAddress!, count: m) } }
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Swoop", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("opening.caf")
        try? FileManager.default.removeItem(at: url)
        do {
            let w = try AVAudioFile(forWriting: url, settings: f.processingFormat.settings,
                                    commonFormat: .pcmFormatFloat32, interleaved: false)
            try w.write(from: out)
        } catch { return nil }
        return url
    }
}
