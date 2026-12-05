import Foundation
import Observation

/// What switching into a scene does with the apps outside it, chosen
/// per scene. The scene you switch into decides: its own choice,
/// or the default in Settings › General when it has none.
enum ExitPolicy: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Hide every regular app outside the scene (Setpiece's behaviour before this setting).
    case hide
    /// Quit the apps of other scenes after a cancellable countdown; hide the rest.
    case quit
    /// Do nothing to other apps (and don't bring the scene forward).
    case leave

    var id: Self { self }

    var title: String {
        switch self {
        case .hide: "Hide"
        case .quit: "Quit"
        case .leave: "Leave Alone"
        }
    }

    /// The global default. `exitPolicy` wins when it holds a known value; otherwise
    /// the older `hideOtherApps` bool decides (absent or true: hide, false: leave).
    static func resolve(stored: String?, hideOtherApps: Bool?) -> ExitPolicy {
        if let stored, let policy = ExitPolicy(rawValue: stored) { return policy }
        return hideOtherApps == false ? .leave : .hide
    }

    /// The scene's override, else the default.
    static func effective(scene: ExitPolicy?, default global: ExitPolicy) -> ExitPolicy {
        scene ?? global
    }

    /// A `policy=` URL value: hide, quit, leave, or default (clears the override).
    /// nil when the value is none of those.
    static func urlValue(_ value: String?) -> Override? {
        switch value?.lowercased() {
        case "default": .useDefault
        case let v?: ExitPolicy(rawValue: v).map(Override.set)
        case nil: nil
        }
    }

    enum Override: Equatable, Sendable {
        case useDefault
        case set(ExitPolicy)
        var policy: ExitPolicy? {
            if case .set(let p) = self { return p }
            return nil
        }
    }
}

/// What a switch does to each running app, given the policy. Pure, so tests cover the rules.
enum ExitPlanner {
    struct Plan: Equatable, Sendable {
        /// Hidden as the scene comes forward.
        var hide: [String] = []
        /// Quit once the countdown ends (they stay visible until then, so a
        /// "save changes?" dialog can be seen). Cancelling hides them instead.
        var quit: [String] = []
    }

    /// Apps never quit, whatever the policy: Finder (macOS relaunches it, and
    /// quitting it closes every Finder window). Setpiece itself is `own`.
    static let neverQuit: Set<String> = [BrowserKind.finder.rawValue]

    /// - Parameters:
    ///   - scene: the apps of the scene being switched into; never touched.
    ///   - otherScenesApps: apps of every other scene. Quit only quits these, since
    ///     restoring their scene brings them back; an app in no scene is hidden instead.
    ///   - neverHide: Settings › Never Hidden; never hidden and never quit.
    static func plan(policy: ExitPolicy, running: [HidePolicy.RunningApp], scene: Set<String>,
                     otherScenesApps: Set<String>, own: String?, neverHide: Set<String>) -> Plan {
        switch policy {
        case .leave:
            return Plan()
        case .hide:
            return Plan(hide: HidePolicy.bundleIDsToHide(running: running, scene: scene, own: own, neverHide: neverHide))
        case .quit:
            var seen = Set<String>()
            let outside = running.filter {
                $0.isRegular && $0.bundleID != own && !scene.contains($0.bundleID)
                    && !neverHide.contains($0.bundleID) && seen.insert($0.bundleID).inserted
            }
            let quit = outside.map(\.bundleID).filter { otherScenesApps.contains($0) && !neverQuit.contains($0) }
            let quitSet = Set(quit)
            let hide = outside.filter { !$0.isHidden && !quitSet.contains($0.bundleID) }.map(\.bundleID)
            return Plan(hide: hide, quit: quit)
        }
    }

    /// Apps of every scene except `target`.
    static func otherScenesApps(_ scenes: [SavedScene], target: SavedScene.ID) -> Set<String> {
        Set(scenes.filter { $0.id != target }.flatMap(\.bundleIDs))
    }

    /// Which scenes to mark asleep after a quit, and with which of the quit apps, so
    /// restoring them wakes them with what they had open. Scenes already asleep keep
    /// the state they have.
    static func scenesToPutToSleep(quit: [String], scenes: [SavedScene],
                                   target: SavedScene.ID) -> [(id: SavedScene.ID, apps: [String])] {
        scenes.compactMap { scene in
            guard scene.id != target, scene.sleep == nil else { return nil }
            let apps = quit.filter(scene.bundleIDs.contains)
            return apps.isEmpty ? nil : (scene.id, apps)
        }
    }
}

/// Row 5's other half: Finder can't be hidden for one scene without hiding the
/// scene's own Finder windows, so other scenes' Finder windows are minimized instead
/// (never closed), and this scene's minimized ones come back.
enum FinderTidy {
    struct Window: Equatable, Sendable {
        /// The folders the window's tabs show; nil when they couldn't be read.
        var folders: [String]?
        var isMinimized: Bool
    }

    struct Plan: Equatable, Sendable {
        var minimize: [Int] = []
        var unminimize: [Int] = []
        /// Every window that's the scene's, minimized or not.
        var owned: [Int] = []
    }

    /// Folders that are the scene's: those of its saved Finder windows, over every
    /// display setup, and its pinned folders (the scene bar's), all normalized. A
    /// Finder window showing any of them is the scene's, wherever it was opened from.
    static func folders(of scene: SavedScene) -> Set<String> {
        savedFolders(of: scene).union(pinnedFolders(of: scene))
    }

    /// Folders of a scene's saved Finder windows, over every display setup, normalized.
    static func savedFolders(of scene: SavedScene) -> Set<String> {
        Set(scene.layouts.values.flatMap(\.windows)
            .filter { $0.bundleID == BrowserKind.finder.rawValue }
            .flatMap { $0.tabs?.urls ?? [] }
            .map { normalizedFolder($0) })
    }

    /// The scene's pinned folders, normalized.
    static func pinnedFolders(of scene: SavedScene) -> Set<String> {
        Set(ScenePins.folders(in: scene).map { normalizedFolder(ScenePins.path(of: $0)) })
    }

    /// One form for a folder however it's written: a POSIX path as Finder's
    /// AppleScript gives it ("/Users/me/Work/"), a saved path, a "~/Work" path, or a
    /// file URL string. "~" expands to `home`, "." and ".." go, and so does a trailing
    /// slash ("/" stays "/"). Nothing on disk is read (symlinks aren't resolved).
    /// Like TabMatching, a "#" is kept, since it can be part of a folder's name.
    static func normalizedFolder(_ folder: String, home: String = NSHomeDirectory()) -> String {
        var p = folder
        if p.hasPrefix("file://"), let url = URL(string: p), url.isFileURL {
            p = url.path(percentEncoded: false)
        }
        if p == "~" || p.hasPrefix("~/") { p = home + p.dropFirst() }
        guard p.hasPrefix("/") else {
            while p.hasSuffix("/") { p.removeLast() }
            return p
        }
        return ScenePins.path(of: URL(filePath: p))
    }

    /// Which scenes a Finder window showing these folders belongs to: every scene
    /// one of whose folders (saved or pinned) it shows, in the scenes' order.
    static func owners(of windowFolders: [String], in scenes: [SavedScene]) -> [SavedScene.ID] {
        let shown = Set(windowFolders.map { normalizedFolder($0) })
        return scenes.filter { !folders(of: $0).isDisjoint(with: shown) }.map(\.id)
    }

    /// The one scene a window is with: the active scene when it's one of the owners
    /// (a folder two scenes share goes with whichever of them is active, so it's never
    /// minimized while either is), else the first owner in the scenes' order; nil
    /// when no scene has its folders. `plan` decides the same way.
    static func owner(of windowFolders: [String], active: SavedScene.ID?, in scenes: [SavedScene]) -> SavedScene.ID? {
        let owners = owners(of: windowFolders, in: scenes)
        if let active, owners.contains(active) { return active }
        return owners.first
    }

    static func folders(ofScenesOtherThan target: SavedScene.ID, in scenes: [SavedScene]) -> Set<String> {
        scenes.filter { $0.id != target }.reduce(into: Set<String>()) { $0.formUnion(folders(of: $1)) }
    }

    /// The apps that make Finder stay visible for `shouldRun`: the scene's own, plus
    /// Finder when the scene has pinned folders, since their windows are the scene's
    /// even if Finder isn't one of its apps.
    static func tidyApps(of scene: SavedScene) -> Set<String> {
        var apps = Set(scene.bundleIDs)
        if !ScenePins.folders(in: scene).isEmpty { apps.insert(BrowserKind.finder.rawValue) }
        return apps
    }

    /// What the exit policy hides, less Finder when the scene has a Finder window of
    /// its own open (a pinned folder's, say, with Finder not among the scene's apps):
    /// hiding Finder would hide that window too. Other scenes' windows are minimized instead.
    static func hiding(_ hide: [String], sceneOwnsWindow: Bool) -> [String] {
        sceneOwnsWindow ? hide.filter { $0 != BrowserKind.finder.rawValue } : hide
    }

    /// Only when Finder stays visible for the scene (it's in the scene, or never
    /// hidden), the policy isn't Leave Alone, and some scene has Finder folders.
    static func shouldRun(policy: ExitPolicy, sceneApps: Set<String>, neverHide: Set<String>,
                          sceneFolders: Set<String>, otherFolders: Set<String>) -> Bool {
        let finder = BrowserKind.finder.rawValue
        return policy != .leave && (sceneApps.contains(finder) || neverHide.contains(finder))
            && !(sceneFolders.isEmpty && otherFolders.isEmpty)
    }

    /// A window is the scene's when any of its folders is one of the scene's (saved
    /// or pinned), even if another scene has that folder too.
    /// Minimize: open windows that aren't the scene's and show another scene's folder.
    /// Un-minimize: minimized windows that are the scene's. Windows whose folders
    /// couldn't be read, or that belong to no scene, are left alone.
    static func plan(_ windows: [Window], sceneFolders: Set<String>, otherFolders: Set<String>) -> Plan {
        var plan = Plan()
        for (i, w) in windows.enumerated() {
            guard let folders = w.folders?.map({ normalizedFolder($0) }), !folders.isEmpty else { continue }
            let isScenes = folders.contains(where: sceneFolders.contains)
            if isScenes {
                plan.owned.append(i)
                if w.isMinimized { plan.unminimize.append(i) }
            } else if !w.isMinimized, folders.contains(where: otherFolders.contains) {
                plan.minimize.append(i)
            }
        }
        return plan
    }

    /// Opening a pinned folder from the bar: the window to bring forward instead of
    /// opening another, or nil to open a new one. Only a window whose showing folder
    /// (its front tab, listed first) is the folder counts, since bringing a window
    /// forward doesn't switch its tab; an open window beats a minimized one, and the
    /// frontmost of those wins.
    static func windowToReuse(for folder: String, among windows: [Window]) -> Int? {
        let wanted = normalizedFolder(folder)
        let showing = windows.indices.filter { i in
            windows[i].folders?.first.map { normalizedFolder($0) } == wanted
        }
        return showing.first { !windows[$0].isMinimized } ?? showing.first
    }

    /// The folders open in Finder, any tab of any window, minimized or not, for the
    /// scene bar's dot. Windows whose folders couldn't be read add nothing.
    static func openFolders(_ windows: [Window]) -> Set<String> {
        Set(windows.flatMap { $0.folders ?? [] }.map { normalizedFolder($0) })
    }
}

/// The folders open in Finder as of the last time Setpiece read Finder's windows
/// anyway (a switch that tidies Finder, or opening a pinned folder), for the dot
/// under a pinned folder in the scene bar. Never polled: closing a Finder window
/// shows only at the next of those reads.
@MainActor
@Observable
final class OpenFinderFolders {
    static let shared = OpenFinderFolders()
    /// Normalized (`FinderTidy.normalizedFolder`).
    private(set) var folders: Set<String> = []

    func update(_ windows: [FinderTidy.Window]) {
        let open = FinderTidy.openFolders(windows)
        if open != folders { folders = open }
    }

    func insert(_ folder: String) {
        folders.insert(FinderTidy.normalizedFolder(folder))
    }

    func isOpen(_ folder: URL) -> Bool {
        folders.contains(FinderTidy.normalizedFolder(ScenePins.path(of: folder)))
    }
}

/// What started an action that might quit apps (a sleep, or a restore under the
/// Quit exit policy). Only `.link` is held back by Settings › Let links quit apps.
enum ActionSource: String, Codable, Sendable {
    /// Setpiece's own menu, scene bar, hotkeys, switcher, suggestion cards,
    /// and a scene's own schedule or display trigger.
    case app
    /// A `setpiece://` link, which any app, script or web page can open.
    case link
    /// A Shortcuts, Siri or Spotlight action (App Intents). Not a link: it runs
    /// only from a shortcut you built or a phrase you said, and the action says
    /// what it does. A shortcut that opens a `setpiece://` URL is a `.link`.
    case shortcuts
}

/// Settings › General › Links › Let links quit apps. Pure, so tests cover the rule.
enum LinkQuitPolicy {
    /// Whether an action started from `source` may quit apps.
    static func mayQuitApps(source: ActionSource, linksMayQuitApps: Bool) -> Bool {
        source != .link || linksMayQuitApps
    }

    /// Where the switch is, for status lines and last-run.json.
    static let settingPath = "Settings › General › Let links quit apps"

    static func leftRunningNote(_ count: Int) -> String {
        "\(count) app\(count == 1 ? "" : "s") left running: links may not quit apps (turn on \(settingPath))"
    }
}
