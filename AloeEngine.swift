// Aloe Engine: the library, a Wallpaper Engine-style window for choosing and setting up the
// wallpaper. Its preview is the native eye (Eye.swift). It draws nothing on the desktop itself: that is Aloe Engine Wallpaper, the helper
// inside it (Helper.swift), which it starts and tells about changes. Closing the window quits
// the library; the wallpaper carries on.
//
// Build: ./build.sh

import Cocoa
import SwiftUI
import ServiceManagement

final class Model: ObservableObject {
    static let shared = Model()
    let papers = Wallpaper.installed()
    @Published var helperState = "Starting..."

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

    private func save(_ key: String, _ value: Any) {
        Prefs.store.set(value, forKey: key)
        DistributedNotificationCenter.default().postNotificationName(IDs.changed, object: nil, userInfo: nil, deliverImmediately: true)
    }

    static var helperURL: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/Library/LoginItems/Aloe Engine Wallpaper.app") }

    func startHelper() {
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
            Text(paper.title).font(.callout.weight(.medium)).padding(.horizontal, 10).padding(.vertical, 8)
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
    @State private var loginOn = SMAppService.loginItem(identifier: IDs.helper).status == .enabled
    @State private var loginError: String?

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
                    Spacer()
                    Text(model.helperState).font(.caption).foregroundStyle(.secondary)
                    Button { model.running.toggle() } label: {
                        Label(model.running ? "Pause" : "Resume", systemImage: model.running ? "pause.fill" : "play.fill")
                    }
                }
                .padding(16)
                Divider()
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
                }
            }
            .padding(16)
        }
    }

    var settings: some View {
        Form {
            Section("General") {
                Toggle("Open at login", isOn: Binding(get: { loginOn }, set: { on in
                    let service = SMAppService.loginItem(identifier: IDs.helper)
                    do {
                        if on { try service.register() } else { try service.unregister() }
                        UserDefaults.standard.set(true, forKey: "loginChosen")
                        loginError = nil
                    } catch { loginError = error.localizedDescription }
                    loginOn = service.status == .enabled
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
                    LivePreview()
                        .id(paper.id)
                        .frame(height: 190)
                        .background(Color.black)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(paper.title).font(.title3.weight(.semibold))
                        Text("by \(paper.author)").font(.caption).foregroundStyle(.secondary)
                    }
                    Text(paper.description).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if paper.id == model.selected && model.running {
                        Label("On your desktop", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else {
                        Button { model.selected = paper.id; model.running = true } label: { Text("Apply").frame(maxWidth: .infinity) }
                            .controlSize(.large).buttonStyle(.borderedProminent)
                    }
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
                    Text("Click the open eye and it starts and looks at you. Double-click it and it follows the pointer for five to eight seconds.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(16)
            }
        } else {
            Text("No wallpaper selected").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate {
    var window: NSWindow!

    func applicationDidFinishLaunching(_ note: Notification) {
        // The wallpaper starts at login unless you have turned that off (Settings > General).
        let login = SMAppService.loginItem(identifier: IDs.helper)
        if !UserDefaults.standard.bool(forKey: "loginChosen"), login.status != .enabled {
            try? login.register()
        }
        Model.shared.startHelper()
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
            let login = SMAppService.loginItem(identifier: IDs.helper)
            // Registered afresh: macOS ties it to the build's signature, which a rebuild changes.
            if login.status == .enabled { try? login.unregister() }
            try? login.register()
            print(login.status == .enabled ? "Opens at login." : "Could not set it to open at login (status \(login.status.rawValue)).")
            exit(0)
        }
        let app = NSApplication.shared
        app.delegate = delegate
        app.run()
    }
}
