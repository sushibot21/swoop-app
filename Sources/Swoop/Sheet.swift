import AppKit
import QuartzCore
import SwoopCore

/// `--island-sheet out.png`: the island in each state and every kind of ink on a made-up window, rendered offscreen
/// (no screen capture, nothing of the user's on it). For reviewing the look.
enum Sheet {
    static func render(_ path: String) {
        let W: CGFloat = 1280, H: CGFloat = 900, scale: CGFloat = 2
        let root = CALayer()
        root.frame = CGRect(x: 0, y: 0, width: W, height: H)
        root.backgroundColor = NSColor(srgbRed: 0.93, green: 0.93, blue: 0.95, alpha: 1).cgColor

        // Left: island states, each on a strip of menu bar with a notch.
        let states: [(Island.Phase, String, String, Int, Bool)] = [
            (.idle, "", "", 0, false),
            (.listening, "", "", 0, true),
            (.hearing, "open my latest download and", "", 99, true),
            (.thinking, "Thinking\u{2026}", "nemotron", 99, true),
            (.acting, "Click \u{201C}Send\u{201D}", "4.1 ms", 99, true),
            (.speaking, "Here\u{2019}s the export button, top right.", "", 18, true),
            (.done, "Done", "3 steps", 99, true),
            (.warn, "You switched away, so I stopped", "", 99, false),
        ]
        let names = ["idle (mark only)", "listening", "hearing you", "thinking", "doing a step", "talking (word by word)", "done", "warning"]
        let g = IslandView.Geometry(hasNotch: true, notchWidth: 186, notchHeight: 32, menuBar: 37)
        let stripH: CGFloat = 104
        var views: [IslandView] = []
        for (i, st) in states.enumerated() {
            let y = H - CGFloat(i + 1) * stripH - 10
            let strip = CALayer()
            strip.frame = CGRect(x: 20, y: y, width: 560, height: stripH - 8)
            strip.backgroundColor = NSColor(srgbRed: 0.22, green: 0.3, blue: 0.45, alpha: 1).cgColor
            strip.cornerRadius = 10
            strip.masksToBounds = true
            root.addSublayer(strip)
            let bar = CALayer()
            bar.frame = CGRect(x: 0, y: strip.bounds.height - 32, width: 560, height: 32)
            bar.backgroundColor = NSColor(white: 1, alpha: 0.16).cgColor
            strip.addSublayer(bar)
            let v = IslandView(frame: NSRect(x: 0, y: 0, width: 640, height: g.notchHeight + 96), geometry: g, scale: scale)
            v.apply(phase: st.0, text: st.1, detail: st.2, spokenUpTo: st.3, listening: st.4, visible: true, animated: false)
            if st.4 { v.level(0.7) }
            v.layer!.frame = CGRect(x: 280 - 320, y: strip.bounds.height - v.bounds.height, width: 640, height: v.bounds.height)
            strip.addSublayer(v.layer!)
            views.append(v)
            let t = CATextLayer()
            t.string = names[i]
            t.font = NSFont.systemFont(ofSize: 11, weight: .semibold); t.fontSize = 11
            t.foregroundColor = NSColor(white: 1, alpha: 0.75).cgColor
            t.contentsScale = scale
            t.frame = CGRect(x: 12, y: 8, width: 300, height: 14)
            strip.addSublayer(t)
        }

        // Right: a made-up app window with every kind of mark.
        let win = CGRect(x: 610, y: 60, width: 650, height: 800)
        let w = CALayer()
        w.frame = win
        w.backgroundColor = NSColor.white.cgColor
        w.cornerRadius = 12
        w.shadowColor = NSColor.black.cgColor; w.shadowOpacity = 0.18; w.shadowRadius = 18
        root.addSublayer(w)
        func box(_ r: CGRect, _ label: String, fill: NSColor = NSColor(white: 0.94, alpha: 1), text: NSColor = NSColor(white: 0.15, alpha: 1), size: CGFloat = 13) {
            let b = CALayer()
            b.frame = r
            b.backgroundColor = fill.cgColor
            b.cornerRadius = 7
            root.addSublayer(b)
            let t = CATextLayer()
            t.string = label
            t.font = NSFont.systemFont(ofSize: size, weight: .medium); t.fontSize = size
            t.foregroundColor = text.cgColor
            t.alignmentMode = label.count > 20 ? .left : .center
            t.contentsScale = scale
            t.frame = CGRect(x: r.minX + 8, y: r.midY - size * 0.62, width: r.width - 16, height: size + 4)
            root.addSublayer(t)
        }
        let top = win.maxY
        box(CGRect(x: win.minX, y: top - 52, width: win.width, height: 52), "", fill: NSColor(white: 0.97, alpha: 1))
        let search = CGRect(x: win.minX + 20, y: top - 42, width: 260, height: 32)
        box(search, "Search", text: NSColor(white: 0.55, alpha: 1))
        let share = CGRect(x: win.maxX - 190, y: top - 42, width: 80, height: 32)
        box(share, "Share")
        let export = CGRect(x: win.maxX - 100, y: top - 42, width: 80, height: 32)
        box(export, "Export", fill: NSColor(srgbRed: 0.2, green: 0.45, blue: 1, alpha: 1), text: .white)
        box(CGRect(x: win.minX + 24, y: top - 120, width: 230, height: 30), "Quarterly report", fill: .clear, size: 22)
        let line1 = CGRect(x: win.minX + 24, y: top - 170, width: 520, height: 22)
        box(line1, "Revenue grew 18% over the last quarter, led by EMEA.", fill: .clear)
        box(CGRect(x: win.minX + 24, y: top - 200, width: 520, height: 22), "Costs stayed flat while headcount rose by 6.", fill: .clear)
        let total = CGRect(x: win.minX + 24, y: top - 300, width: 180, height: 60)
        box(total, "Total  $4.2M", fill: NSColor(white: 0.95, alpha: 1), size: 18)
        let heads = CGRect(x: win.minX + 24, y: top - 400, width: 180, height: 40)
        box(heads, "Headcount  42", fill: NSColor(white: 0.95, alpha: 1), size: 16)
        let field = CGRect(x: win.minX + 24, y: win.minY + 120, width: 440, height: 36)
        box(field, "Add a comment\u{2026}", text: NSColor(white: 0.55, alpha: 1))
        let send = CGRect(x: win.minX + 480, y: win.minY + 120, width: 90, height: 36)
        box(send, "Send", fill: NSColor(srgbRed: 0.2, green: 0.45, blue: 1, alpha: 1), text: .white)

        let canvas = InkCanvas(scale: scale)
        canvas.forcedLight = true      // a white window: written words and answers sit on black boxes
        canvas.layer.frame = win       // marks stay inside the window, as they stay on a screen
        root.addSublayer(canvas.layer)
        func inWin(_ r: CGRect) -> CGRect { r.offsetBy(dx: -win.minX, dy: -win.minY) }
        canvas.mark(.circle, rect: inWin(export), text: nil, color: nil, delay: 0)
        canvas.mark(.label, rect: inWin(heads), text: "6 more than last quarter", color: nil, delay: 0)
        canvas.mark(.arrow, rect: inWin(search), text: "type here", color: nil, delay: 0)
        canvas.mark(.highlight, rect: inWin(line1), text: nil, color: nil, delay: 0)
        canvas.mark(.underline, rect: inWin(send), text: nil, color: "red", delay: 0)
        canvas.mark(.note, rect: inWin(total), text: "Updates when you change a row.", color: nil, delay: 0)
        canvas.mark(.write, rect: CGRect(x: 300, y: 240, width: 0, height: 0), text: "nice work!", color: "green", delay: 0)
        canvas.mark(.box, rect: inWin(field), text: nil, color: nil, delay: 0)

        // The companion where it finished drawing the loop.
        let b = Buddy(scale: scale)
        b.set(.happy)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        b.rig.position = CGPoint(x: export.minX - 6, y: export.maxY + 14)
        CATransaction.commit()
        b.prepareForRender()
        root.addSublayer(b.rig)

        guard let ctx = CGContext(data: nil, width: Int(W * scale), height: Int(H * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        ctx.scaleBy(x: scale, y: scale)
        root.render(in: ctx)
        guard let img = ctx.makeImage() else { return }
        try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        _ = views
    }
}

extension Sheet {
    /// The status chip and an answer over a dark page and a light page, rendered offscreen (`--tone-sheet <png>`, the
    /// README's first picture): listening, your words as you say them, working with the step under way, and an answer.
    /// On dark, white boxes with black words; on light, black boxes with white words.
    static func tones(_ path: String) {
        let colW: CGFloat = 350, margin: CGFloat = 30, bandH: CGFloat = 184, scale: CGFloat = 2
        let W = margin * 2 + colW * 4 - 10, H = bandH * 2
        let root = CALayer()
        root.frame = CGRect(x: 0, y: 0, width: W, height: H)
        var keep: [AnyObject] = []
        let captions = ["Listening", "Your words, as you say them", "Working, with the step under way", "An answer, under where it comes from"]
        for (row, light) in [false, true].enumerated() {
            let band = CALayer()
            band.frame = CGRect(x: 0, y: CGFloat(1 - row) * bandH, width: W, height: bandH)
            band.backgroundColor = light ? NSColor(srgbRed: 0.96, green: 0.96, blue: 0.97, alpha: 1).cgColor
                                         : NSColor(srgbRed: 0.09, green: 0.09, blue: 0.11, alpha: 1).cgColor
            band.masksToBounds = true
            root.addSublayer(band)
            let top = bandH - 28
            for i in 0..<4 {
                let x = margin + CGFloat(i) * colW
                if i < 3 {
                    let v = ChipView(frame: NSRect(origin: .zero, size: StatusChip.size))
                    v.setTone(light: light, immediately: true)
                    switch i {
                    case 0: v.apply(.listening, animated: false); v.level(0.15)
                    case 1: v.apply(.hearing("open YouTube and search for Dude Perfect"), animated: false); v.level(0.8)
                    default:
                        v.apply(.working("Working"), animated: false)
                        v.caption("Searching YouTube for \u{201C}Dude Perfect\u{201D}")
                    }
                    v.layer!.frame = CGRect(x: x, y: top - StatusChip.size.height, width: StatusChip.size.width, height: StatusChip.size.height)
                    band.addSublayer(v.layer!)
                    keep.append(v)
                } else {
                    // A control on the page, boxed, with the answer under it.
                    let control = CGRect(x: x + StatusChip.size.width / 2 - 85, y: top - 44, width: 170, height: 32)
                    let c = CALayer()
                    c.frame = control
                    c.backgroundColor = (light ? NSColor(white: 0.88, alpha: 1) : NSColor(white: 0.2, alpha: 1)).cgColor
                    c.cornerRadius = 7
                    band.addSublayer(c)
                    let t = CATextLayer()
                    t.string = "Subscribers"
                    t.font = NSFont.systemFont(ofSize: 13, weight: .medium); t.fontSize = 13
                    t.foregroundColor = (light ? NSColor(white: 0.25, alpha: 1) : NSColor(white: 0.8, alpha: 1)).cgColor
                    t.contentsScale = scale
                    t.frame = CGRect(x: control.minX + 12, y: control.midY - 8.5, width: control.width - 24, height: 17)
                    band.addSublayer(t)
                    let canvas = InkCanvas(scale: scale)
                    canvas.forcedLight = light
                    canvas.layer.frame = band.bounds
                    band.addSublayer(canvas.layer)
                    canvas.mark(.label, rect: control, text: "63 million", color: nil, delay: 0)
                    keep.append(canvas)
                }
                let cap = CATextLayer()
                cap.string = captions[i]
                cap.font = NSFont.systemFont(ofSize: 12, weight: .medium); cap.fontSize = 12
                cap.foregroundColor = (light ? NSColor(white: 0, alpha: 0.45) : NSColor(white: 1, alpha: 0.5)).cgColor
                cap.contentsScale = scale
                cap.alignmentMode = .center
                cap.frame = CGRect(x: x, y: 16, width: StatusChip.size.width, height: 16)
                band.addSublayer(cap)
            }
        }
        guard let ctx = CGContext(data: nil, width: Int(W * scale), height: Int(H * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        ctx.scaleBy(x: scale, y: scale)
        root.render(in: ctx)
        guard let img = ctx.makeImage() else { return }
        try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        _ = keep
        print("wrote \(path)")
    }
}

extension Sheet {
    /// Swoop's app icon, drawn from its own blossom and pointer (`--app-icon <dir>`): a light purple blossom on a deep
    /// purple rounded square, every size of an .iconset, then AppIcon.icns beside it.
    static func appIcon(_ dir: String, style: IconArt.Style = .blossom, inner: IconArt.Inner = .pointer) {
        func draw(_ px: Int) -> CGImage? { IconArt.draw(style, inner: inner, px: px) }
        let set = URL(fileURLWithPath: dir).appendingPathComponent("AppIcon.iconset")
        try? FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
        for (name, px) in [("icon_16x16", 16), ("icon_16x16@2x", 32), ("icon_32x32", 32), ("icon_32x32@2x", 64), ("icon_128x128", 128),
                           ("icon_128x128@2x", 256), ("icon_256x256", 256), ("icon_256x256@2x", 512), ("icon_512x512", 512), ("icon_512x512@2x", 1024)] {
            guard let img = draw(px) else { continue }
            try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: set.appendingPathComponent(name + ".png"))
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
        p.arguments = ["-c", "icns", set.path, "-o", URL(fileURLWithPath: dir).appendingPathComponent("AppIcon.icns").path]
        try? p.run(); p.waitUntilExit()
        print("wrote \(dir)/AppIcon.icns")
    }
}
