// Makes the wallpaper's preview and the app icon from one frame of the eye's recording.
//   MakeArt <eye.mov> <seconds> <outdir>
import AVFoundation; import AppKit
let a = CommandLine.arguments
let g = AVAssetImageGenerator(asset: AVURLAsset(url: URL(fileURLWithPath: a[1])))
g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero
let frame = try! g.copyCGImage(at: CMTime(seconds: Double(a[2])!, preferredTimescale: 600), actualTime: nil)
let out = URL(fileURLWithPath: a[3])
func save(_ rep: NSBitmapImageRep, _ name: String) {
    try! rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(name))
}
func canvas(_ w: Int, _ h: Int, _ draw: (CGContext) -> Void) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    draw(NSGraphicsContext.current!.cgContext)
    NSGraphicsContext.restoreGraphicsState()
    return rep
}
// Preview: the whole frame, 1280 wide.
save(canvas(1280, 720) { $0.interpolationQuality = .high; $0.draw(frame, in: CGRect(x: 0, y: 0, width: 1280, height: 720)) }, "preview.png")
// Icon: the iris, in macOS's rounded square (824 of 1024, corners 185).
let W = Double(frame.width), H = Double(frame.height)
let side = H * 0.82, cx = W * 0.59, cy = H * 0.37
let crop = frame.cropping(to: CGRect(x: min(max(cx - side / 2, 0), W - side), y: min(max(cy - side / 2, 0), H - side), width: side, height: side))!
save(canvas(1024, 1024) { c in
    let box = CGRect(x: 100, y: 100, width: 824, height: 824)
    c.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: NSColor.black.withAlphaComponent(0.4).cgColor)
    c.addPath(CGPath(roundedRect: box, cornerWidth: 185, cornerHeight: 185, transform: nil)); c.setFillColor(.black); c.fillPath()
    c.setShadow(offset: .zero, blur: 0)
    c.addPath(CGPath(roundedRect: box, cornerWidth: 185, cornerHeight: 185, transform: nil)); c.clip()
    c.interpolationQuality = .high
    c.draw(crop, in: box)
}, "icon-1024.png")
