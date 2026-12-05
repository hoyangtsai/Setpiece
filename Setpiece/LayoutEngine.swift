import AppKit
import OSLog

private let log = Logger(subsystem: "dev.layoutkeeper.LayoutKeeper", category: "engine")

@MainActor
final class LayoutEngine {
    let observer: WindowObserver
    /// What this restore does with apps outside the scene (the scene's choice or
    /// Settings' default). Leave Alone also skips bringing the scene forward.
    var exitPolicy: ExitPolicy = .hide
    /// The slot order the last restore arranged windows in, for the tidier to keep.
    private(set) var lastArrangedOrder: [AXUIElement] = []
    /// The windows this restore matched to saved ones: they come back whatever their
    /// browser profile (`SceneBrowserWindows`).
    private(set) var restoredWindows: Set<AXUIElement> = []
    /// Bundle IDs restore never hides or quits (Settings › Never Hidden).
    var neverHiddenApps: Set<String> = []
    /// Apps of the other scenes: the only ones the Quit policy quits.
    var otherScenesApps: Set<String> = []
    /// Folders of the other scenes' saved Finder windows, normalized (`FinderTidy`).
    var otherScenesFinderFolders: Set<String> = []
    /// Told when Setpiece starts (true) and stops (false) moving windows itself,
    /// in a restore or an arrangement, so learning layouts ignores those moves.
    var movingWindows: (Bool) -> Void = { _ in }
    /// The scene bar's strip on a display now (`PickApps.deskBarStrip` with the live
    /// bar), which starting-desk slots are kept clear of at restore (`PickApps.deskFit`).
    var deskBarStrip: (Display) -> CGFloat = { _ in 0 }

    init(observer: WindowObserver) {
        self.observer = observer
    }

    // MARK: Capture

    /// Saves the windows of the scene's apps under the current display setup's key;
    /// with `everything`, the windows of every regular app instead (New Scene from
    /// Open Windows). A scene with no apps captures nothing: an empty app list means
    /// no apps, never "all apps".
    /// Returns notes about browsers whose tabs couldn't be read.
    @discardableResult
    func capture(into scene: inout SavedScene, everything: Bool = false) -> [String] {
        let displays = DisplaySetup.current()
        var (layout, notes) = snapshot(bundleIDs: everything ? nil : scene.bundleIDs, displays: displays)
        scene.layouts[DisplaySetup.key(displays)] = layout
        if scene.wallpaperEnabled {
            notes += useCurrentWallpaper(in: &scene)
        }
        // The scene's apps keep the ones already chosen, windows or not (see
        // `CapturedApps`); apps with captured windows join them.
        // An empty capture keeps the old list rather than emptying the scene.
        if !layout.windows.isEmpty {
            scene.bundleIDs = CapturedApps.merged(kept: scene.bundleIDs, saved: scene.appsWithSavedWindows)
        }
        let name = scene.name
        log.info("captured \(layout.windows.count) windows for \(name, privacy: .public); front app \(layout.frontmostBundleID ?? "none", privacy: .public)")
        return notes
    }

    /// Saves what each attached display shows as the scene's wallpaper, keeping
    /// saved wallpapers of displays not attached now. Returns notes for displays
    /// whose wallpaper can't be saved (macOS's own aerials, say).
    @discardableResult
    func useCurrentWallpaper(in scene: inout SavedScene) -> [String] {
        let (current, displays, notes) = Wallpapers.read()
        scene.wallpapers = WallpaperPolicy.merged(saved: scene.wallpapers, captured: current, capturedDisplays: displays)
        return notes
    }

    /// The open windows of `bundleIDs` (every regular app when nil; none when empty)
    /// as a layout, with browser tabs, without saving it anywhere. Sleep uses this too.
    func snapshot(bundleIDs: [String]?, displays: [Display]) -> (Layout, notes: [String]) {
        let apps = runningApps(bundleIDs)
        var snapshots: [WindowSnapshot] = []
        var notes: [String] = []
        for app in apps {
            var live = LiveWindows.of(app)
            if let kind = BrowserKind(bundleID: app.bundleIdentifier ?? "") {
                let failure: Browsers.Failure?
                (live, failure) = Browsers.withTabs(live, kind: kind)
                if let failure { notes.append("\(kind.rawValue): \(kind.itemName) not saved, \(failure)") }
            }
            for w in live where !w.element.isMinimized {
                guard let display = DisplaySetup.display(for: w.frame, in: displays) else { continue }
                snapshots.append(WindowSnapshot(
                    bundleID: w.bundleID, title: w.title, documentURL: w.documentURL,
                    displayID: display.id,
                    normalizedFrame: w.frame.normalized(in: display.visibleFrame),
                    appIndex: w.appIndex, windowNumber: w.windowNumber,
                    tabs: w.browser.flatMap(BrowserScripts.savedTabs)))
            }
        }
        let front = HidePolicy.frontmostSceneApp(
            frontmost: NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
            frontToBack: WindowServer.frontToBackBundleIDs(),
            captured: Set(snapshots.map(\.bundleID)))
        return (Layout(windows: snapshots, capturedAt: .now, frontmostBundleID: front), notes)
    }

    // MARK: Restore

    struct WindowResult: Codable, Sendable {
        var app: String
        var title: String
        var matchedBy: String
        var plan: FramePlan
        var before: CGRect
        var target: CGRect
        var after: CGRect?
        /// Browser windows: "5 tabs, 2 reopened".
        var tabs: String?
        /// Placed by the scene's arrangement instead of its saved frame: "columns 2/3".
        var arranged: String? = nil
    }

    struct Report: Codable, Sendable {
        var placed = 0
        var unchanged = 0
        var unmatched = 0
        var windows: [WindowResult] = []
        var unmatchedWindows: [String] = []
        var activated: String?
        var hidden: [String] = []
        /// Saved tabs that were missing from a matched browser window and opened in it.
        var tabsReopened = 0
        /// Saved browser windows that matched no open window and were opened with their tabs.
        var browserWindowsOpened = 0
        /// Browsers whose tabs couldn't be read or restored, and why.
        var notes: [String] = []
        /// The scene was asleep: it was restored from what it had open at sleep.
        var woke = false
        /// The on-the-way-in Shortcut, when one ran.
        var shortcut: ShortcutRun?
        /// Displays whose wallpaper was switched to the scene's.
        var wallpapersChanged: [String] = []
        /// Apps a wake launched though they had no window to restore.
        var relaunched: [String] = []
        /// A newer restore started before this one finished.
        var cancelled = false
        /// The scene's files and links: what opened, what was missing, or why
        /// nothing did. nil when the scene has none.
        var openItems: OpenItemsRun?
        /// Displays laid out by the scene's arrangement instead of saved frames.
        var arranged: [ArrangeResult]?
        /// The exit policy this restore used: hide, quit or leave.
        var exitPolicy: ExitPolicy?
        /// Quit policy: other scenes' apps the countdown will quit (filled in at once).
        var quitPending: [String] = []
        /// After the countdown: apps that quit, and apps that were asked but stayed open
        /// (an unsaved document, say). Never force-quit.
        var quit: [String] = []
        var stillOpen: [String] = []
        var freedBytes: UInt64 = 0
        /// The countdown was cancelled (Cancel, Esc, setpiece://cancel): nothing
        /// quit, and the apps were hidden instead.
        var quitCancelled = false
        /// Scenes marked asleep because their apps were quit; restoring one wakes it.
        var scenesPutToSleep: [String] = []
        /// Finder windows minimized because they show another scene's folders, and
        /// this scene's minimized ones brought back. Each entry is the window's folders.
        var finderMinimized: [String] = []
        var finderRestored: [String] = []
        /// What switching in did for the browser profiles and Arc space the scene keeps
        /// to: windows brought back, other profiles' windows minimized, a space shown.
        var browserWindows: [String] = []
    }

    /// A matched window on an arranged display, placed once every app is in.
    struct PendingArrange {
        var element: AXUIElement
        var displayID: String
        var saved: WindowSnapshot
        var matchedBy: String
    }

    /// How long to wait for an app's missing windows. An app that was already
    /// running has its windows now; whatever is missing was closed and won't appear.
    nonisolated static func windowWait(appWasRunning: Bool) -> Duration {
        appWasRunning ? .milliseconds(750) : .seconds(6)
    }

    /// After asking an app to open documents, wait this long for their windows.
    nonisolated static let documentWait: Duration = .seconds(3)

    /// Cooperatively cancellable: when the calling task is cancelled it stops
    /// between apps and skips activating and hiding, so a newer restore owns the screen.
    /// `comingBack`: switching in from another scene, or waking it. Only then does
    /// the scene's on-the-way-in Shortcut run, and its open items if they haven't
    /// opened yet today (`now` is when that day is judged).
    func restore(_ scene: SavedScene, comingBack: Bool = true, now: Date = .now) async -> Report {
        movingWindows(true)
        defer { movingWindows(false) }
        let displays = DisplaySetup.current()
        // A sleeping scene wakes with what it had open when it went to sleep.
        guard let layout = SleepPolicy.layoutToRestore(scene, displayKey: DisplaySetup.key(displays)) else {
            log.info("no layout for this display setup")
            // Still a wake: a scene put to sleep with nothing open has no windows to bring back.
            var empty = Report()
            empty.woke = scene.sleep != nil
            // Still coming into the scene: its files and links open all the same.
            if !Task.isCancelled { await openItems(of: scene, comingBack: comingBack, now: now, report: &empty) }
            return empty
        }
        var report = Report()
        report.woke = scene.sleep != nil
        lastArrangedOrder = []
        restoredWindows = []
        let arrangedDisplays = Set(displays.map(\.id).filter { scene.arrangement(forDisplay: $0) != nil })
        var pending: [PendingArrange] = []
        report.exitPolicy = exitPolicy
        // This scene's Finder windows that an earlier switch minimized come back
        // first, so they're placed like any other window.
        tidyFinder(scene, unminimize: true, report: &report)
        // Wallpaper first: it's instant, and the scene looks like itself while windows move.
        if scene.wallpaperEnabled, let saved = scene.wallpapers, !saved.isEmpty {
            let (changed, notes) = Wallpapers.apply(saved)
            report.wallpapersChanged = changed
            report.notes += notes
        }
        // On the way in: the scene's Shortcut runs alongside the restore.
        let shortcut: Task<ShortcutRun, Never>? = scene.shortcutName.flatMap { name in
            guard comingBack, !name.isEmpty else { return nil }
            return Task { await ShortcutRunner.run(name) }
        }
        for bundleID in SleepPolicy.appsToRelaunch(scene, windows: layout.windows) where !Task.isCancelled {
            if await launchIfNeeded(bundleID) != nil { report.relaunched.append(bundleID) }
        }
        for (bundleID, saved) in Dictionary(grouping: layout.windows, by: \.bundleID) {
            if Task.isCancelled { break }
            guard let (app, wasRunning) = await launchIfNeeded(bundleID) else {
                report.unmatched += saved.count
                continue
            }
            var leftovers = await place(saved, app: app, displays: displays,
                                        wait: Self.windowWait(appWasRunning: wasRunning),
                                        arranged: arrangedDisplays, pending: &pending, report: &report)

            // Saved windows that had a file document and found no window: open
            // the documents, then give those windows one more matching pass.
            let docs = leftovers.compactMap(\.documentURL).filter(\.isFileURL)
            if !docs.isEmpty, !Task.isCancelled, let appURL = app.bundleURL {
                let config = NSWorkspace.OpenConfiguration()
                config.activates = false
                _ = try? await NSWorkspace.shared.open(docs, withApplicationAt: appURL, configuration: config)
                // Wait for the documents' own windows: counting windows isn't enough
                // when the app already shows another one (an Open panel at launch, say).
                leftovers = await place(leftovers, app: app, displays: displays,
                                        wait: Self.documentWait, untilMatched: true,
                                        arranged: arrangedDisplays, pending: &pending, report: &report)
            }
            // Saved browser windows whose tabs are open nowhere: open a window with
            // those tabs at the saved frame, then match again so they're reported.
            let tabbed = leftovers.filter { $0.tabs != nil }
            if let kind = BrowserKind(bundleID: bundleID), !tabbed.isEmpty, !Task.isCancelled {
                let windowsBefore = LiveWindows.of(app).count
                var opened = 0
                let profiles = kind.isChromium ? ChromiumProfiles.load(kind) : []
                for s in tabbed {
                    guard let tabs = s.tabs,
                          let container = (displays.first { $0.id == s.displayID } ?? displays.first)?.visibleFrame
                    else { continue }
                    let frame = s.normalizedFrame.denormalized(in: container)
                    if kind == .finder, let shown = BrowserScripts.finderFolderToOpen(tabs),
                       !FileManager.default.fileExists(atPath: shown) {
                        report.notes.append("\(bundleID): folder is gone, \(shown)")
                        continue
                    }
                    // A Chromium window from a profile that still exists opens in that
                    // profile; AppleScript would open it in whichever profile was last used.
                    // One saved without a profile opens in the scene's, if it names one.
                    if kind.isChromium {
                        let choice = SceneBrowserProfiles.forWindow(saved: tabs.profile, sceneDefault: scene.browserProfiles?[bundleID],
                                                                    available: profiles.map(\.directory))
                        if let note = choice.note { report.notes.append("\(bundleID): \(note)") }
                        if let profile = choice.profile {
                            if let f = await Browsers.open(ChromiumProfiles.openArguments(kind, profile: profile, urls: tabs.urls)) {
                                report.notes.append("\(bundleID): couldn't open a window in profile \(profile), \(f)")
                            } else {
                                report.browserWindowsOpened += 1
                                opened += 1
                            }
                            continue
                        }
                    }
                    let script = BrowserScripts.openWindow(kind, tabs: tabs, frame: frame)
                    guard !script.isEmpty else { continue }
                    switch Browsers.run(script) {
                    case .success:
                        report.browserWindowsOpened += 1
                        opened += 1
                    case .failure(let f): report.notes.append("\(bundleID): couldn't open a window, \(f)")
                    }
                }
                try? await Task.sleep(for: .milliseconds(400))
                // Windows opened with `open` (profiles) or without bounds (Arc) appear
                // later and still need placing: wait for them.
                if opened > 0 {
                    _ = await waitForWindows(of: app, atLeast: windowsBefore + opened, timeout: Self.documentWait)
                }
                leftovers = await place(leftovers, app: app, displays: displays,
                                        wait: Self.documentWait,
                                        arranged: arrangedDisplays, pending: &pending, report: &report)
            }
            report.unmatched += leftovers.count
            report.unmatchedWindows += leftovers.map { "\(bundleID): \($0.title)" }
        }
        if !arrangedDisplays.isEmpty, !Task.isCancelled {
            arrangeRestored(scene, layout: layout, displays: displays, only: arrangedDisplays,
                            pending: pending, report: &report)
        }
        if let shortcut {
            // Waits at most ShortcutRunner.reportWait; a longer Shortcut keeps running.
            report.shortcut = await shortcut.value
            if let run = report.shortcut, !run.succeeded, !run.stillRunning {
                report.notes.append("Shortcut \(run.name): \(run.error ?? "failed")")
            }
        }
        if Task.isCancelled {
            report.cancelled = true
            log.info("restore of \(scene.name, privacy: .public) cancelled by a newer restore")
            return report
        }
        if exitPolicy != .leave {
            await focusScene(scene, layout: layout, report: &report)
        }
        // After the windows are placed and other apps hidden, so the items' apps
        // aren't hidden again and the scene's front app keeps focus.
        await openItems(of: scene, comingBack: comingBack, now: now, report: &report)
        log.info("restored \(scene.name, privacy: .public): \(report.placed) placed, \(report.unchanged) unchanged, \(report.unmatched) unmatched")
        return report
    }

    /// Opens the scene's items when it's the first time in today; otherwise
    /// records why not. Leaves `report.openItems` nil for a scene with none.
    private func openItems(of scene: SavedScene, comingBack: Bool, now: Date, report: inout Report) async {
        let items = scene.openItemURLs
        guard !items.isEmpty, !Task.isCancelled else { return }
        var run = OpenItemsRun(at: now)
        run.skipped = OpenItemsPolicy.skipReason(hasItems: true, comingBack: comingBack,
                                                 lastOpened: scene.openItemsOpenedAt, now: now)
        if run.skipped == nil {
            await OpenItemsOpener.open(items, run: &run, browserProfiles: scene.browserProfiles)
            report.notes += run.missing.map { "Open item missing: \($0)" }
            report.notes += run.failed.map { "Open item not opened: \($0)" }
        }
        report.openItems = run
    }

    /// Arranges the restored windows on each arranged display: matched windows on
    /// their saved display, in the saved layout's left-to-right order, with the
    /// front app's first window as the main one; then the scene's other windows
    /// already on those displays.
    private func arrangeRestored(_ scene: SavedScene, layout: Layout, displays: [Display], only: Set<String>,
                                 pending: [PendingArrange], report: inout Report) {
        // Apps with saved windows were just unhidden; other hidden scene apps stay out.
        let unhidden = Set(layout.windows.map(\.bundleID))
        let hidden = Set(runningApps(scene.bundleIDs).filter(\.isHidden).compactMap(\.bundleIdentifier))
        let windows = arrangeableWindows(scene, includeHidden: true)
            .filter { unhidden.contains($0.bundleID) || !hidden.contains($0.bundleID) }
        let snapshots = pending.map(\.saved)
        let ordered = ArrangementOrder.savedOrder(snapshots).map { pending[$0] }
        let front = HidePolicy.appToActivate(frontmost: layout.frontmostBundleID, windows: layout.windows)
            .flatMap { app in ordered.first { $0.saved.bundleID == app } }
        var assigned: [AXUIElement: String] = [:]
        var matchedBy: [AXUIElement: String] = [:]
        for p in pending {
            assigned[p.element] = p.displayID
            matchedBy[p.element] = p.matchedBy
        }
        let outcome = arrange(scene, windows: windows, displays: displays, assigned: assigned,
                              previous: ordered.map(\.element), frontToBack: front.map { [$0.element] } ?? [],
                              only: only, matchedBy: matchedBy)
        for w in outcome.windows {
            if w.plan == .none { report.unchanged += 1 } else { report.placed += 1 }
        }
        report.windows += outcome.windows
        report.arranged = outcome.results
        lastArrangedOrder = outcome.order
    }

    /// Brings a scene app forward, then applies the exit policy: hides apps outside
    /// the scene, and under Quit lists other scenes' apps in `quitPending` for the
    /// caller's countdown (nothing quits here). Other scenes' Finder windows are minimized.
    /// Activation comes first because macOS won't hide the active app.
    private func focusScene(_ scene: SavedScene, layout: Layout, report: inout Report) async {
        if let id = HidePolicy.appToActivate(frontmost: layout.frontmostBundleID, windows: layout.windows),
           let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first {
            app.activate()
            report.activated = id
            // Activation is asynchronous; wait briefly so the old front app can be hidden.
            for _ in 0..<20 where !app.isActive { try? await Task.sleep(for: .milliseconds(25)) }
        }
        let running = NSWorkspace.shared.runningApplications
        let candidates = running.compactMap { app -> HidePolicy.RunningApp? in
            guard let id = app.bundleIdentifier else { return nil }
            return .init(bundleID: id, isRegular: app.activationPolicy == .regular, isHidden: app.isHidden)
        }
        let plan = ExitPlanner.plan(policy: exitPolicy, running: candidates, scene: Set(scene.bundleIDs),
                                    otherScenesApps: otherScenesApps, own: Bundle.main.bundleIdentifier,
                                    neverHide: neverHiddenApps)
        let ownsFinderWindow = tidyFinder(scene, unminimize: false, report: &report)
        await keepBrowsersToScene(scene, report: &report)
        hide(FinderTidy.hiding(plan.hide, sceneOwnsWindow: ownsFinderWindow), report: &report)
        report.quitPending = plan.quit
    }

    /// Hides these apps, recording the ones that hid in `report.hidden`.
    func hide(_ bundleIDs: [String], report: inout Report) {
        let wanted = Set(bundleIDs)
        for app in NSWorkspace.shared.runningApplications where wanted.contains(app.bundleIdentifier ?? "") {
            if app.hide(), let id = app.bundleIdentifier, !report.hidden.contains(id) { report.hidden.append(id) }
        }
    }

    /// Minimizes (`unminimize` false) other scenes' Finder windows, or brings back
    /// (`unminimize` true) this scene's minimized ones. Never closes a window.
    /// Does nothing unless `FinderTidy.shouldRun`, so Finder isn't scripted needlessly.
    /// The scene's folders include its pinned ones. Returns whether a Finder window is
    /// the scene's; after minimizing, Finder is unhidden then so that window shows.
    @discardableResult
    private func tidyFinder(_ scene: SavedScene, unminimize: Bool, report: inout Report) -> Bool {
        let sceneFolders = FinderTidy.folders(of: scene)
        let hasPins = !FinderTidy.pinnedFolders(of: scene).isEmpty
        guard FinderTidy.shouldRun(policy: exitPolicy, sceneApps: FinderTidy.tidyApps(of: scene), neverHide: neverHiddenApps,
                                   sceneFolders: sceneFolders, otherFolders: otherScenesFinderFolders),
              unminimize ? !sceneFolders.isEmpty : (hasPins || !otherScenesFinderFolders.isEmpty),
              let finder = NSRunningApplication.runningApplications(withBundleIdentifier: BrowserKind.finder.rawValue).first
        else { return false }
        let (live, failure) = Browsers.withTabs(LiveWindows.of(finder), kind: .finder)
        if let failure {
            report.notes.append("Finder: other scenes' windows left as they are, \(failure)")
            return false
        }
        let windows = live.map { FinderTidy.Window(folders: $0.browser?.urls, isMinimized: $0.element.isMinimized) }
        OpenFinderFolders.shared.update(windows)
        let plan = FinderTidy.plan(windows, sceneFolders: sceneFolders, otherFolders: otherScenesFinderFolders)
        if !unminimize {
            // Finder there only for pinned folders, none open: it's hidden as an app instead.
            if plan.owned.isEmpty, !FinderTidy.shouldRun(policy: exitPolicy, sceneApps: Set(scene.bundleIDs),
                                                         neverHide: neverHiddenApps, sceneFolders: sceneFolders,
                                                         otherFolders: otherScenesFinderFolders) { return false }
            if !plan.owned.isEmpty, finder.isHidden { finder.unhide() }
        }
        for i in unminimize ? plan.unminimize : plan.minimize where live[i].element.set(minimized: !unminimize) {
            let folders = live[i].browser?.urls.joined(separator: ", ") ?? live[i].title
            if unminimize { report.finderRestored.append(folders) } else { report.finderMinimized.append(folders) }
        }
        if !plan.minimize.isEmpty || !plan.unminimize.isEmpty {
            log.info("finder tidy (\(unminimize ? "unminimize" : "minimize", privacy: .public)): \(unminimize ? plan.unminimize.count : plan.minimize.count) windows")
        }
        return !plan.owned.isEmpty
    }

    /// Matches and places what it can; returns the saved windows still unmatched.
    /// With `untilMatched`, waits (up to `wait`) until every saved window has a match,
    /// not just until the app has as many windows.
    /// Matched windows whose saved display is in `arranged` aren't moved here: they
    /// go in `pending`, for `arrangeRestored`.
    private func place(_ saved: [WindowSnapshot], app: NSRunningApplication, displays: [Display],
                       wait: Duration, untilMatched: Bool = false, arranged: Set<String>,
                       pending: inout [PendingArrange], report: inout Report) async -> [WindowSnapshot] {
        let bounds = displays.map(\.bounds)
        var live = await waitForWindows(of: app, atLeast: saved.count, timeout: wait,
                                        until: untilMatched ? { WindowMatcher.assign(saved, to: $0, displays: bounds).unmatched.isEmpty } : nil)
        if Task.isCancelled { return saved }
        let kind = BrowserKind(bundleID: app.bundleIdentifier ?? "")
        var tabsKnown = false
        if let kind, saved.contains(where: { $0.tabs != nil }) {
            let failure: Browsers.Failure?
            (live, failure) = Browsers.withTabs(live, kind: kind)
            tabsKnown = failure == nil
            if let failure { report.notes.append("\(kind.rawValue): \(kind.itemName) not restored, \(failure)") }
        }
        let assignment = WindowMatcher.assign(saved, to: live, displays: displays.map(\.bounds),
                                              tabsKnown: tabsKnown)
        for (s, w) in assignment.pairs {
            restoredWindows.insert(w.element)
            var tabNote: String?
            if kind == .arc, let tabs = s.tabs, let open = w.browser, let arc = open.arc {
                let plan = ArcScripts.plan(saved: tabs, live: arc, liveActive: open.activeTab)
                if !plan.isEmpty {
                    if case .failure(let f) = Browsers.run(ArcScripts.fill(windowID: arc.windowID, plan: plan)) {
                        report.notes.append("\(ArcScripts.bundleID): couldn't restore tabs, \(f)")
                    } else {
                        report.tabsReopened += plan.missing.count
                    }
                }
                if plan.spaceGone {
                    report.notes.append("\(ArcScripts.bundleID): space \(tabs.spaceTitle ?? tabs.space ?? "") is gone, tabs added to the space showing")
                }
                tabNote = "\(tabs.urls.count) tabs, \(plan.missing.count) reopened"
                    + (tabs.spaceTitle.map { ", space \($0)" } ?? "")
            } else if let kind, let tabs = s.tabs, let open = w.browser {
                let fill = TabMatching.fill(saved: tabs, live: open.urls, liveActive: open.activeTab)
                if kind.canAddTabs, !fill.isEmpty {
                    let script = BrowserScripts.fillWindow(kind, id: open.id, missing: fill.missing, active: fill.select)
                    if case .failure(let f) = Browsers.run(script) {
                        report.notes.append("\(kind.rawValue): couldn't reopen tabs, \(f)")
                    } else {
                        report.tabsReopened += fill.missing.count
                    }
                }
                tabNote = kind.canAddTabs
                    ? "\(tabs.urls.count) tabs, \(fill.missing.count) reopened"
                    : "\(tabs.urls.count) \(kind.itemName)" + (fill.missing.isEmpty ? "" : ", \(fill.missing.count) not reopened (Finder can't add tabs)")
            }
            guard let display = displays.first(where: { $0.id == s.displayID }) ?? displays.first else { continue }
            if arranged.contains(display.id) {
                pending.append(PendingArrange(element: w.element, displayID: display.id, saved: s,
                                              matchedBy: WindowMatcher.reason(for: s, matched: w)))
                continue
            }
            let container = display.visibleFrame
            var target = s.normalizedFrame.denormalized(in: container)
            // A starting desk's slot stays clear of the scene bar as it is now.
            let deskStrip = s.startingDesk == true ? deskBarStrip(display) : nil
            if let deskStrip { target = PickApps.deskFit(target, visible: container, barStrip: deskStrip) }
            let plan = FrameSetter.apply(target, to: w.element)
            if let deskStrip, let actual = w.element.frame,
               let origin = PickApps.deskNudge(actual, visible: container, barStrip: deskStrip) {
                w.element.set(position: origin)   // an app that wouldn't shrink to its slot
            }
            if plan == .none { report.unchanged += 1 } else { report.placed += 1 }
            report.windows.append(WindowResult(
                app: app.localizedName ?? s.bundleID, title: w.title,
                matchedBy: WindowMatcher.reason(for: s, matched: w),
                plan: plan, before: w.frame, target: target, after: w.element.frame, tabs: tabNote))
        }
        return assignment.unmatched
    }

    /// Returns as soon as the app has `count` windows, re-checking on each
    /// AXWindowCreated / focus event instead of polling blindly.
    private func waitForWindows(of app: NSRunningApplication, atLeast count: Int,
                                timeout: Duration, until done: (([LiveWindow]) -> Bool)? = nil) async -> [LiveWindow] {
        let deadline = ContinuousClock.now + timeout
        var windows = LiveWindows.of(app)
        let satisfied = { (w: [LiveWindow]) in done.map { $0(w) } ?? (w.count >= count) }
        while !satisfied(windows), ContinuousClock.now < deadline, !app.isTerminated, !Task.isCancelled {
            await observer.nextEvent(from: app.processIdentifier, timeout: .milliseconds(250))
            windows = LiveWindows.of(app)
        }
        return windows
    }

    /// The app, and whether it was already running before this restore.
    func launchIfNeeded(_ bundleID: String) async -> (NSRunningApplication, Bool)? {
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
            running.unhide()
            return (running, true)
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        guard let app = try? await NSWorkspace.shared.openApplication(at: url, configuration: config) else { return nil }
        observer.observe(app.processIdentifier)
        return (app, false)
    }

    /// Running regular apps (Setpiece excluded) among `bundleIDs`: every one
    /// when nil, none when empty. A scene with no apps is empty, not "all apps".
    func runningApps(_ bundleIDs: [String]?) -> [NSRunningApplication] {
        let own = Bundle.main.bundleIdentifier
        return NSWorkspace.shared.runningApplications.filter { app in
            guard app.activationPolicy == .regular, let id = app.bundleIdentifier, id != own else { return false }
            return AppSelection.includes(id, in: bundleIDs)
        }
    }
}
