import CoreGraphics

/// YouTube's results for a channel's name put its newest uploads in a shelf headed "Latest from <channel>". For "their
/// latest video" Skydive plays the first video in that shelf; so does Swoop. Without a shelf, the channel's Videos tab
/// (uploads newest first) is the fallback.
public enum Shelf {
    /// The request asks for the newest one ("play their latest video", "the most recent upload").
    public static func wantsLatest(_ request: String) -> Bool {
        let w = Set(Norm.text(request).split(separator: " ").map(String.init))
        return !w.isDisjoint(with: ["latest", "newest", "recent", "lastest"])
    }

    /// The "Latest from …" heading (a channel's uploads, not its Shorts); the one naming `channel` when there are several.
    public static func heading(in elements: [Element], channel: String? = nil) -> Element? {
        let hs = elements.filter { $0.kind == .text && $0.normLabel.hasPrefix("latest from ") && !$0.normLabel.contains("short") }
        if let ch = channel.map(Norm.text), !ch.isEmpty, let named = hs.first(where: { $0.normLabel.contains(ch) }) { return named }
        return hs.sorted { $0.frame.minY < $1.frame.minY }.first
    }

    /// The shelf's videos in reading order. `box` is the heading's section on the page when it could be read; without
    /// it, the videos just under the heading, in its column.
    public static func videos(_ videos: [Element], heading h: Element, box: CGRect?) -> [Element] {
        let inShelf = videos.filter { v in
            guard v.frame.midY > h.frame.minY else { return false }
            if let box { return box.contains(CGPoint(x: v.frame.midX, y: v.frame.midY)) }
            return v.frame.minY < h.frame.maxY + 480 && v.frame.maxX > h.frame.minX - 40 && v.frame.minX < h.frame.minX + 900
        }
        return inShelf.sorted { a, b in
            let ra = Int(a.frame.minY / 12), rb = Int(b.frame.minY / 12)
            return ra != rb ? ra < rb : a.frame.minX < b.frame.minX
        }
    }
}
