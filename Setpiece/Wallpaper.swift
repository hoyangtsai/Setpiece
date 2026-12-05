import AppKit
import OSLog

private let wallpaperLog = Logger(subsystem: "dev.layoutkeeper.LayoutKeeper", category: "wallpaper")

/// One display's wallpaper as saved with a scene: a picture file and how it's drawn.
struct DisplayWallpaper: Codable, Equatable, Sendable {
    var url: URL
    /// NSImageScaling raw value (fill, fit, stretch, center).
    var scaling: Int?
    var allowClipping: Bool?
    /// sRGB red, green, blue, alpha, for the area a fitted picture doesn't cover.
    var fillColor: [Double]?

    /// Same picture drawn the same way. Paths compare after resolving links.
    func looksLike(_ other: DisplayWallpaper) -> Bool {
        url.resolvingSymlinksInPath().path == other.url.resolvingSymlinksInPath().path
            && scaling == other.scaling && allowClipping == other.allowClipping && fillColor == other.fillColor
    }
}

/// The rules, kept free of AppKit calls so tests can cover them.
enum WallpaperPolicy {
    enum Reading: Equatable {
        /// A picture file that can be set again later.
        case file(URL)
        /// One of macOS's own aerial or dynamic wallpapers: macOS reports a stand-in
        /// still image, and setting that back would replace the moving wallpaper.
        case systemOwn
        /// macOS gave no file.
        case none
    }

    /// Where macOS keeps its own wallpapers. `DefaultDesktop.heic` is the stand-in
    /// reported while an aerial shows; it links into `/System/Library/Wallpapers`.
    static let systemOwnPrefixes = ["/System/Library/Wallpapers/", "/System/Library/CoreServices/DefaultDesktop"]

    /// `resolved` is `url` with links followed (the caller resolves, so tests needn't touch disk).
    static func classify(_ url: URL?, resolved: URL?) -> Reading {
        guard let url else { return .none }
        let paths = [url.path, resolved?.path ?? url.path]
        if paths.contains(where: { path in systemOwnPrefixes.contains { path.hasPrefix($0) } }) { return .systemOwn }
        return .file(url)
    }

    /// A capture replaces the wallpaper of each display attached now and keeps the
    /// rest, so capturing on the laptop alone doesn't forget the desk monitor's.
    static func merged(saved: [String: DisplayWallpaper]?, captured: [String: DisplayWallpaper],
                       capturedDisplays: Set<String>) -> [String: DisplayWallpaper] {
        var result = (saved ?? [:]).filter { !capturedDisplays.contains($0.key) }
        result.merge(captured) { _, new in new }
        return result
    }

    struct Plan: Equatable {
        /// Displays to switch, with their wallpaper.
        var set: [String: DisplayWallpaper] = [:]
        /// Displays whose saved picture file is gone.
        var missing: [String] = []
    }

    /// What a restore changes: each attached display with a saved wallpaper that
    /// isn't showing already. `current` has nil for a display showing macOS's own
    /// wallpaper or none. Displays with nothing saved keep what they show.
    static func plan(saved: [String: DisplayWallpaper], current: [String: DisplayWallpaper?],
                     fileExists: (URL) -> Bool) -> Plan {
        var plan = Plan()
        for (display, showing) in current {
            guard let wanted = saved[display] else { continue }
            if let showing, showing.looksLike(wanted) { continue }
            if fileExists(wanted.url) { plan.set[display] = wanted } else { plan.missing.append(display) }
        }
        plan.missing.sort()
        return plan
    }
}

/// Reading and setting wallpapers through NSWorkspace. Setting one changes the
/// display's current Space only, as System Settings does.
@MainActor
enum Wallpapers {
    private static var screensByID: [String: NSScreen] {
        Dictionary(NSScreen.screens.compactMap { s in DisplaySetup.uuid(of: s).map { ($0, s) } },
                   uniquingKeysWith: { a, _ in a })
    }

    /// What each attached display shows, as saveable wallpapers, plus a note for
    /// each display that can't be saved and why.
    static func read() -> (wallpapers: [String: DisplayWallpaper], displays: Set<String>, notes: [String]) {
        var wallpapers: [String: DisplayWallpaper] = [:]
        var notes: [String] = []
        let screens = screensByID
        for (id, screen) in screens {
            let url = NSWorkspace.shared.desktopImageURL(for: screen)
            switch WallpaperPolicy.classify(url, resolved: url?.resolvingSymlinksInPath()) {
            case .file(let url):
                wallpapers[id] = wallpaper(url, options: NSWorkspace.shared.desktopImageOptions(for: screen) ?? [:])
            case .systemOwn:
                notes.append("\(screen.localizedName): macOS's own wallpaper (aerial or dynamic) has no file to save; set a picture in System Settings › Wallpaper to save one")
            case .none:
                notes.append("\(screen.localizedName): no wallpaper file to save")
            }
        }
        return (wallpapers, Set(screens.keys), notes)
    }

    /// Switches the displays whose saved wallpaper isn't showing. Returns the
    /// display names changed, and notes for any that couldn't be.
    static func apply(_ saved: [String: DisplayWallpaper]) -> (changed: [String], notes: [String]) {
        let screens = screensByID
        let current: [String: DisplayWallpaper?] = screens.mapValues { screen in
            let url = NSWorkspace.shared.desktopImageURL(for: screen)
            guard case .file(let file) = WallpaperPolicy.classify(url, resolved: url?.resolvingSymlinksInPath()) else { return nil }
            return wallpaper(file, options: NSWorkspace.shared.desktopImageOptions(for: screen) ?? [:])
        }
        let plan = WallpaperPolicy.plan(saved: saved, current: current) { FileManager.default.fileExists(atPath: $0.path) }
        var changed: [String] = []
        var notes = plan.missing.map { id in "\(screens[id]?.localizedName ?? id): saved wallpaper file is gone (\(saved[id]?.url.path ?? ""))" }
        for (id, wanted) in plan.set.sorted(by: { $0.key < $1.key }) {
            guard let screen = screens[id] else { continue }
            do {
                try NSWorkspace.shared.setDesktopImageURL(wanted.url, for: screen, options: options(wanted))
                changed.append(screen.localizedName)
            } catch {
                notes.append("\(screen.localizedName): couldn't set wallpaper, \(error.localizedDescription)")
            }
        }
        wallpaperLog.notice("wallpaper: changed \(changed, privacy: .public); notes \(notes, privacy: .public)")
        return (changed, notes)
    }

    nonisolated static func wallpaper(_ url: URL, options: [NSWorkspace.DesktopImageOptionKey: Any]) -> DisplayWallpaper {
        let fill = (options[.fillColor] as? NSColor)?.usingColorSpace(.sRGB).map {
            [$0.redComponent, $0.greenComponent, $0.blueComponent, $0.alphaComponent].map { (Double($0) * 1000).rounded() / 1000 }
        }
        return DisplayWallpaper(url: url,
                                scaling: (options[.imageScaling] as? NSNumber)?.intValue,
                                allowClipping: (options[.allowClipping] as? NSNumber)?.boolValue,
                                fillColor: fill)
    }

    nonisolated static func options(_ w: DisplayWallpaper) -> [NSWorkspace.DesktopImageOptionKey: Any] {
        var o: [NSWorkspace.DesktopImageOptionKey: Any] = [:]
        if let s = w.scaling { o[.imageScaling] = NSNumber(value: s) }
        if let c = w.allowClipping { o[.allowClipping] = NSNumber(value: c) }
        if let f = w.fillColor, f.count == 4 {
            o[.fillColor] = NSColor(srgbRed: f[0], green: f[1], blue: f[2], alpha: f[3])
        }
        return o
    }
}
