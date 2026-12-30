/// Turns a sound around: Swoop's closing sound played backwards opens it, swelling in where the close falls away.
public enum SoundShape {
    /// `channels` are the original samples, one array per channel. The quiet tail is cut first (reversed, it would be
    /// silence before you hear anything), then each channel is reversed, eased in over `fadeIn` seconds where the cut
    /// was and out over `fadeOut` seconds at the very end, so neither end clicks.
    /// `floor`: the tail starts where 10 ms windows stay below this share of the loudest window (0.02 is about -34 dB).
    public static func reversed(_ channels: [[Float]], sampleRate: Double, floor: Float = 0.02,
                                fadeIn: Double = 0.04, fadeOut: Double = 0.004) -> [[Float]] {
        guard let first = channels.first, !first.isEmpty, channels.allSatisfy({ $0.count == first.count }) else { return channels }
        let n = first.count
        let win = max(1, Int(sampleRate * 0.01))
        var rms: [Float] = []
        var i = 0
        while i < n {
            let end = min(n, i + win)
            var s: Float = 0
            for c in channels { for j in i..<end { s += c[j] * c[j] } }
            rms.append((s / Float((end - i) * channels.count)).squareRoot())
            i = end
        }
        guard let loud = rms.max(), loud > 0 else { return channels }
        let lastLoud = rms.lastIndex { $0 >= loud * floor } ?? (rms.count - 1)
        let keep = min(n, (lastLoud + 1) * win)
        let inN = min(keep, Int(sampleRate * fadeIn)), outN = min(keep, Int(sampleRate * fadeOut))
        return channels.map { c in
            var r = Array(c[0..<keep].reversed())
            for k in 0..<inN { let t = Float(k) / Float(inN); r[k] *= t * t }
            for k in 0..<outN { r[keep - 1 - k] *= Float(k) / Float(outN) }   // the last sample lands on zero
            return r
        }
    }
}
