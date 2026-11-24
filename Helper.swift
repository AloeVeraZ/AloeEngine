// Aloe Engine Wallpaper: the helper that keeps the wallpaper on the desktop. Its own small
// process, apart from the library app, as Wallpaper Engine keeps its wallpapers apart from its
// UI, and it carries on whatever the library or any other app does. No web page: the eye is
// drawn natively (Eye.swift), straight on the graphics card. It starts at login (the
// library's "Open at login") and shows nothing of itself: no Dock icon, no menu bar item.
// The library (Aloe Engine) is where it is paused, resumed and set up.
//
// - One borderless window per display, on the desktop's own layer (under the icons, over the
//   picture). It never takes the mouse; clicks on the bare desktop are passed to the eye.
// - By the rules in Settings it pauses (no frames at all) or freezes (no frames, and
//   everything it draws with given back) when another app is in front, a window is maximized
//   or full screen over a display, or it is on battery. Either way the last frame stays
//   where it is on the desktop: nothing disappears, it just holds still.
// - It also draws nothing while the desktop is hidden behind other windows.

import Cocoa
import IOKit
import IOKit.ps

/// How hard the rest of the Mac is working, sampled once a second: everyone's CPU and GPU less
/// the wallpaper's own, how hot it is running, and whether Low Power Mode is on.
final class Load {
    private var lastTicks: [UInt32] = []
    private var lastOwnCPU = 0.0
    private var lastAt = 0.0
    private let cores = Double(ProcessInfo.processInfo.activeProcessorCount)
    /// Of the whole machine, 0 to 100.
    private(set) var othersCPU = 0.0, othersGPU = 0.0
    /// The wallpaper's own, as Activity Monitor counts them (100 is one core, or the whole GPU).
    private(set) var ownCPU = 0.0, ownGPU = 0.0

    private func ticks() -> [UInt32] {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        _ = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count) }
        }
        return [info.cpu_ticks.0, info.cpu_ticks.1, info.cpu_ticks.2, info.cpu_ticks.3]
    }

    private func cpuSeconds() -> Double {
        var u = rusage()
        getrusage(RUSAGE_SELF, &u)
        return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
    }

    /// The graphics card's own count of how busy it is, 0 to 100.
    private func gpuBusy() -> Double {
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iter) == KERN_SUCCESS else { return 0 }
        defer { IOObjectRelease(iter) }
        var busy = 0
        while case let entry = IOIteratorNext(iter), entry != 0 {
            if let stats = IORegistryEntryCreateCFProperty(entry, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any],
               let u = stats["Device Utilization %"] as? Int { busy = max(busy, u) }
            IOObjectRelease(entry)
        }
        return Double(busy)
    }

    /// `ownGPUms`: the graphics card's time on the wallpaper since the last sample.
    func sample(ownGPUms: Double) {
        let now = CACurrentMediaTime()
        let t = ticks(), cpu = cpuSeconds()
        defer { lastTicks = t; lastOwnCPU = cpu; lastAt = now }
        guard !lastTicks.isEmpty, now > lastAt else { return }
        let d = zip(t, lastTicks).map { Double($0 &- $1) }
        let total = max(1, d.reduce(0, +))
        let allCPU = (d[0] + d[1] + d[3]) / total * 100
        let elapsed = now - lastAt
        ownCPU = (cpu - lastOwnCPU) / elapsed * 100
        ownGPU = ownGPUms / 1000 / elapsed * 100
        // Putting its frames on the screen is the window server's work, not the wallpaper's,
        // but it is the wallpaper that causes it: about as much again as its own, on both.
        othersCPU = max(0, allCPU - ownCPU * 2 / cores)
        othersGPU = max(0, gpuBusy() - ownGPU * 2.5)
    }

    var thermal: ProcessInfo.ThermalState { ProcessInfo.processInfo.thermalState }
    var lowPower: Bool { ProcessInfo.processInfo.isLowPowerModeEnabled }
}

/// Which of the eye's levels to draw at (EyeQuality.levels): the best one that keeps the
/// wallpaper itself under 8% of the CPU and of the GPU, for as much of it as can be seen, and
/// lower as other apps want the Mac. It learns what each level costs on this Mac, so it steps
/// up only to a level that will fit, and comes straight down if it ever does not.
final class Governor {
    static let ceiling = 8.0
    private(set) var level = 2
    /// What each level was seen to cost, per whole screen that can be seen (GPU) and as is (CPU).
    private var gpuCost = [Double?](repeating: nil, count: EyeQuality.levels.count)
    private var cpuCost = [Double?](repeating: nil, count: EyeQuality.levels.count)
    private var heldFor = 0, overFor = 0
    private var lastUp = 0.0

    func decide(load: Load, visible: Double, onBattery: Bool) -> Int {
        let mode = Prefs.performance
        if mode == "full" { level = EyeQuality.full; return level }
        if mode == "lowest" { level = 0; return level }
        let levels = EyeQuality.levels
        // As much as the rest of the Mac leaves: the GPU is never idle on a Mac (it draws
        // every window there is, about a fifth of it at rest), so it has to be busier than the
        // CPU before it counts.
        let top = EyeQuality.full
        let byCPU = load.othersCPU < 30 ? top : load.othersCPU < 50 ? 2 : load.othersCPU < 75 ? 1 : 0
        let byGPU = load.othersGPU < 45 ? top : load.othersGPU < 62 ? 2 : load.othersGPU < 80 ? 1 : 0
        var cap = min(byCPU, byGPU)
        if onBattery { cap = min(cap, 2) }
        if load.lowPower { cap = min(cap, 1) }
        switch load.thermal {
        case .serious: cap = min(cap, 1)
        case .critical: cap = 0
        default: break
        }
        // Learn this level's cost, once it has been drawing a moment.
        let area = max(visible, 0.08)
        heldFor += 1
        if heldFor >= 2 {
            let g = load.ownGPU / area, c = load.ownCPU
            gpuCost[level] = gpuCost[level].map { $0 * 0.7 + g * 0.3 } ?? g
            cpuCost[level] = cpuCost[level].map { $0 * 0.7 + c * 0.3 } ?? c
        }
        // What a level would cost now: as seen, or worked out from this one.
        // A level it has drawn at must fit with room to spare; one it has not is tried if the
        // guess is near enough, and it learns from that (and comes back down if it was wrong).
        func fits(_ l: Int) -> Bool {
            let known = gpuCost[l] != nil
            let g = (gpuCost[l] ?? (gpuCost[level] ?? 0) * levels[l].gpuWeight / levels[level].gpuWeight) * area
            let c = cpuCost[l] ?? (cpuCost[level] ?? 0) * levels[l].cpuWeight / levels[level].cpuWeight
            let room = Governor.ceiling * (known ? 0.9 : 1.05)
            return g < room && c < room
        }
        let set = { (l: Int) in
            if l != self.level { self.level = l; self.heldFor = 0 }
        }
        // Over the ceiling two seconds running: down to the best level that fits.
        if load.ownGPU > Governor.ceiling || load.ownCPU > Governor.ceiling { overFor += 1 } else { overFor = 0 }
        if overFor >= 2 {
            overFor = 0
            var l = level - 1
            while l > 0 && !fits(l) { l -= 1 }
            set(max(0, l))
            return level
        }
        // Otherwise it changes no oftener than every ten seconds: each change of how finely it is
        // drawn shows, and a change back and forth would show twice.
        let now = CACurrentMediaTime()
        if level > cap {
            if now - lastUp > 10 || cap < level - 1 { set(cap); lastUp = now }
            return level
        }
        // Up, one level at a time, when it will fit.
        if level < cap, heldFor >= 3, now - lastUp > 10, fits(level + 1) {
            lastUp = now
            set(level + 1)
        }
        return level
    }
}

/// The desktop's own kind of window: it can never become key or main, so it can never take
/// focus from anything, and it is in no menu, cycle or switcher.
final class WallWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class Wall: NSObject {
    let display: CGDirectDisplayID
    var screen: NSScreen
    let window: WallWindow
    /// The eye, or one of your own (Surfaces.swift).
    let view: Surface
    private(set) var action = Action.keep

    init(screen: NSScreen, paper: Wallpaper?) {
        self.screen = screen
        display = screen.displayID
        view = Surfaces.make(paper, frame: NSRect(origin: .zero, size: screen.frame.size))
        window = WallWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false, screen: screen)
        super.init()
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)))
        // On every Space, never moved by Mission Control or Exposé, never in the window cycle.
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        window.ignoresMouseEvents = true
        window.isExcludedFromWindowsMenu = true
        window.hidesOnDeactivate = false
        window.animationBehavior = .none
        window.isReleasedWhenClosed = false
        window.backgroundColor = .black
        window.hasShadow = false
        window.contentView = view
        window.setFrame(screen.frame, display: false)
        window.orderBack(nil)
        apply()
        NotificationCenter.default.addObserver(self, selector: #selector(occlusion), name: NSWindow.didChangeOcclusionStateNotification, object: window)
    }

    @objc private func occlusion() { view.offScreen = !window.occlusionState.contains(.visible) }

    func fit(_ screen: NSScreen) {
        self.screen = screen
        if window.frame != screen.frame { window.setFrame(screen.frame, display: true) }
    }

    private var freezeTimer: Timer?

    /// Pausing is at once; freezing (giving its memory back) waits until the desktop has stayed
    /// covered a few seconds, so flicking between apps never has it free and rebuild over and
    /// over. Either way it holds still at once.
    func set(_ action: Action) {
        guard action != self.action else { return }
        self.action = action
        freezeTimer?.invalidate()
        freezeTimer = nil
        switch action {
        case .keep: view.setPaused(false)
        case .pause: view.setPaused(true)
        case .stop:
            view.setPaused(true)
            let timer = Timer(timeInterval: 4, repeats: false) { [weak self] _ in
                guard let self, self.action == .stop else { return }
                self.view.freeze()
            }
            RunLoop.main.add(timer, forMode: .common)
            freezeTimer = timer
        }
    }

    func apply() { view.applyPrefs() }

    /// The graphics card's time on it since this was last asked.
    private var gpuCounted = 0.0
    func takeGPUms() -> Double {
        let total = view.gpuTotalMs
        defer { gpuCounted = total }
        return max(0, total - gpuCounted)
    }

    func local(_ p: NSPoint) -> NSPoint { NSPoint(x: p.x - screen.frame.minX, y: screen.frame.maxY - p.y) }

    func close() {
        freezeTimer?.invalidate()
        NotificationCenter.default.removeObserver(self)
        view.freeze()
        window.orderOut(nil)
        window.close()
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID { (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0 }
}

final class Helper: NSObject, NSApplicationDelegate {
    private var walls: [CGDirectDisplayID: Wall] = [:]
    private var lastMove = Date.distantPast
    private var screenKey = ""
    private let load = Load()
    private var baseState = ""
    private static let levelNames = ["60 fps, coarsest", "60 fps, coarse", "60 fps", "60 fps, finer", "60 fps, full Retina"]

    /// Frames that came late in the last second, over every display.
    private var lateFrames = 0

    private func showState() {
        setState(baseState == "Running"
                 ? "Running, \(Helper.levelNames[governor.level]), \(Int((visibleShare * 100).rounded()))% in view, CPU \(String(format: "%.1f", load.ownCPU))%, GPU \(String(format: "%.1f", load.ownGPU))%, \(lateFrames) late frames"
                 : baseState)
    }
    private let governor = Governor()
    private var stateText = ""
    private let me = ProcessInfo.processInfo.processIdentifier

    func applicationDidFinishLaunching(_ note: Notification) {
        // Started at login with Open at login turned off: nothing to do until the library is
        // opened (which starts it again).
        if !Prefs.loginOn && !Prefs.openedThisSession { exit(0) }
        NSApp.setActivationPolicy(.accessory)

        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification,
                     NSWorkspace.didWakeNotification,
                     NSWorkspace.didTerminateApplicationNotification, NSWorkspace.didHideApplicationNotification,
                     NSWorkspace.didUnhideApplicationNotification] {
            ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.evaluateSoon() }
        }
        // A double-clicked eye follows the pointer until you go to another app: any app
        // but the Finder (which is what a click on the desktop brings forward).
        ws.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if app?.bundleIdentifier != "com.apple.finder" { self?.stopFollowing() }
        }
        // Locked, or the displays asleep: nothing to draw for.
        ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.locked = true
            self?.stopFollowing()
            self?.evaluate()
        }
        ws.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.locked = true
            self?.stopFollowing()
            self?.evaluate()
        }
        ws.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.locked = false
            self?.evaluateSoon()
        }
        let dist0 = DistributedNotificationCenter.default()
        dist0.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            self?.locked = true
            self?.stopFollowing()
            self?.evaluate()
        }
        dist0.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            self?.locked = false
            self?.evaluateSoon()
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.screensChanged()
        }
        let dist = DistributedNotificationCenter.default()
        dist.addObserver(forName: IDs.changed, object: nil, queue: .main) { [weak self] _ in self?.settingsChanged() }
        dist.addObserver(forName: IDs.ping, object: nil, queue: .main) { [weak self] _ in self?.announce() }

        NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in self?.press() }
        NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in self?.move() }
        // Windows being maximized, moved and closed send no notification: a look every second
        // and a half, which costs a fraction of a millisecond.
        let timer = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in self?.reloadIfChanged(); self?.evaluateSoon() }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        // What of each display can be seen, four times a second.
        let looking = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.lookAgain() }
        looking.tolerance = 0.05
        RunLoop.main.add(looking, forMode: .common)
        // How hard the rest of the Mac is working, and so how finely to draw.
        let governing = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.govern() }
        governing.tolerance = 0.2
        RunLoop.main.add(governing, forMode: .common)
        screenKey = currentScreenKey()
        evaluate()
    }

    // MARK: Deciding

    private var locked = false
    private var pending: DispatchWorkItem?

    /// After a switch between apps settles: Cmd-Tab held down and flicked through sends one
    /// activation after another, and none of them should cost anything.
    private func evaluateSoon() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.evaluate() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private var onBattery: Bool {
        (IOPSGetProvidingPowerSourceType(nil)?.takeRetainedValue() as String?) == kIOPSBatteryPowerValue
    }

    /// What can be seen of each display, looked at four times a second.
    private var visible: [CGDirectDisplayID: [CGRect]?] = [:]

    /// How much of the screens can be seen, 0 to 1 (all of every one).
    private var visibleShare: Double {
        let shares = walls.values.filter { $0.action == .keep }.map { wall -> Double in
            guard let parts = visible[wall.display] ?? nil else { return 1 }
            return parts.reduce(0) { $0 + $1.width * $1.height }
        }
        return shares.isEmpty ? 0 : shares.reduce(0, +) / Double(shares.count)
    }

    /// Looks again at what can be seen of each display, and gives each its parts to draw. A
    /// display with nothing to be seen is held still (and gives its memory back after a few
    /// seconds); one that comes into view again starts at once.
    private let probe = DispatchQueue(label: "io.github.aloeveraz.engine.probe", qos: .utility)
    private var looking = false
    private func lookAgain() {
        // Asked of the window server on a thread of its own, so a slow answer never holds up a
        // frame; what it says is handed back to the main thread.
        guard !looking, let main = NSScreen.screens.first else { return }
        looking = true
        let screens = NSScreen.screens.map { ($0.displayID, $0.frame) }
        let top = main.frame.maxY, me = self.me
        probe.async { [weak self] in
            let found = Helper.queryWindows(me: me)
            let parts = screens.map { ($0.0, Helper.visibleParts(frame: $0.1, mainTop: top, windows: found)) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.looking = false
                self.windows = found
                self.windowsAt = CACurrentMediaTime()
                var changed = false
                for (id, p) in parts {
                    let was = self.visible[id] ?? nil
                    if (was?.isEmpty == true) != (p?.isEmpty == true) { changed = true }
                    self.visible[id] = .some(p)
                    self.walls[id]?.view.visibleRects = p
                }
                if changed { self.evaluate() }
            }
        }
    }

    /// Puts each display's wallpaper where the rules say it should be now: drawing whatever of
    /// it can be seen, held still where none can, and stopped when paused or locked.
    func evaluate() {
        var base = Action.keep
        if !Prefs.running || locked { base = .stop }
        if onBattery { base = max(base, Prefs.action("onBattery")) }
        var running = 0, frozen = 0
        let paper = currentPaper()
        for screen in NSScreen.screens {
            let id = screen.displayID
            if visible[id] == nil { visible[id] = .some(visibleParts(of: screen)) }
            let hidden = (visible[id] ?? nil)?.isEmpty == true
            let action = hidden ? .stop : base
            let wall = walls[id] ?? { let w = Wall(screen: screen, paper: paper); w.view.quality = EyeQuality.levels[governor.level]; walls[id] = w; return w }()
            wall.fit(screen)
            wall.view.visibleRects = visible[id] ?? nil
            wall.set(action)
            if action == .keep { running += 1 } else { frozen += 1 }
        }
        for (id, wall) in walls where !NSScreen.screens.contains(where: { $0.displayID == id }) {
            wall.close()
            walls[id] = nil
            visible[id] = nil
        }
        baseState = !Prefs.running ? "Paused" : locked ? "Stopped (locked)" : running > 0 ? "Running"
            : base == .keep ? "Held still (nothing of it can be seen)" : "Paused"
        govern()
    }

    /// Once a second (and on any change): what the rest of the Mac wants, and the level every
    /// running display draws at.
    private var sampling = false
    private func govern() {
        let gpu = walls.values.reduce(0) { $0 + $1.takeGPUms() }
        lateFrames = walls.values.reduce(0) { $0 + $1.view.lateFrames }
        walls.values.forEach { $0.view.resetPacing() }
        // The load is read on a thread of its own too (the GPU's count is in the I/O registry).
        guard !sampling else { return }
        sampling = true
        let load = self.load
        probe.async { [weak self] in
            load.sample(ownGPUms: gpu)
            DispatchQueue.main.async {
                guard let self else { return }
                self.sampling = false
                guard self.walls.values.contains(where: { $0.action == .keep }) else { self.showState(); return }
                let level = self.governor.decide(load: load, visible: self.visibleShare, onBattery: self.onBattery)
                for wall in self.walls.values { wall.view.quality = EyeQuality.levels[level] }
                self.showState()
            }
        }
    }

    private func currentScreenKey() -> String {
        NSScreen.screens.map { "\($0.displayID):\($0.frame)" }.joined(separator: "|")
    }

    /// Only a real change of displays changes anything; the Dock, the menu bar and apps
    /// changing what they show leave the wallpaper alone.
    private func screensChanged() {
        let key = currentScreenKey()
        guard key != screenKey else { return }
        screenKey = key
        evaluate()
    }

    private func settingsChanged() {
        Prefs.store.synchronize()
        reloadIfChanged()
        walls.values.forEach { $0.apply() }
        evaluate()
    }

    // MARK: Which wallpaper

    /// The wallpaper the walls were made for, and its files as they were then.
    private var paper: Wallpaper?
    private var paperSignature = ""
    private func currentPaper() -> Wallpaper? {
        if paper == nil { paper = Wallpaper.current(); paperSignature = paper?.signature ?? "" }
        return paper
    }

    /// Another wallpaper chosen, or the chosen one's files changed (a shader saved): the walls
    /// are made again. Looked at with the settings and every second and a half, for a few
    /// microseconds.
    private func reloadIfChanged() {
        let now = Wallpaper.current()
        let signature = now?.signature ?? ""
        guard signature != paperSignature else { return }
        paper = now
        paperSignature = signature
        for wall in walls.values { wall.close() }
        walls = [:]
        evaluate()
    }

    private func stopFollowing() { walls.values.forEach { $0.view.stopFollowing() } }

    private func setState(_ text: String) {
        guard text != stateText else { return }
        stateText = text
        announce()
    }

    private func announce() {
        DistributedNotificationCenter.default().postNotificationName(IDs.state, object: nil, userInfo: ["state": stateText], deliverImmediately: true)
    }

    // MARK: The pointer

    /// Other apps' windows, in the window server's coordinates (from the top left of the main
    /// screen), and whether each is an ordinary window, which hides the desktop under it (the
    /// menu bar, the Dock and their like are see-through and do not). Asking for them is the
    /// dearest thing the helper does: the pointer's moves reuse one look for a quarter of a
    /// second; a click asks afresh.
    private var windows: [(rect: CGRect, hides: Bool)] = []
    private var windowsAt = 0.0
    private func otherWindows(fresh: Bool) -> [(rect: CGRect, hides: Bool)] {
        let now = CACurrentMediaTime()
        if !fresh && now - windowsAt < 0.5 { return windows }
        windowsAt = now
        windows = Helper.queryWindows(me: me)
        return windows
    }

    /// Safe off the main thread.
    static func queryWindows(me: Int32) -> [(rect: CGRect, hides: Bool)] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        return list.compactMap { info in
            if (info[kCGWindowOwnerPID as String] as? Int32) == me { return nil }
            let owner = info[kCGWindowOwnerName as String] as? String
            if owner == "Dock" || owner == "Window Server" { return nil }
            let alpha = info[kCGWindowAlpha as String] as? Double ?? 1
            if alpha < 0.05 { return nil }
            guard let b = info[kCGWindowBounds as String] as? NSDictionary, let rect = CGRect(dictionaryRepresentation: b) else { return nil }
            return (rect, (info[kCGWindowLayer as String] as? Int) == 0 && alpha > 0.5)
        }
    }

    /// The parts of a screen no app's window hides, as fractions of it from its top left: nil
    /// if all of it, empty if none. Worked out on a grid and merged into a few rectangles.
    private func visibleParts(of screen: NSScreen) -> [CGRect]? {
        guard let main = NSScreen.screens.first else { return nil }
        return Helper.visibleParts(frame: screen.frame, mainTop: main.frame.maxY, windows: otherWindows(fresh: false))
    }

    /// Safe off the main thread: worked from the screen's frame and the windows.
    static func visibleParts(frame f: CGRect, mainTop: Double, windows: [(rect: CGRect, hides: Bool)]) -> [CGRect]? {
        let area = CGRect(x: f.minX, y: mainTop - f.maxY, width: f.width, height: f.height)
        let hiding = windows.filter { $0.hides && $0.rect.intersects(area) }.map(\.rect)
        if hiding.isEmpty { return nil }
        let cols = 48, rows = 30
        let tw = area.width / Double(cols), th = area.height / Double(rows)
        var shown = [[Bool]](repeating: [Bool](repeating: false, count: cols), count: rows)
        var all = true, none = true
        for r in 0..<rows {
            for c in 0..<cols {
                let tile = CGRect(x: area.minX + Double(c) * tw, y: area.minY + Double(r) * th, width: tw, height: th).insetBy(dx: 0.5, dy: 0.5)
                let seen = !hiding.contains { $0.contains(tile) }
                shown[r][c] = seen
                if seen { none = false } else { all = false }
            }
        }
        if all { return nil }
        if none { return [] }
        // Runs along each row, and the same runs down the rows merged.
        var rects: [CGRect] = []
        var open: [ClosedRange<Int>: Int] = [:]
        func runs(_ row: [Bool]) -> [ClosedRange<Int>] {
            var out: [ClosedRange<Int>] = [], start: Int?
            for c in 0...cols {
                let on = c < cols && row[c]
                if on, start == nil { start = c }
                if !on, let s = start { out.append(s...(c - 1)); start = nil }
            }
            return out
        }
        for r in 0...rows {
            let now = r < rows ? Set(runs(shown[r])) : []
            for (run, top) in open where !now.contains(run) {
                rects.append(CGRect(x: Double(run.lowerBound) / Double(cols), y: Double(top) / Double(rows),
                                    width: Double(run.count) / Double(cols), height: Double(r - top) / Double(rows)))
                open[run] = nil
            }
            for run in now where open[run] == nil { open[run] = r }
        }
        return rects
    }

    /// Nothing but the desktop under the pointer: no other app's window, the Dock or the menu
    /// bar. The Dock keeps a window over the whole screen that is in nobody's way.
    private func onDesktop(_ p: NSPoint, fresh: Bool = false) -> Bool {
        guard let main = NSScreen.screens.first,
              let screen = NSScreen.screens.first(where: { NSMouseInRect(p, $0.frame, false) }),
              NSMouseInRect(p, screen.visibleFrame, false) else { return false }
        let cg = CGPoint(x: p.x, y: main.frame.maxY - p.y)
        return !otherWindows(fresh: fresh).contains { $0.rect.contains(cg) }
    }

    private func wall(at p: NSPoint) -> Wall? { walls.values.first { NSMouseInRect(p, $0.screen.frame, false) } }

    private func press() {
        guard Prefs.running, Prefs.wakeOnClick else { return }
        let p = NSEvent.mouseLocation
        guard let wall = wall(at: p), onDesktop(p, fresh: true) else { return }
        // A click on the desktop brings the Finder in front, which lets it run; it starts now,
        // not when the Finder has got round to it.
        wall.set(.keep)
        let q = wall.local(p)
        wall.view.press(x: q.x, y: q.y)
    }

    private func move() {
        guard Prefs.followPointer else { return }
        let now = Date()
        guard now.timeIntervalSince(lastMove) > 1.0 / 30 else { return }
        lastMove = now
        let p = NSEvent.mouseLocation
        // Only what it could see: over the desktop, while it runs.
        guard let wall = wall(at: p), wall.action == .keep, onDesktop(p) else { return }
        let q = wall.local(p)
        wall.view.pointer(x: q.x, y: q.y)
    }

}

@main enum HelperMain {
    static let helper = Helper()
    static func main() {
        let app = NSApplication.shared
        app.delegate = helper
        app.run()
    }
}
