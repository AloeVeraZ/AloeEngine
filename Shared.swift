// What Aloe Engine (the library) and Aloe Engine Wallpaper (the helper that draws on the
// desktop) both need: the settings they share and the wallpapers.

import Cocoa

enum IDs {
    static let app = "io.github.aloeveraz.engine"
    static let helper = "io.github.aloeveraz.engine.wallpaper"
    /// The library tells the helper its settings changed.
    static let changed = Notification.Name("io.github.aloeveraz.engine.changed")
    /// The library asks the helper how it is; the helper answers with `state`.
    static let ping = Notification.Name("io.github.aloeveraz.engine.ping")
    static let state = Notification.Name("io.github.aloeveraz.engine.state")
}

/// What happens to the wallpaper in a given situation, mildest first.
enum Action: String, CaseIterable, Comparable {
    case keep, pause, stop
    /// Pause and freeze both hold the last frame still on the desktop; freezing also gives
    /// back everything the eye was drawn with.
    var label: String { ["keep": "Keep running", "pause": "Pause", "stop": "Freeze (free memory)"][rawValue]! }
    static func < (a: Action, b: Action) -> Bool { allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)! }
}

/// Both apps read and write the same defaults domain, the library's.
struct Prefs {
    static let store: UserDefaults = {
        // The library's own domain; the helper reads it by name (a suite cannot be the app's own).
        let d = Bundle.main.bundleIdentifier == IDs.app ? UserDefaults.standard : UserDefaults(suiteName: IDs.app)!
        d.register(defaults: [
            "running": true, "selected": "aloe-eye", "sleepSeconds": 20.0, "wakeOnClick": true,
            "followPointer": true, "performance": "adaptive",
            "onBattery": Action.keep.rawValue,
        ])
        return d
    }()
    static var running: Bool { store.bool(forKey: "running") }
    static var selected: String { store.string(forKey: "selected") ?? "aloe-eye" }
    static var sleepMs: Int { Int(store.double(forKey: "sleepSeconds") * 1000) }
    static var wakeOnClick: Bool { store.bool(forKey: "wakeOnClick") }
    static var followPointer: Bool { store.bool(forKey: "followPointer") }
    /// "adaptive" (full on the desktop, less as other apps want more), "full" or "lowest".
    static var performance: String { store.string(forKey: "performance") ?? "adaptive" }
    static func action(_ key: String) -> Action { Action(rawValue: store.string(forKey: key) ?? "") ?? .keep }
}

struct Wallpaper: Identifiable, Decodable, Hashable {
    let id: String
    let title: String
    let author: String
    let description: String
    let entry: String
    var folder: URL = URL(fileURLWithPath: "/")

    enum CodingKeys: String, CodingKey { case id, title, author, description, entry }

    var preview: NSImage? { NSImage(contentsOf: folder.appendingPathComponent("preview.png")) }

    /// The wallpapers live in the library app's Resources/Wallpapers; the helper sits inside
    /// it, in Contents/Library/LoginItems.
    static var root: URL? {
        var bundle = Bundle.main.bundleURL
        if Bundle.main.bundleIdentifier == IDs.helper {
            bundle = bundle.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        }
        return bundle.appendingPathComponent("Contents/Resources/Wallpapers", isDirectory: true)
    }

    static func installed() -> [Wallpaper] {
        guard let root, let folders = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return [] }
        return folders.compactMap { folder in
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("wallpaper.json")),
                  var paper = try? JSONDecoder().decode(Wallpaper.self, from: data) else { return nil }
            paper.folder = folder
            return paper
        }.sorted { $0.title < $1.title }
    }
}
