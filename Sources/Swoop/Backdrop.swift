import AppKit
import ScreenCaptureKit

/// How bright the screen is behind a spot, so what Swoop writes there can sit on the opposite: a white box with black
/// text over a dark page, a black box with white text over a light one. Swoop's own windows are left out.
enum Backdrop {
    /// Average brightness 0 (black) ... 1 (white) of the screen in `rect` (global top-left points), or nil without
    /// Screen Recording.
    static func brightness(of rect: CGRect) async -> Double? {
        guard CGPreflightScreenCaptureAccess(), rect.width >= 2, rect.height >= 2 else { return nil }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let mid = CGPoint(x: rect.midX, y: rect.midY)
            guard let display = content.displays.first(where: { $0.frame.contains(mid) }) ?? content.displays.first else { return nil }
            let me = content.applications.filter { $0.processID == getpid() }
            let filter = SCContentFilter(display: display, excludingApplications: me, exceptingWindows: [])
            let cfg = SCStreamConfiguration()
            let local = rect.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY).intersection(CGRect(origin: .zero, size: display.frame.size))
            guard local.width >= 2, local.height >= 2 else { return nil }
            cfg.sourceRect = local
            cfg.width = max(8, Int(local.width / 4))
            cfg.height = max(4, Int(local.height / 4))
            cfg.showsCursor = false
            let img = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
            return average(img)
        } catch {
            return nil
        }
    }

    /// A light page behind (true), a dark one (false), or nil when the screen cannot be read.
    static func isLight(_ rect: CGRect) async -> Bool? {
        guard let b = await brightness(of: rect) else { return nil }
        return b > 0.55
    }

    /// A rect in Cocoa coordinates (bottom-left origin, as windows use) in the global top-left points screen capture uses.
    static func topLeft(_ r: CGRect) -> CGRect {
        let h = NSScreen.screens.first?.frame.maxY ?? 0
        return CGRect(x: r.minX, y: h - r.maxY, width: r.width, height: r.height)
    }

    /// The guess before a sample comes back: the Mac's own appearance (dark mode usually means dark windows).
    static var appearanceLight: Bool { NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) != .darkAqua }

    private static func average(_ img: CGImage) -> Double {
        var px = [UInt8](repeating: 0, count: 4)
        guard let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return 0.5 }
        ctx.interpolationQuality = .medium
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return (0.2126 * Double(px[0]) + 0.7152 * Double(px[1]) + 0.0722 * Double(px[2])) / 255
    }
}
