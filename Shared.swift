// What Aloe Engine (the library) and Aloe Engine Wallpaper (the helper that draws on the
// desktop) both need: the settings they share and the wallpapers.

import Cocoa

enum IDs {
    static let app = "io.github.aloeveraz.engine"
    static let helper = "io.github.aloeveraz.engine.wallpaper"
    /// The launch agent that runs the helper (Contents/Library/LaunchAgents/<agent>.plist).
    static let agent = "io.github.aloeveraz.engine.agent"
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
            "followPointer": true, "performance": "adaptive", "loginOn": true,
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
    /// Whether the wallpaper starts when you log in. The wallpaper is always a login item (macOS
    /// kills a helper it started any other way once the library quits), so with this off it is
    /// the wallpaper that stops itself at a login you have not opened the library in.
    static var loginOn: Bool { store.bool(forKey: "loginOn") }
    /// This login: the login window's process, which is new each time you log in.
    static var loginSession: String {
        "\(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.loginwindow").first?.processIdentifier ?? 0)"
    }
    /// The library was opened in this login, so the wallpaper runs whatever loginOn says.
    static var openedThisSession: Bool { store.string(forKey: "openedInSession") == loginSession }
    static func action(_ key: String) -> Action { Action(rawValue: store.string(forKey: key) ?? "") ?? .keep }
}

/// A wallpaper: a folder with a `wallpaper.json` in it (see WALLPAPERS.md). The built-in ones
/// are in the library's Resources/Wallpapers and are replaced by every build; your own are in
/// ~/Library/Application Support/Aloe Engine/Wallpapers, which builds never touch.
struct Wallpaper: Identifiable, Decodable, Hashable {
    enum Kind: String { case native, image, video, shader }
    enum Fit: String { case fill, fit, stretch }

    var id: String
    var title: String
    var author: String
    var description: String
    /// What draws it: the eye (native), a picture, a looping film, or a Metal shader.
    var kind: Kind
    /// The picture, film or shader, in the folder.
    var file: String
    var fit: Fit
    var folder: URL = URL(fileURLWithPath: "/")
    /// Yours (in Application Support), so it can be deleted.
    var isUser = false

    enum CodingKeys: String, CodingKey { case id, title, author, description, type, entry, file, fit }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        author = try c.decodeIfPresent(String.self, forKey: .author) ?? ""
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        // "entry": "native" is how the eye's own json says it.
        let type = try c.decodeIfPresent(String.self, forKey: .type) ?? c.decodeIfPresent(String.self, forKey: .entry) ?? ""
        file = try c.decodeIfPresent(String.self, forKey: .file) ?? ""
        fit = Fit(rawValue: try c.decodeIfPresent(String.self, forKey: .fit) ?? "") ?? .fill
        kind = Kind(rawValue: type) ?? Wallpaper.kind(ofFile: file) ?? .native
    }

    var fileURL: URL { folder.appendingPathComponent(file) }
    var preview: NSImage? {
        if let image = NSImage(contentsOf: folder.appendingPathComponent("preview.png")) { return image }
        return kind == .image ? NSImage(contentsOf: fileURL) : nil
    }
    var kindLabel: String {
        if kind == .image, (file as NSString).pathExtension.lowercased() == "gif" { return "GIF" }
        return ["native": "Built in", "image": "Picture", "video": "Video", "shader": "Shader"][kind.rawValue]!
    }

    /// Changes whenever its files do, so the helper knows to load it afresh.
    var signature: String {
        let dates = [folder.appendingPathComponent("wallpaper.json"), fileURL].map {
            ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate?.timeIntervalSince1970 ?? 0)
        }
        return "\(id)|\(folder.path)|\(dates)"
    }

    static let imageTypes = ["png", "jpg", "jpeg", "heic", "heif", "tif", "tiff", "gif", "bmp", "webp"]
    static let videoTypes = ["mp4", "mov", "m4v"]
    static let shaderTypes = ["metal"]
    static func kind(ofFile name: String) -> Kind? {
        let ext = (name as NSString).pathExtension.lowercased()
        if imageTypes.contains(ext) { return .image }
        if videoTypes.contains(ext) { return .video }
        if shaderTypes.contains(ext) { return .shader }
        return nil
    }

    /// The wallpapers live in the library app's Resources/Wallpapers; the helper sits inside
    /// it, in Contents/Library/LoginItems.
    static var root: URL? {
        var bundle = Bundle.main.bundleURL
        if Bundle.main.bundleIdentifier == IDs.helper {
            bundle = bundle.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        }
        return bundle.appendingPathComponent("Contents/Resources/Wallpapers", isDirectory: true)
    }

    /// Yours: kept apart from the app, so rebuilding it never loses them.
    static var userRoot: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("Aloe Engine/Wallpapers", isDirectory: true)
    }

    static func load(_ folder: URL, user: Bool) -> Wallpaper? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("wallpaper.json")),
              var paper = try? JSONDecoder().decode(Wallpaper.self, from: data) else { return nil }
        paper.folder = folder
        paper.isUser = user
        if paper.id.isEmpty || user { paper.id = (user ? "user." : "") + folder.lastPathComponent }
        if paper.title.isEmpty { paper.title = folder.lastPathComponent }
        // Only the built-in eye may be native; anything else needs a file it can draw.
        if paper.kind == .native { return user ? nil : paper }
        guard FileManager.default.fileExists(atPath: paper.fileURL.path) else { return nil }
        return paper
    }

    static func installed() -> [Wallpaper] {
        let fm = FileManager.default
        func scan(_ root: URL?, user: Bool) -> [Wallpaper] {
            guard let root, let folders = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return [] }
            return folders.compactMap { load($0, user: user) }
        }
        return scan(root, user: false).sorted { $0.title < $1.title }
            + scan(userRoot, user: true).sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    /// The one the desktop should show: the chosen one, or the eye if that has gone.
    static func current() -> Wallpaper? {
        let all = installed()
        return all.first { $0.id == Prefs.selected } ?? all.first { $0.id == "aloe-eye" } ?? all.first
    }

    // MARK: Adding your own

    enum ImportError: LocalizedError {
        case unsupported(String), noWallpaperJSON
        var errorDescription: String? {
            switch self {
            case .unsupported(let name): return "\(name) isn't a GIF, a picture, a video (mp4, mov, m4v) or a Metal shader (.metal)."
            case .noWallpaperJSON: return "That folder has no wallpaper.json in it, or it doesn't name a file the folder has."
            }
        }
    }

    /// A new, unused folder in your wallpapers, named after `name`.
    static func newFolder(named name: String) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: userRoot, withIntermediateDirectories: true)
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-"))
        var slug = name.lowercased().replacingOccurrences(of: " ", with: "-").unicodeScalars.filter { allowed.contains($0) }.map(String.init).joined()
        if slug.isEmpty { slug = "wallpaper" }
        var folder = userRoot.appendingPathComponent(slug)
        var n = 2
        while fm.fileExists(atPath: folder.path) { folder = userRoot.appendingPathComponent("\(slug)-\(n)"); n += 1 }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Adds a picture, a video, a .metal shader or a whole wallpaper folder to your wallpapers,
    /// as a copy (the original is left where it is). Returns the new wallpaper.
    @discardableResult
    static func add(_ source: URL) throws -> Wallpaper {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        _ = fm.fileExists(atPath: source.path, isDirectory: &isDir)
        if isDir.boolValue {
            guard fm.fileExists(atPath: source.appendingPathComponent("wallpaper.json").path) else { throw ImportError.noWallpaperJSON }
            let folder = try newFolder(named: source.lastPathComponent)
            try fm.removeItem(at: folder)
            try fm.copyItem(at: source, to: folder)
            guard let paper = load(folder, user: true) else { try? fm.removeItem(at: folder); throw ImportError.noWallpaperJSON }
            return paper
        }
        guard let kind = kind(ofFile: source.lastPathComponent) else { throw ImportError.unsupported(source.lastPathComponent) }
        let title = source.deletingPathExtension().lastPathComponent
        let folder = try newFolder(named: title)
        let file = "wallpaper." + source.pathExtension.lowercased()
        do {
            try fm.copyItem(at: source, to: folder.appendingPathComponent(file))
            try writeJSON(to: folder, title: title, type: kind, file: file,
                          description: source.pathExtension.lowercased() == "gif" ? "An animated GIF." : ["image": "A picture.", "video": "A looping video, without sound.", "shader": "A Metal shader."][kind.rawValue]!)
        } catch { try? fm.removeItem(at: folder); throw error }
        return load(folder, user: true)!
    }

    /// A new shader wallpaper from the starter, to open and edit.
    @discardableResult
    static func newShader() throws -> Wallpaper {
        let folder = try newFolder(named: "My Shader")
        try starterShader.write(to: folder.appendingPathComponent("wallpaper.metal"), atomically: true, encoding: .utf8)
        try writeJSON(to: folder, title: "My Shader", type: .shader, file: "wallpaper.metal",
                      description: "A shader of your own. Edit wallpaper.metal; it reloads when you save.")
        return load(folder, user: true)!
    }

    static func writeJSON(to folder: URL, title: String, type: Kind, file: String, description: String) throws {
        let json: [String: Any] = ["title": title, "author": NSFullUserName(), "description": description, "type": type.rawValue, "file": file, "fit": "fill"]
        let data = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: folder.appendingPathComponent("wallpaper.json"))
    }

    static let starterShader = """
    // A shader wallpaper. Aloe Engine calls wallpaper() for every pixel, 60 times a second.
    // Save this file and the desktop and the library's preview reload it.
    //
    //   uv           where this pixel is, 0...1 from the top left
    //   in.resolution  the size drawn at, in pixels
    //   in.time        seconds since it started
    //   in.mouse       the pointer, 0...1 from the top left (while it is over the desktop)
    //   in.click       where the desktop was last clicked, 0...1
    //   in.clickAge    seconds since that click (large if never)
    //
    // Return the colour, red, green, blue (0...1); alpha is ignored. See WALLPAPERS.md.

    float4 wallpaper(float2 uv, constant AloeInput& in) {
        float aspect = in.resolution.x / max(in.resolution.y, 1.0);
        float2 p = (uv - 0.5) * float2(aspect, 1.0);
        float t = in.time * 0.25;

        // Slow purple plasma.
        float v = sin(p.x * 3.0 + t) + sin(p.y * 4.0 - t * 1.3) + sin(length(p) * 6.0 - t * 2.0);
        float3 colour = float3(0.25, 0.05, 0.45) + 0.18 * float3(sin(v), sin(v + 2.0), sin(v + 4.0));

        // A ring spreading out from the last click.
        float2 c = (in.click - 0.5) * float2(aspect, 1.0);
        float ring = in.clickAge * 0.6;
        float wave = exp(-pow((length(p - c) - ring) * 18.0, 2.0)) * exp(-in.clickAge * 1.5);
        colour += float3(0.6, 0.35, 0.9) * wave;

        // A soft glow under the pointer.
        float2 m = (in.mouse - 0.5) * float2(aspect, 1.0);
        colour += float3(0.25, 0.1, 0.4) * exp(-length(p - m) * 6.0);

        return float4(colour, 1.0);
    }
    """
}
