import CoreGraphics
import Foundation

/// A window as it was saved. Frames are stored as fractions of one display's
/// visible area, so a layout survives resolution changes on the same display.
struct WindowSnapshot: Codable, Equatable, Sendable {
    var bundleID: String
    var title: String
    var documentURL: URL?
    /// Display UUID string (stable across reboots, unlike CGDirectDisplayID).
    var displayID: String
    /// Origin and size as fractions (0...1) of that display's visible frame, top-left origin.
    var normalizedFrame: CGRect
    /// Position in the app's AX window list when captured (front to back).
    var appIndex: Int
    /// Window server ID. Only valid while the owning app keeps running.
    var windowNumber: CGWindowID?
    /// A Safari or Chrome window's tabs. Optional so scenes saved before tabs still decode.
    var tabs: BrowserTabs? = nil
    /// A starting desk's slot (`PickApps.startingDesk`), not a place you put a window:
    /// restore keeps it clear of the scene bar as the bar is then (`PickApps.deskFit`).
    /// nil for everything else, and once you move it (a capture, a learned layout or
    /// Adjust Layout makes it yours). Optional so older scenes still decode.
    var startingDesk: Bool? = nil
}

/// A saved layout for one display setup (see `DisplaySetup.key`).
struct Layout: Codable, Equatable, Sendable {
    var windows: [WindowSnapshot]
    var capturedAt: Date
    /// The app that was in front at capture; activated again on restore.
    /// Optional so layouts saved before this field still decode.
    var frontmostBundleID: String? = nil
}

/// Which running apps a restore hides: every regular app outside the scene,
/// except Setpiece itself and the apps in Settings › Never Hidden.
enum HidePolicy {
    struct RunningApp: Equatable, Sendable {
        var bundleID: String
        var isRegular: Bool
        var isHidden: Bool
    }

    static func bundleIDsToHide(running: [RunningApp], scene: Set<String>, own: String?,
                                neverHide: Set<String> = []) -> [String] {
        running
            .filter { $0.isRegular && !$0.isHidden && $0.bundleID != own
                && !scene.contains($0.bundleID) && !neverHide.contains($0.bundleID) }
            .map(\.bundleID)
    }

    /// The app to bring forward on restore: the saved frontmost app if it has a
    /// saved window, otherwise the app of the first saved window. Never an app
    /// with no saved window, which would leave nothing on screen to show.
    static func appToActivate(frontmost: String?, windows: [WindowSnapshot]) -> String? {
        if let frontmost, windows.contains(where: { $0.bundleID == frontmost }) { return frontmost }
        return windows.first?.bundleID
    }

    /// The front app to record at capture. The frontmost app is often outside
    /// the scene (a terminal, Setpiece's own menu), so fall back to the
    /// captured app whose window is frontmost on screen.
    /// - Parameter frontToBack: bundle IDs of on-screen windows, front to back.
    static func frontmostSceneApp(frontmost: String?, frontToBack: [String], captured: Set<String>) -> String? {
        if let frontmost, captured.contains(frontmost) { return frontmost }
        return frontToBack.first { captured.contains($0) }
    }
}

struct SavedScene: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var name: String
    var bundleIDs: [String]
    /// SF Symbol shown on the scene's tab; nil shows the name's initial.
    var symbol: String?
    /// A `SceneColor` name tinting the scene's tab, switcher tile and menu item. nil, or
    /// a name this version doesn't know, leaves it untinted: kept as a string so an
    /// unknown name can't fail decoding the scenes file. Optional so older scenes decode.
    var colorName: String?
    var color: SceneColor? { colorName.flatMap(SceneColor.init(rawValue:)) }
    /// Keyed by `DisplaySetup.key`, so a laptop-only layout never overwrites a desk layout.
    var layouts: [String: Layout] = [:]
    /// Set while the scene is asleep: what it had open, for waking it.
    var sleep: SleepState?
    /// A note left for when you come back to this scene.
    var note: SceneNote?
    /// Each display's wallpaper, keyed by display UUID. Optional so older scenes decode.
    var wallpapers: [String: DisplayWallpaper]?
    /// Off: capture doesn't save wallpapers and restore doesn't change them. nil means on.
    var changesWallpaper: Bool?
    var wallpaperEnabled: Bool { changesWallpaper ?? true }
    /// A Shortcut run on the way in (a Focus, Dark Mode, a playlist). Optional so older scenes decode.
    var shortcutName: String?
    /// Restore this scene when a display connects or disconnects. Optional so older scenes decode.
    var displayTrigger: DisplayTrigger?
    /// Files and links opened the first time you come into the scene each day.
    /// Optional so older scenes decode.
    var openItems: [URL]?
    /// When restore last opened them, for the once-a-day rule.
    var openItemsOpenedAt: Date?
    var openItemURLs: [URL] { openItems ?? [] }
    /// Restore this scene on some weekdays at a time of day. Optional so older scenes decode.
    var schedule: SceneSchedule?
    /// Websites (bare domains like "figma.com") that belong to this scene, added from
    /// activity suggestions. Optional so older scenes decode.
    var sites: [String]?
    /// Lay the scene's windows out by style instead of at saved frames, and keep them
    /// tidy while the scene is active. nil: saved frames. Optional so older scenes decode.
    var arrangement: Arrangement?
    /// What switching into this scene does with other apps; nil uses Settings' default.
    /// Optional so older scenes decode.
    var exitPolicy: ExitPolicy?
    /// Sites (http/https URLs) and folders (file URLs) pinned to the scene bar, in the
    /// order added; clicking one opens it (see `ScenePins`). Unlike `openItems`, nothing
    /// opens them on the way in. Optional so older scenes decode.
    var pins: [URL]?
    /// The browser profile this scene keeps to, per browser: bundle ID → Chromium
    /// profile directory ("Profile 1"). Its sites, open items and windows saved without
    /// a profile open there (see `SceneBrowserProfiles`). Optional so older scenes decode.
    var browserProfiles: [String: String]?
    /// The Arc space this scene keeps to: shown in Arc's front window on switching in,
    /// and where its pinned sites open (see `SceneArcSpaces`). Optional so older scenes decode.
    var arcSpace: SceneArcSpace?
    /// The Dia profile this scene keeps to, by name: shown in Dia's front window on
    /// switching in, and where its pinned sites open (see `DiaScripts`). Optional so
    /// older scenes decode.
    var diaProfile: String?

    /// Apps with at least one saved window in any display setup's layout, sorted.
    /// Every layout counts: re-capturing on the laptop alone mustn't drop apps
    /// that only have windows in the desk layout.
    var appsWithSavedWindows: [String] {
        Array(Set(layouts.values.flatMap { $0.windows.map(\.bundleID) })).sorted()
    }
}

/// Adding one running app to a scene without recapturing the scene's other apps.
enum AddApp {
    struct Running: Equatable, Sendable {
        var bundleID: String
        var name: String
        var isRegular: Bool
    }

    struct Choice: Equatable, Identifiable, Sendable {
        var bundleID: String
        var name: String
        var id: String { bundleID }
    }

    /// Regular running apps that aren't in the scene, Setpiece excluded,
    /// one per bundle ID (an app can run twice), sorted by name.
    static func choices(running: [Running], scene: Set<String>, own: String?) -> [Choice] {
        var seen = Set<String>()
        return running
            .filter { $0.isRegular && $0.bundleID != own && !scene.contains($0.bundleID) }
            .filter { seen.insert($0.bundleID).inserted }
            .map { Choice(bundleID: $0.bundleID, name: $0.name.isEmpty ? $0.bundleID : $0.name) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The scene with `bundleID` among its apps and `windows` (that app's windows
    /// now) saved in the layout for `setupKey`. Other apps' saved windows, other
    /// display setups and the saved front app are left as they were. An app with
    /// no windows open still joins the apps, so restore stops hiding it, but no
    /// empty layout is made for a display setup that had none.
    static func adding(_ bundleID: String, windows: [WindowSnapshot], setupKey: String,
                       to scene: SavedScene, now: Date) -> SavedScene {
        var scene = scene
        // Appended, not re-sorted: adding one app leaves the others' order alone.
        if !scene.bundleIDs.contains(bundleID) { scene.bundleIDs.append(bundleID) }
        let ownWindows = windows.filter { $0.bundleID == bundleID }
        if var layout = scene.layouts[setupKey] {
            layout.windows.removeAll { $0.bundleID == bundleID }
            layout.windows += ownWindows
            scene.layouts[setupKey] = layout
        } else if !ownWindows.isEmpty {
            scene.layouts[setupKey] = Layout(windows: ownWindows, capturedAt: now)
        }
        return scene
    }
}

/// Taking one app out of a scene: the Remove App menu.
enum RemoveApp {
    /// The scene's apps (in its app list or with saved windows in any display setup),
    /// sorted by name. `name` gives an app's name; nil shows the bundle ID.
    static func apps(in scene: SavedScene, name: (String) -> String?) -> [AddApp.Choice] {
        var seen = Set<String>()
        return (scene.bundleIDs + scene.appsWithSavedWindows)
            .filter { seen.insert($0).inserted }
            .map { id in AddApp.Choice(bundleID: id, name: name(id).flatMap { $0.isEmpty ? nil : $0 } ?? id) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Whether the scene can lose `bundleID`: any of its apps, its last one too.
    /// A scene with no apps is just empty (an empty list never means "every app").
    static func canRemove(_ bundleID: String, from scene: SavedScene) -> Bool {
        Set(scene.bundleIDs + scene.appsWithSavedWindows).contains(bundleID)
    }

    /// The scene without `bundleID`: out of its app list, its saved windows gone from
    /// every display setup (a setup left with no windows is dropped), no longer the
    /// saved front app, and out of a sleeping scene's record so waking doesn't
    /// relaunch it. Everything else is left as it was. Unchanged when `canRemove` is false.
    static func removing(_ bundleID: String, from scene: SavedScene) -> SavedScene {
        guard canRemove(bundleID, from: scene) else { return scene }
        var scene = scene
        scene.bundleIDs.removeAll { $0 == bundleID }
        for (key, layout) in scene.layouts {
            let kept = without(bundleID, in: layout)
            scene.layouts[key] = kept.windows.isEmpty ? nil : kept
        }
        if var sleep = scene.sleep {
            sleep.runningBundleIDs.removeAll { $0 == bundleID }
            sleep.stillOpen.removeAll { $0 == bundleID }
            sleep.layout = without(bundleID, in: sleep.layout)
            scene.sleep = sleep
        }
        return scene
    }

    private static func without(_ bundleID: String, in layout: Layout) -> Layout {
        var layout = layout
        layout.windows.removeAll { $0.bundleID == bundleID }
        if layout.frontmostBundleID == bundleID { layout.frontmostBundleID = nil }
        return layout
    }

    /// The scene bar's right-click item for one of the scene's app icons.
    struct BarMenuItem: Equatable, Sendable {
        var title: String
        var isEnabled: Bool
        /// Why it's off, shown under it.
        var note: String?
    }

    static func barMenuItem(for bundleID: String, in scene: SavedScene) -> BarMenuItem {
        BarMenuItem(title: "Remove from \(scene.name)", isEnabled: canRemove(bundleID, from: scene))
    }
}

/// Which apps a capture or snapshot reads: nil is every running app (New Scene from
/// Open Windows); a list is just those apps, so an empty list is none. A scene with
/// no apps is empty, not "all apps".
enum AppSelection {
    static func includes(_ bundleID: String, in bundleIDs: [String]?) -> Bool {
        bundleIDs.map { $0.contains(bundleID) } ?? true
    }
}

/// The scene's app list after a capture. Apps already in it stay, with or without
/// windows now: one you added (Add App, Pick Apps, a suggestion) before opening a
/// window mustn't drop out at the next Save Current Layout. Apps the capture found
/// windows for (in any display setup) and the list lacked join at the end, sorted.
/// Remove App is how an app leaves. A new scene's list is empty, so New Scene from
/// Open Windows gets exactly the apps with windows, as before.
enum CapturedApps {
    static func merged(kept: [String], saved: [String]) -> [String] {
        kept + saved.filter { !kept.contains($0) }
    }
}

/// A new scene: empty, so you add its apps (Add App, or a suggestion) rather than
/// getting every open app. New Scene from Open Windows still captures everything.
enum NewScene {
    /// "Scene N" with the first N from the scene count up that no scene has yet.
    static func name(existing: [SavedScene]) -> String {
        let taken = Set(existing.map(\.name))
        var n = existing.count + 1
        while taken.contains("Scene \(n)") { n += 1 }
        return "Scene \(n)"
    }

    static func empty(existing: [SavedScene]) -> SavedScene {
        SavedScene(name: name(existing: existing), bundleIDs: [])
    }
}

/// Where the scene bar puts a scene's apps.
enum SceneBarApps {
    /// The scene's apps in its app list that are running now, most recently opened
    /// first: the ones that get icons (up to the cap). `launchDates` is each running
    /// app's launch date by bundle ID. An app with no date goes after the dated ones,
    /// and ties keep the scene's list order, so the row doesn't shuffle on a refresh.
    /// A quit or removed app's icon leaves the bar.
    static func shown(in scene: SavedScene, running: Set<String>,
                      launchDates: [String: Date] = [:]) -> [String] {
        scene.bundleIDs.filter(running.contains).enumerated()
            .sorted { a, b in
                switch (launchDates[a.element], launchDates[b.element]) {
                case let (x?, y?) where x != y: x > y
                case (_?, nil): true
                case (nil, _?): false
                default: a.offset < b.offset
                }
            }
            .map(\.element)
    }

    /// The scene's apps that aren't running: its app list, then apps known only from
    /// saved windows, once each, in that order. The same apps Remove App can take out,
    /// so a quit app can be removed from the bar too.
    static func quit(in scene: SavedScene, running: Set<String>) -> [String] {
        var seen = Set<String>()
        return (scene.bundleIDs + scene.appsWithSavedWindows)
            .filter { !running.contains($0) && seen.insert($0).inserted }
    }

    struct Row: Equatable, Sendable {
        /// Running apps shown as icons.
        var icons: [String]
        /// Running apps past the cap, listed in the +N menu.
        var more: [String]
        /// Quit apps, listed in the +N menu under Not Running.
        var quit: [String]
        /// Quit apps that aren't installed on this Mac any more: listed under Not Running
        /// too, with a generic icon, so they can still be removed from the bar.
        var missing: [String] = []
        /// Pinned sites and folders shown after the apps, in the order added.
        var pins: [URL] = []
        /// Pins past their own cap, listed in the +N menu under Sites and Folders.
        var morePins: [URL] = []
        /// The N on the +N button; 0 means no button.
        var moreCount: Int { more.count + quit.count + missing.count + morePins.count }
    }

    /// The bar's row. Running apps that aren't installed are left out, since an icon
    /// needs the app; quit apps that aren't installed go to `missing`, so the +N menu
    /// can still offer to remove them.
    /// Running apps come most recently opened first (see `shown`), so the cap keeps
    /// the newest as icons and the oldest go to +N. Quit apps keep `quit`'s order.
    /// Sites and folders have a cap of their own (`maxPins`), so pinning never pushes
    /// an app's icon into +N, and opening apps never pushes a pin out; the first
    /// `maxPins` pins in the order added are shown and the rest go to +N.
    static func row(in scene: SavedScene, running: Set<String>, launchDates: [String: Date] = [:],
                    isInstalled: (String) -> Bool, maxIcons: Int,
                    maxPins: Int = ScenePins.maxShown) -> Row {
        let open = shown(in: scene, running: running, launchDates: launchDates).filter(isInstalled)
        let pins = scene.pins ?? []
        let quit = quit(in: scene, running: running)
        return Row(icons: Array(open.prefix(maxIcons)), more: Array(open.dropFirst(maxIcons)),
                   quit: quit.filter(isInstalled), missing: quit.filter { !isInstalled($0) },
                   pins: Array(pins.prefix(maxPins)), morePins: Array(pins.dropFirst(maxPins)))
    }

    /// How the +N menu lists an app that isn't installed: its last known name, else
    /// its bundle ID, marked as not installed.
    struct MissingEntry: Equatable, Identifiable, Sendable {
        var bundleID: String
        var name: String
        var id: String { bundleID }
        var title: String { "\(name) (not installed)" }
        var note: String { "\(bundleID) isn't on this Mac any more" }
    }

    static func missingEntry(_ bundleID: String, name: String?) -> MissingEntry {
        MissingEntry(bundleID: bundleID, name: name.flatMap { $0.isEmpty ? nil : $0 } ?? bundleID)
    }

    /// The +N button's tooltip: "3 more apps", "2 not running", "1 more site or
    /// folder", or several of these. `quit` counts apps that aren't installed too.
    static func moreHelp(more: Int, quit: Int, pins: Int = 0) -> String {
        [more > 0 ? "\(more) more app\(more == 1 ? "" : "s")" : nil,
         quit > 0 ? "\(quit) not running" : nil,
         pins > 0 ? (pins == 1 ? "1 more site or folder" : "\(pins) more sites and folders") : nil]
            .compactMap { $0 }.joined(separator: ", ")
    }
}

/// Deleting a whole scene, from the scene bar's right-click or the scene's menu.
/// It removes only the scene: no app is quit or hidden.
enum DeleteScene {
    /// The Delete item: the same title in the scene bar and in the menu bar menu.
    struct MenuItem: Equatable, Sendable {
        var title: String
        var isEnabled: Bool
        /// Why it's off, shown under it.
        var note: String?
    }

    /// Any scene can be deleted, active or not, so the item is always on.
    static func menuItem(for scene: SavedScene) -> MenuItem {
        MenuItem(title: "Delete \(scene.name)…", isEnabled: true)
    }

    /// The alert asked before deleting, since the scene's saved layouts go with it.
    struct Confirmation: Equatable, Sendable {
        var message: String
        var info: String
        var deleteButton: String
    }

    static func confirmation(for scene: SavedScene) -> Confirmation {
        Confirmation(message: "Delete \(scene.name)?",
                     info: "Your apps and windows stay as they are. Only the scene is removed.",
                     deleteButton: "Delete")
    }

    /// The active and previous scenes once `id` is gone. Deleting the active scene
    /// leaves no scene active (the bar falls back to its first tab) and keeps the
    /// previous one, so ⌃⌥Z still goes back to it. Deleting the previous scene
    /// clears it, so Previous Scene isn't offered with nowhere to go.
    static func history(_ history: SceneHistory, deleting id: UUID) -> SceneHistory {
        SceneHistory(current: history.current == id ? nil : history.current,
                     previous: history.previous == id ? nil : history.previous)
    }

    /// Held notifications once `id` is gone: the ones waiting for it are dropped,
    /// so the menu's count no longer includes them. One also waiting for another
    /// scene still waits there.
    static func held(_ held: HeldNotifications, deleting id: UUID) -> HeldNotifications {
        var held = held
        held.byScene[id] = nil
        return held
    }
}
