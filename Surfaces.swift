// What a wallpaper is drawn with on the desktop (and in the library's preview): the eye
// (EyeView, Eye.swift), or one of your own, a picture, a looping video or a Metal shader
// (WALLPAPERS.md). The helper treats them all alike, through `Surface`.

import Cocoa
import Metal
import QuartzCore
import AVFoundation

/// Everything the helper asks of a wallpaper's view.
protocol Surface: NSView {
    /// How finely to draw (only the eye and shaders take any notice).
    var quality: EyeQuality { get set }
    /// The parts that can be seen, as fractions from the top left; nil for all of it.
    var visibleRects: [CGRect]? { get set }
    /// Behind everything: no frames.
    var offScreen: Bool { get set }
    func setPaused(_ on: Bool)
    /// Paused, and as much as it can given back.
    func freeze()
    var gpuTotalMs: Double { get }
    var lateFrames: Int { get }
    func resetPacing()
    /// A click on the bare desktop, and the pointer over it, in points from the top left.
    func press(x: Double, y: Double)
    func pointer(x: Double, y: Double)
    /// The settings changed.
    func applyPrefs()
    /// Another app came forward: stop following the pointer.
    func stopFollowing()
}

extension Surface {
    func stopFollowing() {}
}

extension EyeView: Surface {
    func press(x: Double, y: Double) { model.press(x: x, y: y) }
    func pointer(x: Double, y: Double) { model.pointer(x: x, y: y) }
    func applyPrefs() { model.sleepMs = Double(Prefs.sleepMs) }
    func stopFollowing() { model.stopFollowing() }
}

enum Surfaces {
    static func make(_ paper: Wallpaper?, frame: NSRect) -> Surface {
        switch paper?.kind {
        case .image?: return ImageSurface(paper!, frame: frame)
        case .video?: return VideoSurface(paper!, frame: frame)
        case .shader?: return ShaderSurface(paper!, frame: frame)
        default:
            let eye = EyeView(frame: frame)
            eye.applyPrefs()
            return eye
        }
    }
}

private func gravity(_ fit: Wallpaper.Fit) -> CALayerContentsGravity {
    switch fit { case .fill: return .resizeAspectFill; case .fit: return .resizeAspect; case .stretch: return .resize }
}

// MARK: - A picture or a GIF

/// A still picture is drawn once and costs nothing after that. An animated GIF is played by
/// Core Animation (a keyframe animation of the layer's contents, run by the window server), so
/// it costs the wallpaper next to nothing either; paused, its layer's clock stops.
final class ImageSurface: NSView, Surface {
    var quality = EyeQuality.levels[EyeQuality.full]
    var visibleRects: [CGRect]?
    var offScreen = false { didSet { update() } }
    let gpuTotalMs = 0.0, lateFrames = 0
    private var paused = false
    private var animated = false

    init(_ paper: Wallpaper, frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        guard let layer else { return }
        layer.backgroundColor = NSColor.black.cgColor
        layer.contentsGravity = gravity(paper.fit)
        layer.masksToBounds = true
        guard let source = CGImageSourceCreateWithURL(paper.fileURL as CFURL, nil) else { return }
        // No bigger than the largest screen's pixels: a huge GIF would otherwise keep every
        // frame at full size in memory.
        let most = NSScreen.screens.map { max($0.frame.width, $0.frame.height) * $0.backingScaleFactor }.max() ?? 3840
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceShouldCacheImmediately: true,
                                        kCGImageSourceThumbnailMaxPixelSize: most]
        let count = CGImageSourceGetCount(source)
        var frames: [CGImage] = [], delays: [Double] = []
        for i in 0..<count {
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, i, options as CFDictionary) else { continue }
            frames.append(image)
            delays.append(ImageSurface.delay(source, i))
        }
        layer.contents = frames.first
        guard frames.count > 1 else { return }
        animated = true
        let total = delays.reduce(0, +)
        var at = 0.0
        let times = delays.map { d -> NSNumber in defer { at += d }; return NSNumber(value: at / total) }
        let play = CAKeyframeAnimation(keyPath: "contents")
        play.values = frames
        play.keyTimes = times
        play.calculationMode = .discrete
        play.duration = total
        play.repeatCount = .infinity
        play.isRemovedOnCompletion = false
        layer.add(play, forKey: "gif")
    }
    required init?(coder: NSCoder) { fatalError() }

    /// How long a GIF frame stays up. Browsers treat anything under 20 ms as 100 ms; so does this.
    private static func delay(_ source: CGImageSource, _ i: Int) -> Double {
        let props = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any]
        let gif = props?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        let d = (gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double) ?? (gif?[kCGImagePropertyGIFDelayTime] as? Double) ?? 0.1
        return d < 0.02 ? 0.1 : d
    }

    /// Stops or restarts the GIF's clock where it is.
    private func update() {
        guard animated, let layer else { return }
        let stop = paused || offScreen
        if stop, layer.speed != 0 {
            let t = layer.convertTime(CACurrentMediaTime(), from: nil)
            layer.speed = 0
            layer.timeOffset = t
        } else if !stop, layer.speed == 0 {
            let t = layer.timeOffset
            layer.speed = 1
            layer.timeOffset = 0
            layer.beginTime = 0
            layer.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) - t
        }
    }

    func setPaused(_ on: Bool) { paused = on; update() }
    func freeze() { setPaused(true) }
    func resetPacing() {}
    func press(x: Double, y: Double) {}
    func pointer(x: Double, y: Double) {}
    func applyPrefs() {}
}

// MARK: - A looping video

/// Played by the Mac's video decoder, muted, round and round.
final class VideoSurface: NSView, Surface {
    var quality = EyeQuality.levels[EyeQuality.full]
    var visibleRects: [CGRect]?
    var offScreen = false { didSet { update() } }
    let gpuTotalMs = 0.0, lateFrames = 0
    private let player = AVQueuePlayer()
    private var looper: AVPlayerLooper?
    private var paused = false

    init(_ paper: Wallpaper, frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = paper.fit == .fill ? .resizeAspectFill : paper.fit == .fit ? .resizeAspect : .resize
        layer.backgroundColor = NSColor.black.cgColor
        self.layer = layer
        player.isMuted = true
        player.preventsDisplaySleepDuringVideoPlayback = false
        player.allowsExternalPlayback = false
        looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: paper.fileURL))
        update()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func update() { if paused || offScreen { player.pause() } else { player.play() } }
    func setPaused(_ on: Bool) { paused = on; update() }
    func freeze() { setPaused(true) }
    func resetPacing() {}
    func press(x: Double, y: Double) {}
    func pointer(x: Double, y: Double) {}
    func applyPrefs() {}
}

// MARK: - A Metal shader

/// Your fragment shader, drawn at 60 frames a second at the governor's scale, only where it
/// can be seen (and whole twice a second), as the eye is.
final class ShaderSurface: NSView, Surface {
    /// Put before your file: what it is given.
    static let prelude = """
    #include <metal_stdlib>
    using namespace metal;
    struct AloeInput {
        float2 resolution;
        float2 mouse;
        float2 click;
        float time;
        float clickAge;
    };
    #line 1

    """
    /// And after it: the passes that call it.
    static let postlude = """

    struct AloeVertex { float4 position [[position]]; float2 uv; };
    vertex AloeVertex aloeQuad(uint vid [[vertex_id]]) {
        float2 p = float2((vid << 1) & 2, vid & 2);
        AloeVertex o;
        o.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
        o.uv = float2(p.x, 1.0 - p.y);
        return o;
    }
    fragment float4 aloeFragment(AloeVertex v [[stage_in]], constant AloeInput& aloeIn [[buffer(0)]]) {
        return float4(wallpaper(v.uv, aloeIn).rgb, 1.0);
    }
    """

    /// What the Metal compiler said, if it would not build.
    private(set) var error: String?
    private let gpu = EyeGPU.shared
    private var pipeline: MTLRenderPipelineState?
    private var metal: CAMetalLayer { layer as! CAMetalLayer }
    private var link: CADisplayLink?
    private var lastFrame = 0.0
    private let started = CACurrentMediaTime()
    private var paused = false
    private var frameCount = 0
    /// Whole frames still to draw: two, so both of the layer's drawables get one.
    private var wholeLeft = 2
    private var mouse = CGPoint(x: 0.5, y: 0.5)
    private var click = CGPoint(x: 0.5, y: 0.5)
    private var clickAt = -1000.0

    var quality = EyeQuality.levels[EyeQuality.full] {
        didSet { if quality.scale != oldValue.scale { resize() } }
    }
    var visibleRects: [CGRect]? { didSet { if visibleRects != oldValue { wholeLeft = 2 } } }
    var offScreen = false { didSet { updateLink() } }
    private(set) var gpuTotalMs = 0.0
    private(set) var lateFrames = 0
    func resetPacing() { lateFrames = 0 }

    init(_ paper: Wallpaper, frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        compile(paper)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Builds your shader; on failure keeps the message and draws black.
    static func compile(source: String, device: MTLDevice) -> (MTLRenderPipelineState?, String?) {
        do {
            let library = try device.makeLibrary(source: prelude + source + postlude, options: nil)
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: "aloeQuad")
            d.fragmentFunction = library.makeFunction(name: "aloeFragment")
            d.colorAttachments[0].pixelFormat = .bgra8Unorm
            return (try device.makeRenderPipelineState(descriptor: d), nil)
        } catch {
            return (nil, "\(error.localizedDescription)")
        }
    }

    private func compile(_ paper: Wallpaper) {
        guard let source = try? String(contentsOf: paper.fileURL, encoding: .utf8) else { error = "Can't read \(paper.file)."; return }
        (pipeline, error) = ShaderSurface.compile(source: source, device: gpu.device)
        if let error { NSLog("Aloe Engine: shader \(paper.file) did not compile: \(error)") }
    }

    override func makeBackingLayer() -> CALayer {
        let l = CAMetalLayer()
        l.device = gpu.device
        l.pixelFormat = .bgra8Unorm
        l.framebufferOnly = false
        l.maximumDrawableCount = 2
        l.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        l.isOpaque = true
        l.backgroundColor = NSColor.black.cgColor
        return l
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { link?.invalidate(); link = nil; return }
        if link == nil, pipeline != nil {
            let l = displayLink(target: self, selector: #selector(step(_:)))
            l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 60, preferred: 60)
            l.add(to: .main, forMode: .common)
            link = l
        }
        resize()
        updateLink()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        resize()
    }

    private func resize() {
        let backing = min(window?.screen?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2, 2)
        let ratio = backing * quality.scale
        metal.contentsScale = ratio
        metal.drawableSize = CGSize(width: max(1, (bounds.width * ratio).rounded()), height: max(1, (bounds.height * ratio).rounded()))
        wholeLeft = 2
        if window != nil { draw() }
    }

    private func updateLink() {
        let stop = paused || offScreen
        if link?.isPaused == true && !stop { lastFrame = 0 }
        link?.isPaused = stop
    }

    func setPaused(_ on: Bool) { paused = on; updateLink() }
    func freeze() { setPaused(true) }
    func applyPrefs() {}

    func press(x: Double, y: Double) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        click = CGPoint(x: x / bounds.width, y: y / bounds.height)
        clickAt = CACurrentMediaTime()
    }
    func pointer(x: Double, y: Double) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        mouse = CGPoint(x: x / bounds.width, y: y / bounds.height)
    }

    @objc private func step(_ link: CADisplayLink) {
        let now = link.timestamp
        if lastFrame > 0, now - lastFrame > 1.5 / 60 { lateFrames += 1 }
        lastFrame = now
        draw()
    }

    private func draw() {
        guard let pipeline, let cmd = gpu.queue.makeCommandBuffer(), let drawable = metal.nextDrawable() else { return }
        frameCount += 1
        if frameCount % 30 == 0 { wholeLeft = 2 }
        let whole = wholeLeft > 0 || visibleRects == nil
        wholeLeft = max(0, wholeLeft - 1)
        let target = drawable.texture
        let now = CACurrentMediaTime()
        var input: [Float] = [Float(target.width), Float(target.height), Float(mouse.x), Float(mouse.y),
                              Float(click.x), Float(click.y), Float(now - started), Float(now - clickAt)]
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = whole ? .dontCare : .load
        pass.colorAttachments[0].storeAction = .store
        if let enc = cmd.makeRenderCommandEncoder(descriptor: pass) {
            enc.setRenderPipelineState(pipeline)
            enc.setFragmentBytes(&input, length: input.count * 4, index: 0)
            if whole {
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            } else {
                let w = Double(target.width), h = Double(target.height)
                for r in visibleRects ?? [] {
                    let x0 = max(0, Int(floor(r.minX * w))), y0 = max(0, Int(floor(r.minY * h)))
                    let x1 = min(target.width, Int(ceil(r.maxX * w))), y1 = min(target.height, Int(ceil(r.maxY * h)))
                    guard x1 > x0, y1 > y0 else { continue }
                    enc.setScissorRect(MTLScissorRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0))
                    enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                }
            }
            enc.endEncoding()
        }
        cmd.present(drawable)
        cmd.addCompletedHandler { [weak self] done in
            let ms = (done.gpuEndTime - done.gpuStartTime) * 1000
            DispatchQueue.main.async { self?.gpuTotalMs += ms }
        }
        cmd.commit()
    }
}
