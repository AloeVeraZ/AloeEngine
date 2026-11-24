// Aloe Engine: the library, a Wallpaper Engine-style window for choosing and setting up the
// wallpaper. Its preview is the native eye (Eye.swift). It draws nothing on the desktop itself: that is Aloe Engine Wallpaper, the helper
// inside it (Helper.swift), which it starts and tells about changes. Closing the window quits
// the library; the wallpaper carries on.
//
// Build: ./build.sh

import Cocoa
import SwiftUI
import ServiceManagement
import UniformTypeIdentifiers

final class Model: ObservableObject {
    static let shared = Model()
    @Published private(set) var papers = Wallpaper.installed()
    @Published var helperState = "Starting..."
    /// Something went wrong adding a wallpaper.
    @Published var problem: String?
    /// Bumped when the picked wallpaper's files change, so its preview is made again.
    @Published var previewVersion = 0
    private var signatures: [String: String] = [:]

    @Published var running = Prefs.running { didSet { save("running", running) } }
    @Published var selected = Prefs.selected { didSet { save("selected", selected) } }
    @Published var sleepSeconds = Prefs.store.double(forKey: "sleepSeconds") { didSet { save("sleepSeconds", sleepSeconds) } }
    @Published var wakeOnClick = Prefs.wakeOnClick { didSet { save("wakeOnClick", wakeOnClick) } }
    @Published var followPointer = Prefs.followPointer { didSet { save("followPointer", followPointer) } }
    @Published var performance = Prefs.performance { didSet { save("performance", performance) } }
    @Published var onBattery = Prefs.action("onBattery") { didSet { save("onBattery", onBattery.rawValue) } }

    private init() {
        DistributedNotificationCenter.default().addObserver(forName: IDs.state, object: nil, queue: .main) { [weak self] note in
            if let state = note.userInfo?["state"] as? String { self?.helperState = state }
        }
        DistributedNotificationCenter.default().addObserver(forName: IDs.changed, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.running != Prefs.running else { return }
            self.running = Prefs.running
        }
    }

    /// Looks at the wallpaper folders again (on coming forward, and every second while open).
    func reload() {
        let now = Wallpaper.installed()
        let sigs = Dictionary(now.map { ($0.id, $0.signature) }, uniquingKeysWith: { a, _ in a })
        if sigs != signatures {
            if !signatures.isEmpty, sigs[selected] != signatures[selected] { previewVersion += 1 }
            signatures = sigs
            papers = now
        }
        if !papers.contains(where: { $0.id == selected }) { selected = "aloe-eye" }
    }

    /// Adds each file or folder as a wallpaper of your own; returns the last one added.
    @discardableResult
    func add(_ urls: [URL]) -> Wallpaper? {
        var last: Wallpaper?
        var errors: [String] = []
        for url in urls {
            do { last = try Wallpaper.add(url) } catch { errors.append(error.localizedDescription) }
        }
        problem = errors.isEmpty ? nil : errors.joined(separator: "\n")
        reload()
        return last
    }

    func chooseFiles() -> Wallpaper? {
        let panel = NSOpenPanel()
        panel.title = "Add Wallpapers"
        panel.message = "Choose pictures, videos (mp4, mov, m4v), Metal shaders (.metal) or wallpaper folders."
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        let exts = Wallpaper.imageTypes + Wallpaper.videoTypes + Wallpaper.shaderTypes
        panel.allowedContentTypes = exts.compactMap { UTType(filenameExtension: $0) } + [.folder]
        guard panel.runModal() == .OK else { return nil }
        return add(panel.urls)
    }

    func newShader() -> Wallpaper? {
        do {
            let paper = try Wallpaper.newShader()
            reload()
            NSWorkspace.shared.open(paper.fileURL)
            return paper
        } catch { problem = error.localizedDescription; return nil }
    }

    /// Into the Trash, so it can be got back.
    func delete(_ paper: Wallpaper) {
        guard paper.isUser else { return }
        do { try FileManager.default.trashItem(at: paper.folder, resultingItemURL: nil) } catch { problem = error.localizedDescription }
        reload()
    }

    static func openFolder() {
        try? FileManager.default.createDirectory(at: Wallpaper.userRoot, withIntermediateDirectories: true)
        NSWorkspace.shared.open(Wallpaper.userRoot)
    }

    static func openGuide() {
        if let guide = Bundle.main.url(forResource: "WALLPAPERS", withExtension: "md") {
            NSWorkspace.shared.open([guide], withApplicationAt: URL(fileURLWithPath: "/System/Applications/TextEdit.app"), configuration: NSWorkspace.OpenConfiguration())
        }
    }

    private func save(_ key: String, _ value: Any) {
        Prefs.store.set(value, forKey: key)
        DistributedNotificationCenter.default().postNotificationName(IDs.changed, object: nil, userInfo: nil, deliverImmediately: true)
    }

    static var helperURL: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/Library/LoginItems/Aloe Engine Wallpaper.app") }

    /// The wallpaper is started by launchd, as the login item (LoginItem.ensure), so it carries
    /// on when the library quits. Right after an update the first registration can fail (macOS
    /// still has the old build's signature to hand), so if the wallpaper has not started within
    /// two seconds it is registered again. Only with login turned off is it opened from here.
    func startHelper(tries: Int = 3) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            if !NSRunningApplication.runningApplications(withBundleIdentifier: IDs.helper).isEmpty {
                DistributedNotificationCenter.default().postNotificationName(IDs.ping, object: nil, userInfo: nil, deliverImmediately: true)
            } else if tries > 0 {
                LoginItem.register()
                self.startHelper(tries: tries - 1)
            } else {
                self.openHelperIfNeeded()
            }
        }
    }

    private func openHelperIfNeeded() {
        if NSRunningApplication.runningApplications(withBundleIdentifier: IDs.helper).isEmpty {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            NSWorkspace.shared.openApplication(at: Model.helperURL, configuration: config) { _, _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    DistributedNotificationCenter.default().postNotificationName(IDs.ping, object: nil, userInfo: nil, deliverImmediately: true)
                }
            }
        } else {
            DistributedNotificationCenter.default().postNotificationName(IDs.ping, object: nil, userInfo: nil, deliverImmediately: true)
        }
    }
}

/// The wallpaper's launch agent (Contents/Library/LaunchAgents/io.github.aloeveraz.engine.agent.plist).
/// The wallpaper always runs under it, started by launchd, so it is on the desktop whatever
/// happens to the library: macOS kills a helper inside an app that was started any other way
/// once the app quits. It names the helper by its path inside this copy of the app, so other
/// copies (in Downloads, the Trash, a disk image) never stand in for it, and launchd starts it
/// again if it ever crashes. (Open at login only decides whether it carries on at a login:
/// Prefs.loginOn.) macOS ties the agent to the exact build that registered it, so whenever this
/// build is not the one registered, it is registered afresh.
enum LoginItem {
    static var service: SMAppService { .agent(plistName: IDs.agent + ".plist") }

    /// Where this copy is and which build it is.
    static var build: String {
        let helper = Model.helperURL.appendingPathComponent("Contents/MacOS/AloeEngineWallpaper")
        let made = (try? helper.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate?.timeIntervalSince1970 ?? 0
        let version = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        return "\(Bundle.main.bundlePath)|\(version)|\(Int(made))"
    }

    static func ensure() {
        // 1.0.1 and before ran it as a login item found by its bundle ID: gone.
        let old = SMAppService.loginItem(identifier: IDs.helper)
        if old.status != .notRegistered { try? old.unregister() }
        if service.status != .enabled || Prefs.store.string(forKey: "registeredBuild") != build { register() }
    }

    /// Afresh: any record for another build is dropped first. Registering also starts it.
    @discardableResult
    static func register() -> Error? {
        try? service.unregister()
        do { try service.register() } catch { return error }
        if service.status == .enabled { Prefs.store.set(build, forKey: "registeredBuild") }
        return nil
    }

    /// Gone altogether (`--no-login`, before deleting the app).
    static func unregister() throws {
        try service.unregister()
        Prefs.store.removeObject(forKey: "registeredBuild")
    }
}

// MARK: - Views

/// The wallpaper itself, small: the same native eye as on the desktop. Nobody clicks it, so
/// it wakes itself a few seconds after it falls asleep, from somewhere new.
struct LivePreview: NSViewRepresentable {
    final class Box { var timer: Timer? }
    func makeCoordinator() -> Box { Box() }
    func makeNSView(context: Context) -> EyeView {
        let view = EyeView(frame: NSRect(x: 0, y: 0, width: 308, height: 190))
        // Small and in a window you are looking at: the second level is plenty.
        view.quality = EyeQuality.levels[1]
        view.model.sleepMs = 12000
        var asleepSince = 0.0
        context.coordinator.timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak view] _ in
            guard let view else { return }
            let m = view.model
            guard m.asleep else { asleepSince = 0; return }
            let now = CACurrentMediaTime()
            if asleepSince == 0 { asleepSince = now }
            guard now - asleepSince > 3 else { return }
            asleepSince = 0
            m.press(x: m.width * (0.2 + Double.random(in: 0..<0.6)), y: m.height * (0.2 + Double.random(in: 0..<0.6)))
        }
        return view
    }
    func updateNSView(_ view: EyeView, context: Context) {}
    static func dismantleNSView(_ view: EyeView, coordinator: Box) {
        coordinator.timer?.invalidate()
        view.freeze()
    }
}

/// Your own wallpaper, small, drawn just as on the desktop.
struct SurfacePreview: NSViewRepresentable {
    let paper: Wallpaper
    func makeNSView(context: Context) -> NSView {
        let view = Surfaces.make(paper, frame: NSRect(x: 0, y: 0, width: 308, height: 190))
        view.quality = EyeQuality.levels[1]
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {}
    static func dismantleNSView(_ view: NSView, coordinator: ()) { (view as? Surface)?.freeze() }
}

struct Tile: View {
    let paper: Wallpaper
    let selected: Bool
    let active: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .topTrailing) {
                Group {
                    if let image = paper.preview { Image(nsImage: image).resizable().aspectRatio(contentMode: .fill) } else { Color.black }
                }
                .frame(width: 200, height: 125)
                .clipped()
                if active {
                    Label("Active", systemImage: "checkmark.circle.fill")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(.thinMaterial, in: Capsule())
                        .padding(6)
                }
            }
            HStack {
                Text(paper.title).font(.callout.weight(.medium)).lineLimit(1)
                Spacer()
                Text(paper.kindLabel).font(.caption2).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
        }
        .frame(width: 200)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.1), lineWidth: selected ? 2.5 : 1))
    }
}

struct ActionPicker: View {
    let title: String
    @Binding var value: Action
    let choices: [Action]
    var body: some View {
        Picker(title, selection: $value) { ForEach(choices, id: \.self) { Text($0.label).tag($0) } }
    }
}

struct LibraryView: View {
    @ObservedObject var model = Model.shared
    @State private var picked = Prefs.selected
    @State private var tab = 0
    @State private var loginOn = Prefs.loginOn
    @State private var loginError: String?
    @State private var dropping = false

    var pickedPaper: Wallpaper? { model.papers.first { $0.id == picked } }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    Picker("", selection: $tab) {
                        Text("Installed").tag(0)
                        Text("Settings").tag(1)
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 220)
                    Menu {
                        Button("Add Picture, Video or Shader…") { if let p = model.chooseFiles() { picked = p.id } }
                        Button("New Shader") { if let p = model.newShader() { picked = p.id } }
                        Divider()
                        Button("Open Wallpapers Folder") { Model.openFolder() }
                        Button("How to Make a Wallpaper") { Model.openGuide() }
                    } label: { Label("Add", systemImage: "plus") }
                    .fixedSize()
                    Spacer()
                    Text(model.helperState).font(.caption).foregroundStyle(.secondary)
                    Button { model.running.toggle() } label: {
                        Label(model.running ? "Pause" : "Resume", systemImage: model.running ? "pause.fill" : "play.fill")
                    }
                }
                .padding(16)
                Divider()
                if let problem = model.problem {
                    HStack {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                        Text(problem).font(.caption).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button { model.problem = nil } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    Divider()
                }
                if tab == 0 { library } else { settings }
            }
            .frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            sidebar.frame(width: 340)
        }
        .frame(minWidth: 880, minHeight: 580)
    }

    var library: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 200, maximum: 200), spacing: 16)], alignment: .leading, spacing: 16) {
                ForEach(model.papers) { paper in
                    Tile(paper: paper, selected: paper.id == picked, active: paper.id == model.selected && model.running)
                        .onTapGesture(count: 2) { picked = paper.id; model.selected = paper.id; model.running = true }
                        .onTapGesture { picked = paper.id }
                        .contextMenu {
                            Button("Apply") { picked = paper.id; model.selected = paper.id; model.running = true }
                            if paper.isUser {
                                if paper.kind == .shader { Button("Edit Shader") { NSWorkspace.shared.open(paper.fileURL) } }
                                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([paper.fileURL]) }
                                Divider()
                                Button("Move to Trash", role: .destructive) { model.delete(paper) }
                            }
                        }
                }
                DropTile()
                    .onTapGesture { if let p = model.chooseFiles() { picked = p.id } }
            }
            .padding(16)
        }
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            var urls: [URL] = []
            let group = DispatchGroup()
            for provider in providers {
                group.enter()
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    DispatchQueue.main.async {
                        if let url { urls.append(url) }
                        group.leave()
                    }
                }
            }
            group.notify(queue: .main) { if let p = model.add(urls) { picked = p.id } }
            return true
        }
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8]))
                    .padding(6).allowsHitTesting(false)
            }
        }
    }

    var settings: some View {
        Form {
            Section("General") {
                Toggle("Open at login", isOn: Binding(get: { loginOn }, set: { on in
                    Prefs.store.set(on, forKey: "loginOn")
                    loginOn = on
                    loginError = nil
                    if on, let error = LoginItem.register() { loginError = error.localizedDescription }
                }))
                if let loginError { Text(loginError).font(.caption).foregroundStyle(.red) }
                Text("Only the wallpaper starts at login, as a background helper with nothing on screen but the desktop. This window opens when you want it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                ActionPicker(title: "On battery power", value: $model.onBattery, choices: Action.allCases)
                Picker("Effects", selection: $model.performance) {
                    Text("Adaptive").tag("adaptive")
                    Text("Always full").tag("full")
                    Text("Always lowest").tag("lowest")
                }
            } header: { Text("Performance") } footer: {
                Text("Adaptive draws whatever of the wallpaper can be seen as fluidly as it can, at up to 60 frames a second, and the parts hidden behind windows only now and then. It keeps itself under 8% of the CPU and of the GPU, and goes lower as other apps want the Mac. Where none of it can be seen it holds still and draws nothing.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder var sidebar: some View {
        if let paper = pickedPaper {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Group {
                        if paper.kind == .native { LivePreview() } else { SurfacePreview(paper: paper) }
                    }
                        .id("\(paper.id)#\(model.previewVersion)")
                        .frame(height: 190)
                        .background(Color.black)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(paper.title).font(.title3.weight(.semibold))
                        Text("by \(paper.author)").font(.caption).foregroundStyle(.secondary)
                    }
                    Text(paper.description).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if paper.kind == .shader, let error = ShaderCheck.error(for: paper, version: model.previewVersion) {
                        VStack(alignment: .leading, spacing: 4) {
                            Label("The shader doesn't compile", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).font(.callout.weight(.medium))
                            Text(error).font(.caption.monospaced()).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if paper.id == model.selected && model.running {
                        Label("On your desktop", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else {
                        Button { model.selected = paper.id; model.running = true } label: { Text("Apply").frame(maxWidth: .infinity) }
                            .controlSize(.large).buttonStyle(.borderedProminent)
                    }
                    if paper.isUser {
                        HStack {
                            if paper.kind == .shader { Button("Edit Shader") { NSWorkspace.shared.open(paper.fileURL) } }
                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([paper.fileURL]) }
                        }
                    }
                    if paper.kind == .native { properties }
                }
                .padding(16)
            }
        } else {
            Text("No wallpaper selected").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder var properties: some View {
        Divider()
        Text("Properties").font(.headline)
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Shuts after")
                Spacer()
                Text("\(Int(model.sleepSeconds)) s").monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: $model.sleepSeconds, in: 5...120, step: 1)
            Text("How long the eye stays open without a click on the desktop.").font(.caption).foregroundStyle(.secondary)
        }
        Toggle("Wakes when the desktop is clicked", isOn: $model.wakeOnClick)
        Toggle("Sees the pointer", isOn: $model.followPointer)
        Text("Click the open eye and it starts and looks at you. Double-click it and it follows the pointer until you switch to another app.")
            .font(.caption).foregroundStyle(.secondary)
    }
}

/// The tile after the last one: where to drop or pick your own.
struct DropTile: View {
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "plus.rectangle.on.rectangle").font(.system(size: 28)).foregroundStyle(.secondary)
            Text("Add your own").font(.callout.weight(.medium))
            Text("Drop a picture, video or .metal shader here").font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(10)
        .frame(width: 200, height: 160)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.5))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.2), style: StrokeStyle(lineWidth: 1, dash: [5])))
        .contentShape(Rectangle())
    }
}

/// What the Metal compiler says of a shader wallpaper, remembered until its file changes.
enum ShaderCheck {
    private static var cache: [String: String?] = [:]
    static func error(for paper: Wallpaper, version: Int) -> String? {
        let key = paper.signature
        if let known = cache[key] { return known }
        let source = (try? String(contentsOf: paper.fileURL, encoding: .utf8)) ?? ""
        let error = ShaderSurface.compile(source: source, device: EyeGPU.shared.device).1
        cache[key] = .some(error)
        return error
    }
}

// MARK: - Installing

/// Like most Mac apps downloaded from the web: opened from anywhere but an Applications
/// folder (the disk image, Downloads, or the read-only copy macOS runs a downloaded app from),
/// it asks to move itself to /Applications, then opens from there.
enum Installer {
    static var installed: Bool {
        let path = Bundle.main.bundlePath
        return path.hasPrefix("/Applications/") || path.hasPrefix(NSHomeDirectory() + "/Applications/")
    }

    static func clearQuarantine() {
        let path = Bundle.main.bundlePath
        guard installed, getxattr(path, "com.apple.quarantine", nil, 0, 0, 0) >= 0 else { return }
        let clear = Process()
        clear.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
        clear.arguments = ["-dr", "com.apple.quarantine", path]
        try? clear.run()
        clear.waitUntilExit()
    }

    /// True if it moved and the new copy is starting (this one then quits).
    static func offerToMove() -> Bool {
        guard !installed else { return false }
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Move Aloe Engine to your Applications folder?"
        alert.informativeText = "It needs to be in Applications to run the wallpaper and start at login."
        alert.addButton(withTitle: "Move to Applications")
        alert.addButton(withTitle: "Not Now")
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        do {
            let to = try move()
            let config = NSWorkspace.OpenConfiguration()
            config.createsNewApplicationInstance = true
            NSWorkspace.shared.openApplication(at: to, configuration: config) { _, _ in
                DispatchQueue.main.async { NSApp.terminate(nil) }
            }
            return true
        } catch {
            let failed = NSAlert()
            failed.messageText = "Couldn't move Aloe Engine"
            failed.informativeText = "\(error.localizedDescription)\n\nDrag Aloe Engine into your Applications folder in the Finder instead."
            failed.runModal()
            return false
        }
    }

    private static func move() throws -> URL {
        let fm = FileManager.default
        let from = Bundle.main.bundleURL
        // An older copy's wallpaper is stopped before that copy is replaced.
        for helper in NSRunningApplication.runningApplications(withBundleIdentifier: IDs.helper) { helper.forceTerminate() }
        var lastError: Error?
        for folder in [URL(fileURLWithPath: "/Applications"), URL(fileURLWithPath: NSHomeDirectory() + "/Applications")] {
            let to = folder.appendingPathComponent("Aloe Engine.app")
            do {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                if fm.fileExists(atPath: to.path) { try fm.trashItem(at: to, resultingItemURL: nil) }
                try fm.copyItem(at: from, to: to)
                // You opened it, so macOS needn't ask about the copy again.
                let clear = Process()
                clear.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
                clear.arguments = ["-dr", "com.apple.quarantine", to.path]
                try? clear.run()
                clear.waitUntilExit()
                // The download is put in the Trash, unless it is on the (read-only) disk image
                // or is macOS's own read-only copy of it.
                let path = from.path
                if !path.hasPrefix("/Volumes/"), !path.contains("/AppTranslocation/") {
                    try? fm.trashItem(at: from, resultingItemURL: nil)
                }
                return to
            } catch { lastError = error }
        }
        throw lastError ?? CocoaError(.fileWriteUnknown)
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate {
    var window: NSWindow!

    func applicationDidFinishLaunching(_ note: Notification) {
        // Opened from the disk image or Downloads: it offers to move itself to Applications
        // first, and starts again from there.
        if Installer.offerToMove() { return }
        // You opened it (past macOS's check, if it was downloaded), so its wallpaper helper
        // inside is cleared too; otherwise macOS would ask about that again when it starts.
        Installer.clearQuarantine()
        // The wallpaper starts at login unless you have turned that off (Settings > General).
        // Opened in this login: the wallpaper runs now, even with Open at login turned off.
        Prefs.store.set(Prefs.loginSession, forKey: "openedInSession")
        LoginItem.ensure()
        Model.shared.startHelper()
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in Model.shared.reload() }
        // Your shader saved in an editor shows here (and on the desktop) within a second.
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in Model.shared.reload() }
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 640),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Aloe Engine"
        window.contentViewController = NSHostingController(rootView: LibraryView())
        window.center()
        window.setFrameAutosaveName("Library")
        window.makeKeyAndOrderFront(nil)
        // Opened by you, so it comes forward; never forced over what you are doing.
        NSApp.activate()
    }

    // The library is only a window; the wallpaper is the helper's, and stays.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main enum LibraryMain {
    static let delegate = AppDelegate()
    static func main() {
        // `--login` (build.sh): set the wallpaper to start at login, and nothing else, with no
        // window and nothing in the Dock.
        if CommandLine.arguments.contains("--login") {
            // Registered afresh: macOS ties it to the build's signature, which a rebuild changes.
            LoginItem.register()
            Prefs.store.set(true, forKey: "loginOn")
            let login = LoginItem.service
            print(login.status == .enabled ? "Opens at login." : "Could not set it to open at login (status \(login.status.rawValue)).")
            exit(0)
        }
        // `--no-login`: the wallpaper stops and is no longer a login item at all (before
        // deleting the app).
        if CommandLine.arguments.contains("--no-login") {
            try? LoginItem.unregister()
            Prefs.store.set(false, forKey: "loginOn")
            print("No longer opens at login.")
            exit(0)
        }
        // `--add <file or folder>...`: adds wallpapers of your own from the command line.
        if let i = CommandLine.arguments.firstIndex(of: "--add") {
            var failed = false
            for path in CommandLine.arguments[(i + 1)...] {
                do {
                    let paper = try Wallpaper.add(URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
                    print("Added \(paper.title) (\(paper.kindLabel.lowercased())): \(paper.folder.path)")
                } catch { print("\(path): \(error.localizedDescription)"); failed = true }
            }
            exit(failed ? 1 : 0)
        }
        let app = NSApplication.shared
        app.delegate = delegate
        app.run()
    }
}
