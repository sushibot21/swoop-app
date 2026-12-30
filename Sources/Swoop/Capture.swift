import AppKit
import ScreenCaptureKit

/// One downscaled JPEG of the target app's front window, only when the element list is not enough.
enum Capture {
    struct Shot {
        let jpeg: Data
        let pixelSize: CGSize
        let frame: CGRect     // window frame, global top-left points

        /// Screenshot pixels -> global screen points.
        func toScreen(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: frame.minX + x * frame.width / pixelSize.width, y: frame.minY + y * frame.height / pixelSize.height)
        }
    }

    static var allowed: Bool { CGPreflightScreenCaptureAccess() }

    static func window(pid: pid_t, maxEdge: CGFloat = 1280, near: CGRect? = nil) async -> Shot? {
        guard let (image, frame) = await windowImage(pid: pid, maxEdge: maxEdge, near: near) else { return nil }
        let rep = NSBitmapImageRep(cgImage: image)
        guard let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.7]) else { return nil }
        return Shot(jpeg: jpeg, pixelSize: CGSize(width: image.width, height: image.height), frame: frame)
    }

    /// The front window of the app as an image (downscaled to `maxEdge`) and its frame in global top-left points.
    static func windowImage(pid: pid_t, maxEdge: CGFloat = 1280, near: CGRect? = nil) async -> (CGImage, CGRect)? {
        guard CGPreflightScreenCaptureAccess() else {
            CGRequestScreenCaptureAccess()
            return nil
        }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            let candidates = content.windows.filter {
                $0.owningApplication?.processID == pid && $0.windowLayer == 0 && $0.frame.width > 80 && $0.frame.height > 60
            }
            // The window Swoop is reading (its Accessibility frame), not just the biggest: an app can have several.
            let pick: SCWindow?
            if let near {
                func d(_ f: CGRect) -> CGFloat { abs(f.minX - near.minX) + abs(f.minY - near.minY) + abs(f.width - near.width) + abs(f.height - near.height) }
                pick = candidates.min(by: { d($0.frame) < d($1.frame) })
            } else {
                pick = candidates.max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height })
            }
            guard let w = pick else { return nil }
            let filter = SCContentFilter(desktopIndependentWindow: w)
            let cfg = SCStreamConfiguration()
            let scale = min(1, maxEdge / max(w.frame.width, w.frame.height))
            cfg.width = max(1, Int(w.frame.width * scale))
            cfg.height = max(1, Int(w.frame.height * scale))
            cfg.showsCursor = false
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
            return (image, w.frame)
        } catch {
            return nil
        }
    }
}
