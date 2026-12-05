import AppKit

/// A Chromium profile as `Local State` lists it.
struct BrowserProfile: Equatable, Sendable {
    /// The folder under the browser's user-data directory, and what
    /// `--profile-directory` takes: "Default", "Profile 1".
    var directory: String
    /// The name shown for it, then other names Chrome may show instead
    /// (the signed-in account's names), most likely first.
    var names: [String]
    /// `is_omitted_from_profile_list`: hidden from the browser's own profile menu,
    /// so not offered as a scene's profile.
    var omitted = false
}

/// Chrome's AppleScript doesn't say which profile a window belongs to, but with
/// more than one profile its window titles end with the profile's name
/// ("Inbox - Google Chrome - Work"), and `Local State` maps names to directories.
/// Brave and Edge keep the same file in their own folders.
enum ChromiumProfiles {
    /// `Local State`, relative to ~/Library/Application Support.
    static func localStatePath(_ kind: BrowserKind) -> String? {
        switch kind {
        case .chrome: "Google/Chrome/Local State"
        case .brave: "BraveSoftware/Brave-Browser/Local State"
        case .edge: "Microsoft Edge/Local State"
        case .safari, .arc, .finder: nil
        }
    }

    /// Reads `Local State` (read only); empty when it can't be read.
    static func load(_ kind: BrowserKind) -> [BrowserProfile] {
        guard let relative = localStatePath(kind),
              let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
              let data = try? Data(contentsOf: support.appending(path: relative))
        else { return [] }
        return parse(localState: data)
    }

    /// `profile.info_cache` maps each directory to its details. Ordered as the
    /// browser's profile menu (`profile.profiles_order`), the rest by directory.
    static func parse(localState data: Data) -> [BrowserProfile] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let profile = root["profile"] as? [String: Any],
              let cache = profile["info_cache"] as? [String: Any]
        else { return [] }
        let order = profile["profiles_order"] as? [String] ?? []
        let profiles = cache.compactMap { directory, value -> BrowserProfile? in
            guard let info = value as? [String: Any] else { return nil }
            var names: [String] = []
            for key in ["name", "gaia_given_name", "gaia_name", "shortcut_name"] {
                if let n = info[key] as? String, !n.isEmpty, !names.contains(n) { names.append(n) }
            }
            return BrowserProfile(directory: directory, names: names,
                                  omitted: info["is_omitted_from_profile_list"] as? Bool ?? false)
        }
        func rank(_ p: BrowserProfile) -> Int { order.firstIndex(of: p.directory) ?? Int.max }
        return profiles.sorted { (rank($0), $0.directory) < (rank($1), $1.directory) }
    }

    static let separators = [" - ", " – ", " — "]

    /// The profile directory a window title belongs to. With one profile Chrome adds
    /// no name, so that profile it is. Otherwise the title must end with a profile's
    /// name after a dash (optionally followed by the browser's name); the longest
    /// name wins, and a tie between two profiles is no answer rather than a guess.
    static func profile(forTitle rawTitle: String, among profiles: [BrowserProfile], appName: String) -> String? {
        if profiles.count == 1 { return profiles[0].directory }
        // Edge writes "Microsoft\u{200B} Edge" in titles.
        var title = rawTitle.replacingOccurrences(of: "\u{200B}", with: "")
        for sep in separators where title.hasSuffix(sep + appName) {
            title.removeLast(sep.count + appName.count)
            break
        }
        // Longer names first, then a profile's own name over an account name.
        var best: (length: Int, primary: Int)?
        var directories = Set<String>()
        for p in profiles {
            for (i, name) in p.names.enumerated()
            where separators.contains(where: { title.hasSuffix($0 + name) }) {
                let key = (length: name.count, primary: i == 0 ? 1 : 0)
                if best == nil || key > best! {
                    best = key
                    directories = [p.directory]
                } else if key == best! {
                    directories.insert(p.directory)
                }
            }
        }
        return directories.count == 1 ? directories.first : nil
    }

    /// Arguments for `/usr/bin/open` that open `urls` in a new window of `profile`.
    /// `-n` starts a new instance, which hands the command line to the running
    /// browser (or becomes it); `--profile-directory` picks the profile.
    static func openArguments(_ kind: BrowserKind, profile directory: String, urls: [String]) -> [String] {
        ["-n", "-b", kind.rawValue, "--args", "--profile-directory=\(directory)", "--new-window"] + urls
    }

    /// Arguments for `/usr/bin/open` that open `urls` in `profile` as a link would:
    /// a tab in that profile's window, or a new window when it has none. `-g` leaves
    /// the browser in the background (open items open without taking focus).
    static func openLinkArguments(_ kind: BrowserKind, profile directory: String, urls: [String],
                                  background: Bool) -> [String] {
        (background ? ["-g"] : []) + ["-n", "-b", kind.rawValue, "--args", "--profile-directory=\(directory)"] + urls
    }
}

/// The browser profile a scene keeps to: its windows come out on that profile, and its
/// sites open in it. Setpiece does it for Chrome, Brave and Edge, whose profiles `Local
/// State` lists: the scene's sites (pins and open items) open in that profile, and so
/// do windows restore opens that were saved without one. A window saved in a profile
/// still reopens in its own. The rules are pure so they can be tested.
enum SceneBrowserProfiles {
    /// Browsers a scene can name a profile for, in menu order.
    static let browsers: [BrowserKind] = BrowserKind.allCases.filter(\.isChromium)

    /// One browser's entry in a scene's menu: the profiles its own menu shows.
    struct Browser: Equatable, Sendable {
        var kind: BrowserKind
        var profiles: [BrowserProfile]
    }

    /// The profiles offered for a scene: those the browser's own profile menu lists.
    static func choices(_ profiles: [BrowserProfile]) -> [BrowserProfile] {
        profiles.filter { !$0.omitted }
    }

    /// A browser gets a menu when it's installed and has more than one profile to
    /// pick, or when the scene already names one (so it can be seen and cleared).
    static func showsMenu(installed: Bool, choices: Int, chosen: String?) -> Bool {
        installed && (choices > 1 || chosen != nil)
    }

    /// The name a profile goes by in the menu; nil when it's gone.
    static func name(of directory: String, among profiles: [BrowserProfile]) -> String? {
        profiles.first { $0.directory == directory }.map { $0.names.first ?? $0.directory }
    }

    /// What a scene's menu says about a profile that's no longer there.
    static func goneMessage(_ kind: BrowserKind, directory: String) -> String {
        "\(kind.appName) has no profile called \(directory) now. Pick another, or Any Profile."
    }

    /// Which profile restore opens a missing window in, and a note when it can't use
    /// the one it wanted. The window's own saved profile wins; a window saved without
    /// one (or in a profile that's gone) opens in the scene's; with neither, nil: the
    /// browser picks (whichever profile was used last).
    struct WindowProfile: Equatable, Sendable {
        var profile: String?
        var note: String?
    }

    static func forWindow(saved: String?, sceneDefault: String?, available: [String]) -> WindowProfile {
        let scene = sceneDefault.flatMap { available.contains($0) ? $0 : nil }
        if let saved {
            if available.contains(saved) { return WindowProfile(profile: saved) }
            if let scene {
                return WindowProfile(profile: scene,
                                     note: "profile \(saved) is gone, window opened in the scene's profile \(scene)")
            }
            return WindowProfile(profile: nil, note: "profile \(saved) is gone, window opened in the current profile")
        }
        if let sceneDefault, scene == nil {
            return WindowProfile(profile: nil,
                                 note: "the scene's profile \(sceneDefault) is gone, window opened in the current profile")
        }
        return WindowProfile(profile: scene)
    }

    /// Where a scene's link opens.
    struct LinkTarget: Equatable, Sendable {
        var kind: BrowserKind
        var profile: String
    }

    /// The browser and profile a scene's link (http or https) opens in: the default
    /// browser when the scene names one of its profiles; otherwise the first browser,
    /// in menu order, the scene names a profile for (the scene keeps to it, so its
    /// sites go there). A profile that's gone, or a browser that isn't installed
    /// (`available` empty), doesn't count. nil: open the link as usual.
    static func target(for url: URL, defaultBrowser: String?, chosen: [String: String]?,
                       available: (BrowserKind) -> [String]) -> LinkTarget? {
        guard let chosen, !chosen.isEmpty,
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) else { return nil }
        let preferred = defaultBrowser.flatMap(BrowserKind.init(bundleID:)).map { [$0] } ?? []
        for kind in preferred + browsers where kind.isChromium {
            if let profile = chosen[kind.rawValue], available(kind).contains(profile) {
                return LinkTarget(kind: kind, profile: profile)
            }
        }
        return nil
    }
}

/// Opens a scene's links in the browser profile it keeps to.
@MainActor
enum SceneBrowserOpener {
    static func isInstalled(_ kind: BrowserKind) -> Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: kind.rawValue) != nil
    }

    /// The installed Chromium browsers, each with the profiles a scene can pick.
    static func browsers() -> [SceneBrowserProfiles.Browser] {
        SceneBrowserProfiles.browsers.filter(isInstalled).map {
            .init(kind: $0, profiles: SceneBrowserProfiles.choices(ChromiumProfiles.load($0)))
        }
    }

    static func target(for url: URL, chosen: [String: String]?) -> SceneBrowserProfiles.LinkTarget? {
        guard let chosen, !chosen.isEmpty else { return nil }
        let defaultBrowser = NSWorkspace.shared.urlForApplication(toOpen: url).flatMap { Bundle(url: $0)?.bundleIdentifier }
        return SceneBrowserProfiles.target(for: url, defaultBrowser: defaultBrowser, chosen: chosen) { kind in
            isInstalled(kind) ? ChromiumProfiles.load(kind).map(\.directory) : []
        }
    }

    /// Opens `url` in the scene's profile. nil when the scene keeps to no profile it
    /// can use, so the caller opens it as usual; otherwise where it went, and the
    /// failure if `open` failed. A browser that was hidden is shown.
    static func open(_ url: URL, chosen: [String: String]?, background: Bool)
        async -> (target: SceneBrowserProfiles.LinkTarget, failure: Browsers.Failure?)? {
        guard let target = target(for: url, chosen: chosen) else { return nil }
        let failure = await Browsers.open(ChromiumProfiles.openLinkArguments(
            target.kind, profile: target.profile, urls: [url.absoluteString], background: background))
        if failure == nil {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: target.kind.rawValue)
            where app.isHidden {
                app.unhide()
            }
        }
        return (target, failure)
    }
}

/// A scene's windows come out on its profile: switching into a scene that
/// keeps to a Chrome, Brave or Edge profile brings that profile's windows out and
/// minimizes (never closes) the browser's windows on other profiles, as `FinderTidy`
/// does for other scenes' Finder windows. The scene's saved windows come back
/// "whatever their profile", so they're never minimized here. A window's profile is
/// read from its title (`ChromiumProfiles.profile(forTitle:)`), no AppleScript needed;
/// a window whose profile can't be told is left alone. The rules are pure so they can
/// be tested.
enum SceneBrowserWindows {
    struct Window: Equatable, Sendable {
        /// The profile directory, from the title; nil when it can't be told.
        var profile: String?
        var isMinimized: Bool
        /// One of the scene's saved windows (this restore matched it).
        var isSaved: Bool
    }

    struct Plan: Equatable, Sendable {
        var minimize: [Int] = []
        var unminimize: [Int] = []
        /// No window is on the profile: open one.
        var openWindow = false
    }

    /// Only when the browser stays visible for the scene (it's one of the scene's
    /// apps, or Never Hidden) and the policy isn't Leave Alone, as `FinderTidy`.
    /// Otherwise the exit policy hides the browser as a whole, or leaves it be.
    static func shouldRun(policy: ExitPolicy, browser: String, sceneApps: Set<String>,
                          neverHide: Set<String>) -> Bool {
        policy != .leave && (sceneApps.contains(browser) || neverHide.contains(browser))
    }

    /// Un-minimize: minimized windows on the profile, and minimized saved windows on
    /// any profile. Minimize: open windows on another known profile that aren't saved
    /// windows. Windows whose profile is unknown are left alone. A new window opens
    /// only when every window's profile is known and none is on the scene's profile
    /// (so an unreadable title never opens a window on each switch).
    static func plan(_ windows: [Window], profile: String) -> Plan {
        var plan = Plan()
        for (i, w) in windows.enumerated() {
            if w.profile == profile || w.isSaved {
                if w.isMinimized { plan.unminimize.append(i) }
            } else if w.profile != nil, !w.isMinimized {
                plan.minimize.append(i)
            }
        }
        plan.openWindow = !windows.contains { $0.profile == nil || $0.profile == profile }
        return plan
    }

    /// Whether the browser has to be unhidden for the scene's windows to show.
    static func showsWindows(_ windows: [Window], plan: Plan, profile: String) -> Bool {
        plan.openWindow || windows.contains { $0.profile == profile || $0.isSaved }
    }

    /// `/usr/bin/open` arguments for an empty window on the profile, in the background
    /// so the scene's front app keeps focus.
    static func newWindowArguments(_ kind: BrowserKind, profile directory: String) -> [String] {
        ["-g"] + ChromiumProfiles.openArguments(kind, profile: directory, urls: [])
    }

    /// One line for last-run.json; nil when nothing changed.
    static func summary(minimized: Int, restored: Int, opened: Bool, profile: String) -> String? {
        var parts: [String] = []
        if restored > 0 { parts.append("\(restored) window\(restored == 1 ? "" : "s") brought back") }
        if minimized > 0 { parts.append("\(minimized) window\(minimized == 1 ? "" : "s") of other profiles minimized") }
        if opened { parts.append("a window opened") }
        return parts.isEmpty ? nil : "profile \(profile): " + parts.joined(separator: ", ")
    }
}

extension LayoutEngine {
    /// Switching in: each Chromium browser the scene keeps to a profile brings that
    /// profile's windows out and minimizes its other profiles' windows
    /// (`SceneBrowserWindows`), and Arc shows the scene's space (`SceneArcSpaces`).
    /// Runs from `focusScene`, so not under Leave Alone; browsers that aren't running
    /// aren't launched for it.
    func keepBrowsersToScene(_ scene: SavedScene, report: inout Report) async {
        let sceneApps = Set(scene.bundleIDs)
        for kind in SceneBrowserProfiles.browsers {
            guard let chosen = scene.browserProfiles?[kind.rawValue],
                  SceneBrowserWindows.shouldRun(policy: exitPolicy, browser: kind.rawValue,
                                                sceneApps: sceneApps, neverHide: neverHiddenApps),
                  let app = NSRunningApplication.runningApplications(withBundleIdentifier: kind.rawValue).first
            else { continue }
            let profiles = ChromiumProfiles.load(kind)
            guard profiles.contains(where: { $0.directory == chosen }) else {
                report.notes.append("\(kind.rawValue): the scene's profile \(chosen) is gone, windows left as they are")
                continue
            }
            let live = LiveWindows.of(app)
            let windows = live.map { w in
                SceneBrowserWindows.Window(
                    profile: ChromiumProfiles.profile(forTitle: w.title, among: profiles, appName: kind.appName),
                    isMinimized: w.element.isMinimized, isSaved: restoredWindows.contains(w.element))
            }
            let plan = SceneBrowserWindows.plan(windows, profile: chosen)
            if app.isHidden, SceneBrowserWindows.showsWindows(windows, plan: plan, profile: chosen) { app.unhide() }
            var restored = 0, minimized = 0, opened = false
            for i in plan.unminimize where live[i].element.set(minimized: false) { restored += 1 }
            for i in plan.minimize where live[i].element.set(minimized: true) { minimized += 1 }
            if plan.openWindow {
                if let f = await Browsers.open(SceneBrowserWindows.newWindowArguments(kind, profile: chosen)) {
                    report.notes.append("\(kind.rawValue): couldn't open a window in profile \(chosen), \(f)")
                } else {
                    opened = true
                }
            }
            if let line = SceneBrowserWindows.summary(minimized: minimized, restored: restored, opened: opened, profile: chosen) {
                report.browserWindows.append("\(kind.rawValue): \(line)")
            }
        }
        focusArcSpace(scene, sceneApps: sceneApps, report: &report)
        focusDiaProfile(scene, sceneApps: sceneApps, report: &report)
    }

    /// Shows the scene's Arc space in Arc's front window (a window opens if Arc has none).
    private func focusArcSpace(_ scene: SavedScene, sceneApps: Set<String>, report: inout Report) {
        guard let space = scene.arcSpace,
              SceneBrowserWindows.shouldRun(policy: exitPolicy, browser: ArcScripts.bundleID,
                                            sceneApps: sceneApps, neverHide: neverHiddenApps),
              !NSRunningApplication.runningApplications(withBundleIdentifier: ArcScripts.bundleID).isEmpty
        else { return }
        switch Browsers.run(SceneArcSpaces.focusScript(space)) {
        case .success(let out):
            if SceneArcSpaces.found(out) {
                report.browserWindows.append("\(ArcScripts.bundleID): showing space \(space.title)")
            } else {
                report.notes.append("\(ArcScripts.bundleID): \(SceneArcSpaces.goneMessage(space.title))")
            }
        case .failure(let f):
            report.notes.append("\(ArcScripts.bundleID): couldn't show the scene's space, \(f)")
        }
    }
}
