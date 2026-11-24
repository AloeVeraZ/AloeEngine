// Makes the wallpaper's preview and the app icon from frames of the eye's recording.
//   MakeArt <eye.mov> <preview seconds> <outdir> [icon seconds]
// The icon's frame should have the eye looking straight ahead: it is centred on the pupil.
import AVFoundation; import AppKit
let a = CommandLine.arguments
let g = AVAssetImageGenerator(asset: AVURLAsset(url: URL(fileURLWithPath: a[1])))
g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero
func frameAt(_ seconds: Double) -> CGImage { try! g.copyCGImage(at: CMTime(seconds: seconds, preferredTimescale: 600), actualTime: nil) }
let frame = frameAt(Double(a[2])!)
let iconFrame = a.count > 4 ? frameAt(Double(a[4])!) : frame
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
// Icon: the iris, centred, in macOS's rounded square (824 of 1024, corners 185).
// The pupil is the dark disc nearest the middle: the middle of the dark pixels near the
// frame's centre, looked for again round that, closer each time, so the dark background
// round the edges stops counting.
let W = Double(iconFrame.width), H = Double(iconFrame.height)
let pixels = NSBitmapImageRep(cgImage: iconFrame)
var cx = W / 2, cy = H / 2
for reach in [0.3, 0.2, 0.14, 0.11, 0.11] {
    var sx = 0.0, sy = 0.0, n = 0.0
    let r = H * reach
    for y in stride(from: Int(max(0, cy - r)), to: Int(min(H, cy + r)), by: 2) {
        for x in stride(from: Int(max(0, cx - r)), to: Int(min(W, cx + r)), by: 2) {
            guard hypot(Double(x) - cx, Double(y) - cy) < r, let c = pixels.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
            if c.redComponent + c.greenComponent + c.blueComponent < 0.12 { sx += Double(x); sy += Double(y); n += 1 }
        }
    }
    if n > 0 { cx = sx / n; cy = sy / n }
}
// As much of the frame round it as fits, up to nine tenths of its height.
let side = min(H * 0.9, 2 * min(cx, W - cx, cy, H - cy))
print("Icon: pupil at \(Int(cx)), \(Int(cy)) of \(Int(W))x\(Int(H)); \(Int(side)) square")
let crop = iconFrame.cropping(to: CGRect(x: cx - side / 2, y: cy - side / 2, width: side, height: side))!
save(canvas(1024, 1024) { c in
    let box = CGRect(x: 100, y: 100, width: 824, height: 824)
    c.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: NSColor.black.withAlphaComponent(0.4).cgColor)
    c.addPath(CGPath(roundedRect: box, cornerWidth: 185, cornerHeight: 185, transform: nil)); c.setFillColor(.black); c.fillPath()
    c.setShadow(offset: .zero, blur: 0)
    c.addPath(CGPath(roundedRect: box, cornerWidth: 185, cornerHeight: 185, transform: nil)); c.clip()
    c.interpolationQuality = .high
    c.draw(crop, in: box)
}, "icon-1024.png")
