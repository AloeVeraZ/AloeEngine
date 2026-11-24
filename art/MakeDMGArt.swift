// Makes what the disk image's window shows, into the folder the image is made from:
//   MakeDMGArt <stage folder>
// - .background/background.png and background@2x.png (build.sh joins them into one tiff):
//   the app on the left, an arrow, Applications on the right, and under them, what to do if
//   macOS won't open it (it isn't notarized, so it says it can't check it).
// - "Open Security Settings": double-clicked, it opens Privacy & Security, where Open Anyway is.
// The window is 660 x 500 points; build.sh puts the icons, 112 points, where this draws round
// them: the app at (170, 150), Applications at (490, 150), the shortcut at (545, 390).
import AppKit

let stage = URL(fileURLWithPath: CommandLine.arguments[1])
let W = 660.0, H = 500.0
// Light, like most install windows: the Finder writes the icons' names in dark text.
let ink = NSColor(srgbRed: 0.2, green: 0.12, blue: 0.36, alpha: 1)

func draw(scale: Double) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(W * scale), pixelsHigh: Int(H * scale), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: W, height: H)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let c = NSGraphicsContext.current!.cgContext
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    func colour(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> CGColor { CGColor(colorSpace: space, components: [r, g, b, a])! }
    // Points from the top left, as the Finder places icons.
    func y(_ top: Double) -> Double { H - top }
    func text(_ s: String, _ size: Double, _ weight: NSFont.Weight, _ alpha: Double, at rect: NSRect, centred: Bool = false) {
        let style = NSMutableParagraphStyle()
        style.alignment = centred ? .center : .left
        style.lineSpacing = 3
        NSAttributedString(string: s, attributes: [
            .font: NSFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: ink.withAlphaComponent(alpha),
            .paragraphStyle: style,
        ]).draw(in: rect)
    }

    // Near white, a little lavender toward the edges.
    let bg = CGGradient(colorsSpace: space, colors: [colour(0.99, 0.98, 1), colour(0.9, 0.87, 0.97)] as CFArray, locations: [0, 1])!
    c.drawRadialGradient(bg, startCenter: CGPoint(x: W / 2, y: y(150)), startRadius: 0, endCenter: CGPoint(x: W / 2, y: y(150)), endRadius: 460, options: [.drawsAfterEndLocation])
    for x in [170.0, 490.0] {
        let glow = CGGradient(colorsSpace: space, colors: [colour(0.6, 0.45, 0.95, 0.16), colour(0.6, 0.45, 0.95, 0)] as CFArray, locations: [0, 1])!
        c.drawRadialGradient(glow, startCenter: CGPoint(x: x, y: y(150)), startRadius: 0, endCenter: CGPoint(x: x, y: y(150)), endRadius: 100, options: [])
    }

    // The arrow: a shaft fading in from the app, and a head pointing at Applications.
    let ay = y(150)
    let shaft = CGMutablePath()
    shaft.addRoundedRect(in: CGRect(x: 268, y: ay - 7, width: 102, height: 14), cornerWidth: 7, cornerHeight: 7)
    c.saveGState()
    c.addPath(shaft)
    c.clip()
    let fade = CGGradient(colorsSpace: space, colors: [colour(0.45, 0.3, 0.85, 0.12), colour(0.42, 0.27, 0.82, 0.9)] as CFArray, locations: [0, 1])!
    c.drawLinearGradient(fade, start: CGPoint(x: 268, y: ay), end: CGPoint(x: 370, y: ay), options: [])
    c.restoreGState()
    let head = CGMutablePath()
    head.move(to: CGPoint(x: 362, y: ay + 26))
    head.addLine(to: CGPoint(x: 396, y: ay))
    head.addLine(to: CGPoint(x: 362, y: ay - 26))
    c.addPath(head)
    c.setStrokeColor(colour(0.42, 0.27, 0.82, 0.9))
    c.setLineWidth(12)
    c.setLineCap(.round)
    c.setLineJoin(.round)
    c.strokePath()
    text("Drag Aloe Engine into Applications", 15, .semibold, 0.85, at: NSRect(x: 0, y: y(282), width: W, height: 22), centred: true)

    // If it won't open: a panel with the three steps, the shortcut sitting in it on the right.
    let panel = CGRect(x: 24, y: y(486), width: W - 48, height: 172)
    c.addPath(CGPath(roundedRect: panel, cornerWidth: 16, cornerHeight: 16, transform: nil))
    c.setFillColor(colour(1, 1, 1, 0.7))
    c.fillPath()
    c.addPath(CGPath(roundedRect: panel.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 16, cornerHeight: 16, transform: nil))
    c.setStrokeColor(colour(0.42, 0.27, 0.82, 0.18))
    c.setLineWidth(1)
    c.strokePath()
    text("macOS says it can't verify Aloe Engine?", 14, .semibold, 0.95, at: NSRect(x: 48, y: y(352), width: 400, height: 20))
    text("That's because it isn't from the App Store. To open it:", 12, .regular, 0.65, at: NSRect(x: 48, y: y(374), width: 400, height: 18))
    text("1.  Click Done on that message.\n2.  Double-click Open Security Settings →\n3.  Scroll down, click Open Anyway, then open\n     Aloe Engine from Applications again.",
         13, .medium, 0.9, at: NSRect(x: 48, y: y(472), width: 400, height: 90))
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let background = stage.appendingPathComponent(".background")
try! FileManager.default.createDirectory(at: background, withIntermediateDirectories: true)
for (scale, name) in [(1.0, "background.png"), (2.0, "background@2x.png")] {
    try! draw(scale: scale).representation(using: .png, properties: [:])!.write(to: background.appendingPathComponent(name))
}

// The shortcut to Privacy & Security: a Finder alias of its settings pane, which opens System
// Settings right there (a web link can't), wearing System Settings' gear.
let shortcut = stage.appendingPathComponent("Open Security Settings")
let pane = URL(fileURLWithPath: "/System/Library/PreferencePanes/Security.prefPane")
let alias = try! pane.bookmarkData(options: .suitableForBookmarkFile, includingResourceValuesForKeys: nil, relativeTo: nil)
try! URL.writeBookmarkData(alias, to: shortcut)
let gear = NSWorkspace.shared.icon(forFile: "/System/Applications/System Settings.app")
gear.size = NSSize(width: 256, height: 256)
NSWorkspace.shared.setIcon(gear, forFile: shortcut.path, options: [])
