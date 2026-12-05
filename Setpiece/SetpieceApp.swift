import AppIntents
import OSLog
import SwiftUI

private let hotKeyLog = Logger(subsystem: "dev.layoutkeeper.LayoutKeeper", category: "hotkeys")

/// Started from `main.swift` (unless this process is only the Hyper key's watchdog).
struct SetpieceApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    init() {
        // Shortcuts and Siri can launch Setpiece just to run an action, before
        // any window or menu appears, so the model is registered first thing.
        let model = AppModel.shared
        AppDependencyManager.shared.add(dependency: model)
    }

    var body: some Scene {
        MenuBarExtra("Setpiece", systemImage: "rectangle.3.group") {
            MenuContent(model: delegate.model)
        }
    }
}

/// Owns the model so URL events (which arrive through the app delegate) and the
/// menu share it.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel.shared
    private var sceneBar: SceneBarPanel?
    private var displayWatcher: DisplayWatcher?
    private var scheduleWatcher: ScheduleWatcher?
    private var defaultsToken: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.startHotKeys()
        // Removes a Caps Lock mapping a crash left behind, then applies it if it's on.
        model.hyperKey.start()
        displayWatcher = DisplayWatcher { [model] change in model.displaysChanged(change) }
        scheduleWatcher = ScheduleWatcher(scenes: { [model] in model.store.scenes },
                                          onFire: { [model] scene, schedule in model.scheduleFired(scene, schedule) })
        SetpieceShortcuts.updateAppShortcutParameters()
        sceneBar = SceneBarPanel(model: model)
        model.activityWatcher.startIfOn()
        // First run only; anyone who already has scenes isn't shown it (see Onboarding.swift).
        // Not when this process is only hosting the unit tests: no window, no defaults write.
        if !OnboardingPolicy.isTestHost(ProcessInfo.processInfo.environment) {
            OnboardingWindowController.shared.showAtLaunchIfNeeded(sceneCount: model.store.scenes.count)
        }
        // The Appearance setting, from Settings or `defaults write`, reaches open panels.
        defaultsToken = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                PanelStyle.refresh()
                // Shortcuts changed in Settings take effect now.
                AppModel.shared.syncHotKeys()
            }
        }
        // didChangeNotification is only for this process; KVO also sees `defaults write`.
        shortcutsObservation = AppDefaults.shared.observe(\.shortcuts) { _, _ in
            Task { @MainActor in
                AppSettings.shared.shortcutsChangedExternally()
                AppModel.shared.syncHotKeys()
            }
        }
    }

    private var shortcutsObservation: NSKeyValueObservation?

    func applicationWillTerminate(_ notification: Notification) {
        // Caps Lock is only Hyper while Setpiece runs.
        model.hyperKey.stop()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { model.handle(url) }
    }
}

@MainActor
@Observable
final class AppModel {
    /// The one model: the app delegate, the menu and App Intents all use it.
    static let shared = AppModel()
    let store = SceneStore()
    let observer = WindowObserver()
    let engine: LayoutEngine
    /// Keeps the active scene's arrangement tidy as its windows open and close.
    @ObservationIgnored let tidier: SceneTidier
    /// Updates the active scene's layout as you move its windows (Settings, off by default).
    @ObservationIgnored let learner: LayoutLearner
    let hotKeys = HotKeys()
    /// Caps Lock as Hyper (Settings › Shortcuts, off by default): applied at launch,
    /// removed at quit. Does nothing in the test host.
    @ObservationIgnored let hyperKey = HyperKeyController.live(settings: .shared)
    var trusted = AX.isTrusted
    var status = ""
    var lastEvent = ""
    /// The scene most recently restored, highlighted in the scene bar.
    /// Remembered across launches so the bar opens on the right tab.
    var activeSceneID: SavedScene.ID? = AppDefaults.shared.string(forKey: SettingsKey.activeSceneID.rawValue)
        .flatMap(UUID.init(uuidString:)) {
        didSet { AppDefaults.shared.set(activeSceneID?.uuidString, forKey: SettingsKey.activeSceneID.rawValue) }
    }
    /// The scene active before `activeSceneID`, for ⌃⌥Z. Also kept across launches.
    var previousSceneID: SavedScene.ID? = AppDefaults.shared.string(forKey: SettingsKey.previousSceneID.rawValue)
        .flatMap(UUID.init(uuidString:)) {
        didSet { AppDefaults.shared.set(previousSceneID?.uuidString, forKey: SettingsKey.previousSceneID.rawValue) }
    }
    /// The "Sleeping … in 5" panel.
    @ObservationIgnored let sleepCountdown = SleepCountdownController()
    /// The note card shown on coming back to a scene, and the note editor.
    @ObservationIgnored let noteCard = NoteCardController()
    @ObservationIgnored private let noteEditor = NoteEditorController()
    /// "Delete <scene>?": in front of everything, with Return and Esc.
    @ObservationIgnored private let confirmPanel = ConfirmPanelController()
    /// Add Site…'s address prompt: in front, taking the keyboard, like `confirmPanel`.
    @ObservationIgnored private let textPrompt = TextPromptController()
    /// New Scene with Apps…'s list: in front, taking the keyboard, like `textPrompt`.
    @ObservationIgnored private let pickApps = PickAppsController()
    /// The + menu's Add App by Name…: a search panel in front, like `pickApps`.
    @ObservationIgnored private let addAppByName = AddAppByNameController()
    /// Installed apps, for adding one by name that isn't running. Scanned in the
    /// background when the + menu or a panel that searches apps opens.
    @ObservationIgnored let installedApps = InstalledAppsIndex()
    /// What the last few layout updates replaced, for Keep the Layout from Before.
    /// Read from layout-undos.json at launch and written back after each change.
    private(set) var layoutUndos = LayoutUndoHistory()
    /// "‹Scene›'s layout updated", with Keep the Layout from Before, shown with each update.
    @ObservationIgnored let layoutUpdatedCard = LayoutUpdatedCardController()
    /// Holding other scenes' notifications: the Notification Center watcher, what's
    /// held, and the card that shows it on switching in.
    @ObservationIgnored let bannerWatch = BannerWatch()
    @ObservationIgnored let heldCard = HeldCardController()
    private(set) var held = AppModel.loadHeld()
    @ObservationIgnored private var heldSinceLaunch = 0
    @ObservationIgnored private var droppedSinceLaunch = 0
    /// Off by default. `holdNotifications` in Setpiece's defaults.
    var holdNotifications = AppDefaults.shared.bool(forKey: "holdNotifications") {
        didSet {
            AppDefaults.shared.set(holdNotifications, forKey: "holdNotifications")
            updateBannerWatch()
        }
    }
    /// The Adjust Layout window.
    @ObservationIgnored private let layoutEditor = LayoutEditorController()
    /// The user's Shortcuts, for each scene's On the Way In menu.
    private(set) var availableShortcuts: [String] = []
    /// The ⌃Tab switcher; made once hotkeys are registered.
    @ObservationIgnored private(set) var switcher: SceneSwitcher?
    /// Bundle IDs of the apps running now. The scene bar shows only these,
    /// so an app's icon leaves the bar when it quits.
    private(set) var runningBundleIDs = AppModel.currentRunningBundleIDs()
    /// The apps running now with their names, for each scene's Add App menu.
    private(set) var runningApps = AppModel.currentRunningApps()
    /// When each running app was opened, by bundle ID, so the scene bar can show the
    /// most recently opened first. Refreshed with `runningBundleIDs` on launch and quit.
    private(set) var appLaunchDates = AppModel.currentLaunchDates()
    /// Each running app's Dock badge ("3", "•") by bundle ID, for the scene bar's icons.
    private(set) var appBadges: [String: String] = [:]
    @ObservationIgnored private var workspaceTokens: [NSObjectProtocol] = []

    /// Reads the Dock's badges again; the scene bar calls this every couple of seconds
    /// while it's showing. Only a change updates `appBadges`, so the bar redraws only then.
    func refreshBadges() {
        let badges = DockBadges.read()
        if badges != appBadges { appBadges = badges }
    }
    /// Suggests scenes for apps and sites you start using (off by default).
    @ObservationIgnored private(set) var activityWatcher: ActivityWatcher!

    private static func currentRunningBundleIDs() -> Set<String> {
        Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
    }

    /// Each running app's launch date; for an app running more than once, its newest.
    private static func currentLaunchDates() -> [String: Date] {
        NSWorkspace.shared.runningApplications.reduce(into: [:]) { dates, app in
            guard let id = app.bundleIdentifier, let date = app.launchDate else { return }
            dates[id] = max(dates[id] ?? date, date)
        }
    }

    private static func currentRunningApps() -> [AddApp.Running] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            app.bundleIdentifier.map {
                AddApp.Running(bundleID: $0, name: app.localizedName ?? "", isRegular: app.activationPolicy == .regular)
            }
        }
    }

    init() {
        engine = LayoutEngine(observer: observer)
        tidier = SceneTidier(engine: engine)
        learner = LayoutLearner(engine: engine)
        layoutUndos = LayoutUndoHistory.load(from: LayoutUndoHistory.defaultURL, scenes: store.scenes)
        let center = NSWorkspace.shared.notificationCenter
        workspaceTokens = [NSWorkspace.didLaunchApplicationNotification,
                           NSWorkspace.didTerminateApplicationNotification].map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    let ids = Self.currentRunningBundleIDs()
                    if self?.runningBundleIDs != ids { self?.runningBundleIDs = ids }
                    let apps = Self.currentRunningApps()
                    if self?.runningApps != apps { self?.runningApps = apps }
                    let dates = Self.currentLaunchDates()
                    if self?.appLaunchDates != dates { self?.appLaunchDates = dates }
                }
            }
        }
        // Starting-desk slots are kept clear of the scene bar as it is when they're restored.
        engine.deskBarStrip = { display in Self.liveDeskBarStrip(display) }
        // Caps Lock as Hyper: Setpiece's own Hyper shortcuts fire from its key tap,
        // since Carbon's hotkeys don't see the ⌃⌥⇧⌘ the tap adds to a key event.
        hyperKey.shortcutAction = { [weak self] keyCode in
            self?.hotKeys.action(keyCode: keyCode, modifiers: HyperKey.hyperCarbonModifiers)
        }
        hyperKey.performShortcut = { [weak self] action in self?.hotKeys.onPress?(action) }
        hotKeys.onPress = { [weak self] action in
            guard let self else { return }
            hotKeyLog.notice("\(String(describing: action), privacy: .public) pressed; trusted=\(self.trusted)")
            guard self.trusted else { return }
            switch action {
            case .scene(let index):
                // The index into the list the keys were last registered for, which
                // syncHotKeys keeps current.
                guard index < self.store.scenes.count else { return }
                self.restore(self.store.scenes[index])
            case .switcher(let backwards):
                self.switcher?.step(backwards: backwards)
            case .previousScene:
                self.restorePreviousScene()
            }
        }
        observer.onEvent = { [weak self] event in
            let app = NSRunningApplication(processIdentifier: event.pid)?.localizedName ?? "pid \(event.pid)"
            self?.lastEvent = "\(event.notification) · \(app)"
            self?.tidier.windowEvent(pid: event.pid)
        }
        tidier.activeScene = { [weak self] in self?.currentScene }
        learner.activeScene = { [weak self] in self?.currentScene }
        layoutUpdatedCard.onKeep = { [weak self] id in self?.keepLayoutFromBefore(id) }
        learner.onLearn = { [weak self] scene in
            self?.recordLayoutUpdate(to: scene, source: .learned)
            self?.store.upsert(scene)
            self?.status = LearnPolicy.status(sceneName: scene.name)
        }
        tidier.onTidy = { [weak self] scene, results in
            guard let self, !results.isEmpty else { return }
            let moved = results.reduce(0) { $0 + $1.moved }
            self.status = "Tidied \(scene.name): \(moved) moved"
            self.writeLastRun(LastRun(action: "tidy", scene: scene.name, arrangement: scene.arrangement, arranged: results))
        }
        if trusted { observer.start() }
        bannerWatch.apps = { [weak self] in
            guard let self else { return [:] }
            return BannerWatch.displayNames(for: self.store.scenes.reduce(into: Set<String>()) { $0.formUnion(HoldPolicy.apps(of: $1)) })
        }
        bannerWatch.shouldHold = { [weak self] banner in
            guard let self else { return [] }
            return HoldPolicy.scenesToHold(for: banner.bundleID, active: self.activeSceneID,
                                           scenes: self.store.scenes, own: Bundle.main.bundleIdentifier)
        }
        bannerWatch.didHold = { [weak self] banner, scenes in
            guard let self else { return }
            let note = HeldNotification(bundleID: banner.bundleID, appName: banner.appName,
                                        title: banner.title, body: banner.body, receivedAt: .now)
            self.droppedSinceLaunch += self.held.hold(note, for: scenes)
            self.heldSinceLaunch += 1
            self.saveHeld()
        }
        updateBannerWatch()
        refreshShortcuts()
        activityWatcher = ActivityWatcher(model: self)
    }

    // MARK: Held notifications

    /// Watches Notification Center only while holding is on and Accessibility is granted.
    private func updateBannerWatch() {
        if holdNotifications && trusted { bannerWatch.start() } else { bannerWatch.stop() }
    }

    func notificationReport(shown: [HeldNotification] = []) -> NotificationHoldReport {
        NotificationHoldReport(enabled: holdNotifications, watching: bannerWatch.isWatching,
                               shown: shown.map(\.summary),
                               held: held.counts(names: Dictionary(store.scenes.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })),
                               heldSinceLaunch: heldSinceLaunch, droppedSinceLaunch: droppedSinceLaunch)
    }

    /// Held notifications live next to the scenes, so quitting Setpiece doesn't lose
    /// them: they're already gone from Notification Center.
    static var heldURL: URL {
        SceneStore.defaultURL.deletingLastPathComponent().appending(path: "held-notifications.json")
    }

    private static func loadHeld() -> HeldNotifications {
        guard let data = try? Data(contentsOf: heldURL) else { return HeldNotifications() }
        return (try? JSONDecoder().decode(HeldNotifications.self, from: data)) ?? HeldNotifications()
    }

    private func saveHeld() {
        try? FileManager.default.createDirectory(at: Self.heldURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(held).write(to: Self.heldURL, options: .atomic)
    }

    /// Switching into a scene: shows what was held for it, and returns it.
    private func releaseHeld(for scene: SavedScene) -> [HeldNotification] {
        guard !held.isEmpty else { return [] }
        let shown = held.take(for: scene.id, existing: Set(store.scenes.map(\.id)))
        saveHeld()
        heldCard.show(shown, sceneName: scene.name, below: noteCard.frame)
        return shown
        // A scene remembered as active from last time: start watching from how it
        // looks now, without moving anything.
        if trusted { tidier.resume() }
    }

    // MARK: Arrangement

    /// Sets (nil clears) a scene's arrangement. On the active scene it applies at
    /// once; on another scene, the next restore arranges it.
    @discardableResult
    func setArrangement(_ arrangement: Arrangement?, for id: SavedScene.ID) -> [ArrangeResult]? {
        guard var scene = store.scenes.first(where: { $0.id == id }) else { return nil }
        scene.arrangement = arrangement?.clamped
        store.upsert(scene)
        guard let arrangement = scene.arrangement else {
            status = "\(scene.name) restores saved frames"
            return nil
        }
        guard id == activeSceneID, refreshTrust() else {
            status = "\(scene.name) arranges as \(arrangement.style.title) on restore"
            return nil
        }
        let results = tidier.tidyNow(scene)
        status = "Arranged \(scene.name) as \(arrangement.style.title): \(results.reduce(0) { $0 + $1.moved }) moved"
        return results
    }

    /// Re-arranges the active scene now.
    func tidyNow() {
        guard let scene = currentScene, scene.arrangement != nil, refreshTrust() else { return }
        let results = tidier.tidyNow(scene)
        status = "Tidied \(scene.name): \(results.reduce(0) { $0 + $1.moved }) moved"
        writeLastRun(LastRun(action: "tidy", scene: scene.name, arrangement: scene.arrangement, arranged: results))
    }

    // MARK: Adjust Layout

    /// Opens the Adjust Layout window for a scene. Nothing changes until Save.
    func adjustLayout(_ scene: SavedScene) {
        layoutEditor.open(store.scenes.first { $0.id == scene.id } ?? scene, model: self)
    }

    /// Saves an Adjust Layout draft into the scene as the store has it now. Moves no
    /// window, even on the active scene: an arranged active scene re-tidies at the next
    /// window opening or closing, as it would anyway. nil if the scene was deleted.
    func saveLayoutEdit(_ draft: LayoutDraft, for id: SavedScene.ID) -> SavedScene? {
        guard let current = store.scenes.first(where: { $0.id == id }) else {
            status = "That scene was deleted; nothing saved"
            return nil
        }
        let updated = draft.applied(to: current)
        recordLayoutUpdate(to: updated, source: .adjusted)
        store.upsert(updated)
        status = "Saved the layout of \(updated.name)"
            + (updated.arrangement.map { " (\($0.style.title))" } ?? "")
        return updated
    }

    /// Apply Now in Adjust Layout: on the active scene only, arranges its windows,
    /// or for saved frames restores it so its windows move to them.
    func applyLayoutNow(_ id: SavedScene.ID) {
        guard id == activeSceneID, let scene = currentScene, refreshTrust() else { return }
        if scene.arrangement != nil {
            tidyNow()
        } else {
            restore(scene)
        }
    }

    func refreshShortcuts() {
        Task { availableShortcuts = await ShortcutRunner.list() }
    }

    /// Sets (nil or empty clears) the Shortcut a scene runs on the way in.
    func setShortcut(_ name: String?, for id: SavedScene.ID) {
        guard var scene = store.scenes.first(where: { $0.id == id }) else { return }
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        scene.shortcutName = (trimmed?.isEmpty ?? true) ? nil : trimmed
        store.upsert(scene)
        status = scene.shortcutName.map { "\(scene.name) runs “\($0)” on the way in" } ?? "\(scene.name) runs no Shortcut"
    }

    /// Called once AppKit has finished launching: Carbon hot keys installed
    /// earlier, while SwiftUI is still building the app, never fired.
    func startHotKeys() {
        switcher = SceneSwitcher(model: self)
        hotKeysStarted = true
        store.onChange = { [weak self] in self?.syncHotKeys() }
        syncHotKeys()
        hotKeyLog.notice("pid \(ProcessInfo.processInfo.processIdentifier) registered hotkeys; failed=\(self.hotKeyFailures.map(\.storageKey), privacy: .public); scenes=\(self.store.scenes.map(\.name), privacy: .public)")
    }

    @ObservationIgnored private var hotKeysStarted = false
    /// Shortcuts macOS wouldn't register, usually because another app (or the
    /// system) owns the combination. Shown in the menu and in Settings › Shortcuts.
    private(set) var hotKeyFailures: [ShortcutTarget] = []

    /// The live shortcut of each target, from Settings › Shortcuts and the defaults.
    var shortcuts: [ShortcutTarget: KeyCombo] {
        AppSettings.shared.shortcuts(sceneIDs: store.scenes.map(\.id))
    }

    /// "⌃⌥1" for a scene with a shortcut, nil without.
    func shortcutLabel(_ target: ShortcutTarget) -> String? {
        shortcuts[target]?.description
    }

    /// Registers the shortcuts Settings says, for the scenes there are now. Called
    /// when the scene list or the defaults change; a no-op when nothing moved.
    func syncHotKeys() {
        guard hotKeysStarted else { return }
        let ids = store.scenes.map(\.id)
        let resolved = AppSettings.shared.shortcuts(sceneIDs: ids)
        switcher?.holdModifiers = resolved[.switcher]?.modifiers ?? ShortcutMap.defaultSwitcher.modifiers
        let failed = hotKeys.register(HotKeys.bindings(for: resolved, sceneIDs: ids).bindings)
        guard failed != hotKeyFailures else { return }
        hotKeyFailures = failed
        if !failed.isEmpty {
            let labels = failed.compactMap { resolved[$0]?.description }
            hotKeyLog.notice("hotkeys not registered: \(labels, privacy: .public)")
            status = "Shortcuts in use by another app: " + labels.joined(separator: ", ")
        } else if status.hasPrefix("Shortcuts in use") {
            status = ""
        }
    }

    /// Re-reads the Accessibility grant (it can change while running) and starts
    /// window observation the first time it's there.
    func refreshTrust() -> Bool {
        let wasTrusted = trusted
        trusted = AX.isTrusted
        if trusted && !wasTrusted {
            observer.start()
            updateBannerWatch()
            hyperKey.accessChanged()
        }
        return trusted
    }

    func requestAccess() {
        AX.requestTrust()
        // The grant lands asynchronously in System Settings; check again shortly.
        Task {
            for _ in 0..<60 where !AX.isTrusted { try? await Task.sleep(for: .seconds(1)) }
            trusted = AX.isTrusted
            if trusted { observer.start() }
            updateBannerWatch()
            if trusted { hyperKey.accessChanged() }
        }
    }

    /// A new, empty scene: no apps until you add them with Add App, Site or Folder. Not switched to,
    /// since switching to a scene with no apps would hide every app.
    func newScene() {
        let scene = NewScene.empty(existing: store.scenes)
        store.upsert(scene)
        status = "Made \(scene.name): add to it with Add App, Site or Folder in its menu"
    }

    /// A new scene holding every open window: what New Scene did before scenes started empty.
    func newSceneFromOpenWindows() {
        var scene = NewScene.empty(existing: store.scenes)
        engine.capture(into: &scene, everything: true)
        store.upsert(scene)
        status = "Saved \(scene.name)"
    }

    /// New Scene with Apps…: pick a new scene's apps. A list of running apps to check,
    /// a search that finds installed apps too, and a name, in a panel that comes to the
    /// front and takes the keyboard. With Lay Out a Starting Desk (the default) the
    /// scene gets one tiled window slot per app (`PickApps.startingDesk`), applied when
    /// you switch to it; without, the checked apps' open windows are saved for the
    /// current display setup, as Add App adds each. Not switched to, like New Scene.
    /// The scene bar's strip on `display` right now (`PickApps.deskBarStrip`): the bar's
    /// setting and screen, and its height while it's showing (else 76 pt).
    static func liveDeskBarStrip(_ display: Display) -> CGFloat {
        let barChoice = AppSettings.shared.sceneBarDisplay
        let bar = NSApp.windows.first { $0 is SceneBarPanel && $0.isVisible }
        return PickApps.deskBarStrip(display: display, barDisplay: barChoice,
                                     barScreenID: SceneBarScreen.current(barChoice)?.id,
                                     barHeight: bar?.frame.height)
    }

    func newSceneWithApps() {
        installedApps.refresh()
        let running = runningApps
        // After the menu that asked has closed, so it doesn't take the key window back.
        Task { @MainActor in
            pickApps.ask(running: running, installed: installedApps, own: Bundle.main.bundleIdentifier,
                         defaultName: NewScene.name(existing: store.scenes),
                         validate: { name, checked in
                             PickApps.error(name: name, checked: checked, existing: self.store.scenes)
                         }
            ) { result in
                guard let result else { return }
                let displays = DisplaySetup.current()
                let name = PickApps.name(result.name, existing: self.store.scenes)
                if result.layOutDesk {
                    // Leave the scene bar's strip free if the bar is on that display.
                    let strip = displays.first.map(Self.liveDeskBarStrip) ?? 0
                    let scene = PickApps.startingDesk(name: name, picked: result.picked, display: displays.first,
                                                      barStrip: strip,
                                                      setupKey: DisplaySetup.key(displays), now: .now)
                    self.store.upsert(scene)
                    let apps = scene.bundleIDs.count
                    let laid = scene.layouts.values.first?.windows.count ?? 0
                    self.status = "Made \(scene.name) with \(apps) app\(apps == 1 ? "" : "s"): switch to it to lay out its desk"
                        + (laid < apps ? " (the first \(laid) laid out, the rest wait in the scene bar)" : "")
                    return
                }
                let (layout, notes) = self.engine.snapshot(bundleIDs: result.picked, displays: displays)
                let scene = PickApps.creating(name: name,
                                              picked: result.picked, windows: layout.windows,
                                              setupKey: DisplaySetup.key(displays), now: .now)
                self.store.upsert(scene)
                let apps = scene.bundleIDs.count, windows = layout.windows.count
                self.status = "Made \(scene.name) with \(apps) app\(apps == 1 ? "" : "s") and \(windows) window\(windows == 1 ? "" : "s")"
                if !notes.isEmpty { self.status += " (" + notes.joined(separator: "; ") + ")" }
            }
        }
    }

    /// The + menu's Add App by Name…: a search over running and installed apps in a
    /// panel that comes to the front and takes typing. The pick is added as Add App adds
    /// one; an app that isn't running joins with no windows.
    func askForAppByName(for scene: SavedScene) {
        installedApps.refresh()
        let running = runningApps
        let inScene = Set(scene.bundleIDs + scene.appsWithSavedWindows)
        // After the menu that asked has closed, so it doesn't take the key window back.
        Task { @MainActor in
            addAppByName.ask(sceneName: scene.name, running: running, installed: installedApps,
                             excluding: inScene, own: Bundle.main.bundleIdentifier) { bundleID in
                guard let bundleID else { return }
                self.addApp(bundleID, to: scene.id)
            }
        }
    }

    /// Sets the icon on a scene's tab; nil goes back to the name's initial.
    func setSymbol(_ symbol: String?, for id: SavedScene.ID) {
        guard var scene = store.scenes.first(where: { $0.id == id }) else { return }
        scene.symbol = symbol
        store.upsert(scene)
    }

    /// Tints a scene's tab, switcher tile and menu item; nil leaves it untinted.
    func setColor(_ color: SceneColor?, for id: SavedScene.ID) {
        guard var scene = store.scenes.first(where: { $0.id == id }) else { return }
        scene.colorName = color?.rawValue
        store.upsert(scene)
    }

    /// Running apps that could join the scene: the Add App menu's items.
    func addableApps(for scene: SavedScene) -> [AddApp.Choice] {
        AddApp.choices(running: runningApps, scene: Set(scene.bundleIDs), own: Bundle.main.bundleIdentifier)
    }

    /// Adds one running app to a scene and saves its open windows for the current
    /// display setup, leaving the scene's other saved windows alone.
    func addApp(_ bundleID: String, to id: SavedScene.ID) {
        guard let scene = store.scenes.first(where: { $0.id == id }) else { return }
        let displays = DisplaySetup.current()
        let (layout, notes) = engine.snapshot(bundleIDs: [bundleID], displays: displays)
        store.upsert(AddApp.adding(bundleID, windows: layout.windows, setupKey: DisplaySetup.key(displays),
                                   to: scene, now: .now))
        let name = appName(for: bundleID) ?? bundleID
        let count = layout.windows.count
        let isRunning = runningApps.contains { $0.bundleID == bundleID }
        status = count > 0
            ? "Added \(name) to \(scene.name) with \(count) window\(count == 1 ? "" : "s")"
            : isRunning ? "Added \(name) to \(scene.name); it had no windows open to save"
            : "Added \(name) to \(scene.name); it isn't running, so no windows were saved"
        if !notes.isEmpty { status += " (" + notes.joined(separator: "; ") + ")" }
    }

    /// An app's name: running, installed (read from its bundle), or else nil (the
    /// bundle ID shows instead).
    func appName(for bundleID: String) -> String? {
        if let running = runningApps.first(where: { $0.bundleID == bundleID }), !running.name.isEmpty {
            return running.name
        }
        if let installed = installedApps.apps.first(where: { $0.bundleID == bundleID }), !installed.name.isEmpty {
            return installed.name
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        return InstalledApps.name(of: url)
    }

    /// The scene's apps: the Remove App menu's items.
    func sceneApps(for scene: SavedScene) -> [AddApp.Choice] {
        RemoveApp.apps(in: scene, name: appName(for:))
    }

    /// Takes one app out of a scene: its bundle ID and its saved windows in every display setup.
    func removeApp(_ bundleID: String, from id: SavedScene.ID) {
        guard let scene = store.scenes.first(where: { $0.id == id }) else { return }
        let name = appName(for: bundleID) ?? bundleID
        guard RemoveApp.canRemove(bundleID, from: scene) else {
            status = "\(name) isn't in \(scene.name)"
            return
        }
        let removed = RemoveApp.removing(bundleID, from: scene)
        store.upsert(removed)
        let dropped = scene.layouts.values.flatMap(\.windows).count - removed.layouts.values.flatMap(\.windows).count
        status = "Removed \(name) from \(scene.name)"
            + (dropped == 0 ? "" : " and its \(dropped) saved window\(dropped == 1 ? "" : "s")")
    }

    func saveLayout(_ scene: SavedScene) {
        var scene = scene
        engine.capture(into: &scene)
        recordLayoutUpdate(to: scene, source: .saved)
        store.upsert(scene)
        status = "Updated \(scene.name)"
    }

    /// Remembers what an update to a scene's layout replaces, before it's stored, and
    /// shows the "layout updated" card for it.
    private func recordLayoutUpdate(to scene: SavedScene, source: LayoutUpdateSource) {
        guard let before = store.scenes.first(where: { $0.id == scene.id }) else { return }
        let now = Date.now
        layoutUndos.record(before: before, after: scene,
                           continuingRun: layoutUpdatedCard.continuesRun(scene.id, source: source, at: now))
        saveLayoutUndos()
        layoutUpdatedCard.updated(scene, source: source, undoable: layoutUndos.canRevert(scene),
                                  cardsOn: AppSettings.shared.showsLayoutUpdatedCard, at: now)
    }

    /// Whether the scene's menu offers Keep the Layout from Before.
    func canKeepLayoutFromBefore(_ scene: SavedScene) -> Bool {
        layoutUndos.canRevert(scene)
    }

    /// Keep the Layout from Before: puts back the saved windows, apps and arrangement
    /// the newest update replaced; the one before it is offered next. Moves no window,
    /// like Adjust Layout's Save.
    func keepLayoutFromBefore(_ id: SavedScene.ID) {
        layoutUpdatedCard.undone(id)
        guard let scene = store.scenes.first(where: { $0.id == id }),
              let reverted = layoutUndos.revert(scene) else {
            status = "Nothing to put back"
            return
        }
        saveLayoutUndos()
        store.upsert(reverted)
        status = "Kept \(scene.name)'s layout from before"
    }

    /// Writes the undo history to layout-undos.json, so it outlives a relaunch.
    private func saveLayoutUndos() {
        do {
            try layoutUndos.save(to: LayoutUndoHistory.defaultURL)
        } catch {
            Logger(subsystem: "dev.layoutkeeper.LayoutKeeper", category: "store")
                .error("undo history save failed: \(error)")
        }
    }

    /// The restore in progress. Starting another one (hotkey, URL or menu) cancels it,
    /// so quick presses don't stack up overlapping restores.
    private var restoreTask: Task<Void, Never>?

    /// A display came or went: restore the scene whose trigger matches, if any.
    func displaysChanged(_ change: DisplayChange, source: ActionSource = .app) {
        guard let (scene, trigger) = DisplayTriggerPolicy.scene(for: change, among: store.scenes) else { return }
        guard refreshTrust() else { return }
        restore(scene, trigger: DisplayTriggerPolicy.reason(trigger), source: source)
    }

    /// Sets or clears a scene's display trigger; the same trigger comes off any other scene.
    func setDisplayTrigger(_ trigger: DisplayTrigger?, for id: SavedScene.ID) {
        let updated = DisplayTriggerPolicy.setting(trigger, on: id, in: store.scenes)
        for (old, new) in zip(store.scenes, updated) where old != new { store.upsert(new) }
        let name = store.scenes.first { $0.id == id }?.name ?? "Scene"
        status = trigger.map { "\(name) starts when \($0.displayName) \($0.onDisconnect ? "disconnects" : "connects")" }
            ?? "\(name) has no display trigger"
    }

    /// A scene's scheduled time came: restore it.
    func scheduleFired(_ scene: SavedScene, _ schedule: SceneSchedule, source: ActionSource = .app) {
        guard refreshTrust() else { return }
        restore(scene, trigger: SchedulePolicy.reason(schedule), source: source)
    }

    /// Sets or clears a scene's weekly schedule. Several scenes may share a time;
    /// the first in menu order starts.
    func setSchedule(_ schedule: SceneSchedule?, for id: SavedScene.ID) {
        guard var scene = store.scenes.first(where: { $0.id == id }) else { return }
        scene.schedule = schedule
        store.upsert(scene)
        status = schedule.map { $0.daySet.isEmpty ? "\(scene.name) has no days scheduled" : "\(scene.name) starts \($0.summary)" }
            ?? "\(scene.name) has no schedule"
    }

    /// When a scene's schedule next fires, from now.
    func nextScheduledRun(of scene: SavedScene) -> Date? {
        scene.schedule?.nextFire(after: .now, calendar: SchedulePolicy.currentCalendar())
    }

    /// `source`: a link's restore leaves the Quit policy's apps running (hidden
    /// instead) unless Settings › Let links quit apps is on.
    func restore(_ scene: SavedScene, trigger: String? = nil, source: ActionSource = .app) {
        restoreTask?.cancel()
        // The restore arranges by itself; tidying waits until it's done.
        tidier.suspend()
        // Switching to a scene calls off a pending sleep or exit quit: nothing has quit yet.
        sleepCountdown.cancel(byUser: false)
        // Read at each restore, so a change in Settings (or `defaults write`) applies to the next one.
        let settings = AppSettings.shared
        let policy = ExitPolicy.effective(scene: scene.exitPolicy, default: settings.exitPolicy)
        engine.exitPolicy = policy
        engine.neverHiddenApps = Set(settings.neverHiddenApps)
        engine.otherScenesApps = ExitPlanner.otherScenesApps(store.scenes, target: scene.id)
        engine.otherScenesFinderFolders = FinderTidy.folders(ofScenesOtherThan: scene.id, in: store.scenes)
        let activeBefore = activeSceneID
        var history = SceneHistory(current: activeSceneID, previous: previousSceneID)
        history.enter(scene.id)
        activeSceneID = history.current
        previousSceneID = history.previous
        status = "Restoring \(scene.name)…"
        let comingBack = ComingBack.isComingBack(scene: scene.id, activeBefore: activeBefore, woke: scene.sleep != nil)
        let mayQuit = LinkQuitPolicy.mayQuitApps(source: source, linksMayQuitApps: settings.linksMayQuitApps)
        restoreTask = Task {
            var r = await engine.restore(scene, comingBack: comingBack, now: .now)
            // A cancelled restore leaves status and last-run.json to the one that replaced it.
            guard !r.cancelled else { return }
            tidier.begin(store.scenes.first { $0.id == scene.id } ?? scene, order: engine.lastArrangedOrder)
            status = "\(scene.name): \(r.placed) moved, \(r.unchanged) already in place, "
                + "\(r.unmatched) not found, \(r.hidden.count) apps hidden"
            if let arranged = r.arranged, !arranged.isEmpty {
                status += ", arranged \(arranged.reduce(0) { $0 + $1.windows.count }) windows"
            }
            // A link may not quit: the Quit policy's apps are hidden instead.
            if !r.quitPending.isEmpty, !mayQuit {
                let apps = r.quitPending
                r.quitPending = []
                engine.hide(apps, report: &r)
                let note = LinkQuitPolicy.leftRunningNote(apps.count)
                r.notes.append(note)
                status += " · \(note)"
            }
            // Woken: the scene is awake again.
            if r.woke, var current = store.scenes.first(where: { $0.id == scene.id }), current.sleep != nil {
                current.sleep = nil
                store.upsert(current)
                status = "Woke \(scene.name): " + status
            }
            // Its files and links opened (or were found missing): not again today.
            if let run = r.openItems, run.skipped == nil,
               var current = store.scenes.first(where: { $0.id == scene.id }) {
                current.openItemsOpenedAt = run.at
                store.upsert(current)
                status += ", \(run.opened.count) items opened"
                    + (run.missing.isEmpty ? "" : ", \(run.missing.count) missing")
            }
            // Coming back to the scene: its note, if it has one.
            let note = store.scenes.first { $0.id == scene.id }?.note
            let showNote = NotePolicy.shouldShow(note: note, scene: scene.id, activeBefore: activeBefore, woke: r.woke)
            if showNote, let note {
                noteCard.show(note, sceneName: scene.name) { [weak self] in self?.setNote(nil, for: scene.id) }
            }
            // Notifications held for this scene while you were elsewhere.
            let shownHeld = releaseHeld(for: scene)
            if !shownHeld.isEmpty { status += " · \(shownHeld.count) held notifications" }
            lastRestoreReport = (scene.id, r)
            let run = LastRun(action: "restore", scene: scene.name, restore: r,
                              noteShown: showNote ? note?.text : nil, trigger: trigger,
                              notifications: holdNotifications || !shownHeld.isEmpty ? notificationReport(shown: shownHeld) : nil)
            writeLastRun(run)
            if !r.quitPending.isEmpty { startExitQuit(scene, run: run) }
        }
    }

    // MARK: Exit policy

    /// Sets (nil: back to the default) what switching into a scene does with other apps.
    func setExitPolicy(_ policy: ExitPolicy?, for id: SavedScene.ID) {
        guard var scene = store.scenes.first(where: { $0.id == id }) else { return }
        scene.exitPolicy = policy
        store.upsert(scene)
        let effective = ExitPolicy.effective(scene: policy, default: AppSettings.shared.exitPolicy)
        status = "\(scene.name): other apps \(effective.title.lowercased())" + (policy == nil ? " (default)" : "")
    }

    /// Quit policy, after the restore: the same countdown as sleep, then a graceful
    /// quit. The apps stay visible during the countdown so a "save changes?" dialog
    /// can be seen; Cancel or Esc hides them instead and quits nothing. A newer
    /// restore calls it off and leaves the apps to that restore's policy.
    private func startExitQuit(_ scene: SavedScene, run: LastRun) {
        guard var report = run.restore else { return }
        let apps = report.quitPending
        status += " · quitting \(apps.count) apps…"
        sleepCountdown.start(sceneName: scene.name, title: "Switching to \(scene.name)", apps: apps, onFinish: { [weak self] in
            Task { await self?.finishExitQuit(scene.id, apps: apps, run: run) }
        }, onCancel: { [weak self] byUser in
            guard let self, byUser else { return }
            self.engine.hide(apps, report: &report)
            report.quitCancelled = true
            var updated = run
            updated.restore = report
            self.status = "\(scene.name): quit cancelled; \(apps.count) apps hidden instead"
            self.writeLastRun(updated)
        })
    }

    private func finishExitQuit(_ id: SavedScene.ID, apps: [String], run: LastRun) async {
        guard var report = run.restore else { return }
        // Remember what they had open, as sleep does, before they quit.
        let displays = DisplaySetup.current()
        let (layout, _) = engine.snapshot(bundleIDs: apps, displays: displays)
        let outcome = await GracefulQuit.run(apps)
        report.quit = outcome.quit
        report.stillOpen = outcome.stillOpen
        report.freedBytes = outcome.freedBytes
        // The scenes those apps belong to are now asleep: restoring one wakes it.
        for (sceneID, sceneApps) in ExitPlanner.scenesToPutToSleep(quit: outcome.quit, scenes: store.scenes, target: id) {
            guard var other = store.scenes.first(where: { $0.id == sceneID }) else { continue }
            var own = layout
            own.windows = layout.windows.filter { sceneApps.contains($0.bundleID) }
            if let front = own.frontmostBundleID, !sceneApps.contains(front) { own.frontmostBundleID = nil }
            other.sleep = SleepState(since: .now, runningBundleIDs: sceneApps, displayKey: DisplaySetup.key(displays),
                                     layout: own)
            store.upsert(other)
            report.scenesPutToSleep.append(other.name)
        }
        let name = store.scenes.first { $0.id == id }?.name ?? run.scene
        status = "\(name): quit \(outcome.quit.count) apps"
            + (outcome.stillOpen.isEmpty ? "" : "; still open: \(outcome.stillOpen.joined(separator: ", "))")
        var updated = run
        updated.restore = report
        updated.finishedAt = .now
        writeLastRun(updated)
        if lastRestoreReport?.scene == id { lastRestoreReport = (id, report) }
    }

    /// ⌃⌥Z: back to the scene that was active before this one. Pressing it again
    /// goes forward again, since the two swap places.
    @discardableResult
    func restorePreviousScene(source: ActionSource = .app) -> Bool {
        guard let scene = previousScene else {
            status = "No previous scene yet"
            return false
        }
        restore(scene, source: source)
        return true
    }

    /// The scene ⌃⌥Z would go back to, if it still exists.
    var previousScene: SavedScene? {
        let history = SceneHistory(current: activeSceneID, previous: previousSceneID)
        return history.previousScene(among: store.scenes.map(\.id)).flatMap { id in store.scenes.first { $0.id == id } }
    }

    /// The scene most recently switched to, if it still exists.
    var currentScene: SavedScene? {
        store.scenes.first { $0.id == activeSceneID }
    }

    // MARK: Deleting a scene

    /// Delete <scene>… in the scene bar and the menu: asks first, since the scene's
    /// saved layouts go with it. The question shows in front of every window and
    /// takes Return (delete) and Esc (cancel) without activating Setpiece, so
    /// the app you're in stays active (see `ConfirmPanelController`).
    func confirmDeleteScene(_ scene: SavedScene) {
        // After the menu that asked has closed, so it doesn't take the key window back.
        Task { @MainActor in
            let text = DeleteScene.confirmation(for: scene)
            confirmPanel.ask(title: text.message, message: text.info, confirmTitle: text.deleteButton,
                             destructive: true) { [weak self] confirmed in
                guard confirmed else { return }
                self?.deleteScene(scene.id)
            }
        }
    }

    /// Removes a scene, and with it what pointed at it: the active and previous
    /// scene (see `DeleteScene.history`) and notifications held for it. Its apps
    /// and windows stay as they are; nothing is quit or hidden.
    func deleteScene(_ id: SavedScene.ID) {
        guard let scene = store.scenes.first(where: { $0.id == id }) else { return }
        let history = DeleteScene.history(SceneHistory(current: activeSceneID, previous: previousSceneID), deleting: id)
        if activeSceneID != history.current { activeSceneID = history.current }
        if previousSceneID != history.previous { previousSceneID = history.previous }
        let remaining = DeleteScene.held(held, deleting: id)
        if remaining != held {
            held = remaining
            saveHeld()
        }
        store.delete(id)
        status = "Deleted \(scene.name)"
    }

    /// Restores and waits until it's done, for Shortcuts actions that run in sequence.
    /// nil when a newer restore took over before this one finished.
    func restoreAndWait(_ scene: SavedScene, source: ActionSource = .app) async -> LayoutEngine.Report? {
        restore(scene, source: source)
        await restoreTask?.value
        return lastRestoreReport?.scene == scene.id ? lastRestoreReport?.report : nil
    }
    @ObservationIgnored private var lastRestoreReport: (scene: SavedScene.ID, report: LayoutEngine.Report)?

    // MARK: Wallpaper

    /// "Use Current": the wallpaper on screen now becomes the scene's, and turns
    /// wallpaper switching on for it. Returns notes for displays it couldn't save.
    @discardableResult
    func useCurrentWallpaper(for id: SavedScene.ID) -> [String] {
        guard var scene = store.scenes.first(where: { $0.id == id }) else { return [] }
        let notes = engine.useCurrentWallpaper(in: &scene)
        scene.changesWallpaper = true
        store.upsert(scene)
        status = notes.isEmpty ? "\(scene.name) uses the current wallpaper" : notes.joined(separator: "; ")
        return notes
    }

    func setChangesWallpaper(_ on: Bool, for id: SavedScene.ID) {
        guard var scene = store.scenes.first(where: { $0.id == id }) else { return }
        scene.changesWallpaper = on
        store.upsert(scene)
    }

    // MARK: Open items

    /// Adds files or links to what the scene opens on the first switch in each day.
    func addOpenItems(_ urls: [URL], to id: SavedScene.ID) {
        guard var scene = store.scenes.first(where: { $0.id == id }), !urls.isEmpty else { return }
        let items = OpenItemsPolicy.adding(urls, to: scene.openItemURLs)
        scene.openItems = items.isEmpty ? nil : items
        store.upsert(scene)
        status = "\(scene.name) opens \(items.count) items on the first switch each day"
    }

    func removeOpenItem(_ url: URL, from id: SavedScene.ID) {
        guard var scene = store.scenes.first(where: { $0.id == id }) else { return }
        let items = OpenItemsPolicy.removing(url, from: scene.openItemURLs)
        scene.openItems = items.isEmpty ? nil : items
        store.upsert(scene)
        status = "Removed \(OpenItemsPolicy.shortLabel(url)) from \(scene.name)"
    }

    func clearOpenItems(of id: SavedScene.ID) {
        guard var scene = store.scenes.first(where: { $0.id == id }) else { return }
        scene.openItems = nil
        store.upsert(scene)
        status = "\(scene.name) opens no items"
    }

    /// Add Files…: an Open panel.
    func chooseOpenItemFiles(for scene: SavedScene) {
        addOpenItems(OpenItemsPicker.chooseFiles(sceneName: scene.name), to: scene.id)
    }

    /// Add Link…: asks for an address in a prompt that comes to the front and takes
    /// typing (`TextPromptController`, as Add Site… uses). Something that isn't a link
    /// or path gets an error under the field, and the prompt stays open.
    func askForOpenItemLink(for scene: SavedScene) {
        // After the menu that asked has closed, so it doesn't take the key window back.
        Task { @MainActor in
            textPrompt.ask(title: AddLinkPrompt.title(sceneName: scene.name),
                           message: AddLinkPrompt.message(sceneName: scene.name),
                           placeholder: AddLinkPrompt.placeholder, confirmTitle: AddLinkPrompt.confirmTitle,
                           validate: { AddLinkPrompt.error(for: $0) }
            ) { text in
                guard let text, let url = OpenItemsPolicy.item(from: text) else { return }
                self.addOpenItems([url], to: scene.id)
            }
        }
    }

    // MARK: Sites and folders

    /// Pins a site or folder to a scene's bar (see `ScenePins.adding`). Returns
    /// whether it was added.
    @discardableResult
    func addPin(_ url: URL, to id: SavedScene.ID) -> Bool {
        guard let scene = store.scenes.first(where: { $0.id == id }) else { return false }
        guard let pin = ScenePins.normalized(url) else {
            status = "Not a site or folder: \(url.absoluteString)"
            return false
        }
        let name = ScenePins.name(pin)
        if ScenePins.contains(pin, in: scene) {
            status = "\(name) is already in \(scene.name)"
            return false
        }
        store.upsert(ScenePins.adding(pin, to: scene))
        status = "Added \(name) to \(scene.name)"
        return true
    }

    func removePin(_ url: URL, from id: SavedScene.ID) {
        guard let scene = store.scenes.first(where: { $0.id == id }) else { return }
        store.upsert(ScenePins.removing(url, from: scene))
        status = "Removed \(ScenePins.name(url)) from \(scene.name)"
    }

    /// Opens a pin from the bar: a site in the default browser, a folder in Finder.
    /// A folder that's gone (checked now, not when the bar was drawn) asks where it went.
    func openPin(_ url: URL, in scene: SavedScene) {
        if ScenePins.isMissing(url, fileExists: { FileManager.default.fileExists(atPath: $0) }) {
            locateMovedFolder(url, in: scene)
            return
        }
        // A site Arc opens goes to the Arc space the scene keeps to, as a tab there.
        if ScenePins.kind(of: url) == .site, let space = scene.arcSpace, SceneArcOpener.opensInArc(url) {
            if let message = SceneArcOpener.open(url, in: space) { status = message }
            return
        }
        // A site Dia opens goes to the Dia profile the scene keeps to, as a tab there.
        if ScenePins.kind(of: url) == .site, let profile = scene.diaProfile, SceneDiaOpener.opensInDia(url) {
            if let message = SceneDiaOpener.open(url, profile: profile) { status = message }
            return
        }
        // A site goes to the browser profile the scene keeps to, when it names one.
        if ScenePins.kind(of: url) == .site, let chosen = scene.browserProfiles, !chosen.isEmpty {
            Task { @MainActor in
                if let result = await SceneBrowserOpener.open(url, chosen: chosen, background: false) {
                    guard let failure = result.failure else { return }
                    status = "Couldn't open \(ScenePins.name(url)) in \(result.target.kind.appName)'s profile: \(failure)"
                }
                NSWorkspace.shared.open(url)
            }
            return
        }
        if ScenePins.kind(of: url) == .folder {
            openFolderPin(url)
            return
        }
        NSWorkspace.shared.open(url)
    }

    /// A pinned folder: a Finder window already showing it comes forward (un-minimized
    /// if need be) instead of a second one opening; otherwise Finder opens it. Either
    /// way the window is the scene's, since it shows one of the scene's folders
    /// (`FinderTidy.folders(of:)`). Finder's windows are read once, here, over the
    /// Automation permission Setpiece already uses for Finder; if that read fails,
    /// or Finder isn't running, the folder just opens.
    private func openFolderPin(_ url: URL) {
        let folder = ScenePins.path(of: url)
        guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: BrowserKind.finder.rawValue).first
        else {
            NSWorkspace.shared.open(url)
            OpenFinderFolders.shared.insert(folder)
            return
        }
        let (live, failure) = Browsers.withTabs(LiveWindows.of(finder), kind: .finder)
        let windows = live.map { FinderTidy.Window(folders: $0.browser?.urls, isMinimized: $0.element.isMinimized) }
        if failure == nil { OpenFinderFolders.shared.update(windows) }
        if failure == nil, let i = FinderTidy.windowToReuse(for: folder, among: windows) {
            let window = live[i].element
            if windows[i].isMinimized { _ = window.set(minimized: false) }
            if finder.isHidden { finder.unhide() }
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            finder.activate()
        } else {
            NSWorkspace.shared.open(url)
            OpenFinderFolders.shared.insert(folder)
        }
    }

    /// The browser profile a scene keeps to in `browser`; nil for Any Profile.
    func setBrowserProfile(_ directory: String?, browser: BrowserKind, for id: SavedScene.ID) {
        guard var scene = store.scenes.first(where: { $0.id == id }) else { return }
        var profiles = scene.browserProfiles ?? [:]
        profiles[browser.rawValue] = directory
        scene.browserProfiles = profiles.isEmpty ? nil : profiles
        store.upsert(scene)
        let name = directory.flatMap { SceneBrowserProfiles.name(of: $0, among: ChromiumProfiles.load(browser)) } ?? directory
        status = name.map { "\(scene.name) keeps to \(browser.appName)'s \($0) profile" }
            ?? "\(scene.name): \(browser.appName) in any profile"
    }

    /// The Arc space a scene keeps to; nil for Any Space.
    func setArcSpace(_ space: SceneArcSpace?, for id: SavedScene.ID) {
        guard var scene = store.scenes.first(where: { $0.id == id }) else { return }
        scene.arcSpace = space
        store.upsert(scene)
        status = space.map { "\(scene.name) keeps to Arc's \($0.title) space" } ?? "\(scene.name): Arc in any space"
    }

    /// The Dia profile a scene keeps to, by name; nil for Any Profile.
    func setDiaProfile(_ name: String?, for id: SavedScene.ID) {
        guard var scene = store.scenes.first(where: { $0.id == id }) else { return }
        scene.diaProfile = name
        store.upsert(scene)
        status = name.map { "\(scene.name) keeps to Dia's \($0) profile" } ?? "\(scene.name): Dia in any profile"
    }

    /// Add Site…: asks for an address in a prompt that comes to the front and takes
    /// typing (`TextPromptController`).
    func askForSite(for scene: SavedScene) {
        // After the menu that asked has closed, so it doesn't take the key window back.
        Task { @MainActor in
            textPrompt.ask(title: "Add a Site to \(scene.name)",
                           message: "It waits in the scene bar; one click opens it in your browser.",
                           placeholder: "figma.com", confirmTitle: "Add",
                           validate: { ScenePins.site(from: $0) == nil ? "Type a web address, like figma.com" : nil }
            ) { text in
                guard let text, let url = ScenePins.site(from: text) else { return }
                self.addPin(url, to: scene.id)
            }
        }
    }

    /// Add Folder…: an Open panel for folders, brought to the front (`FrontOpenPanel`).
    func chooseFolder(for scene: SavedScene) {
        Task { @MainActor in
            let panel = NSOpenPanel()
            panel.title = "Pin a folder to \(scene.name)"
            panel.message = "It waits in the scene bar; one click opens it in Finder."
            panel.prompt = "Choose Folder"
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.allowsMultipleSelection = true
            FrontOpenPanel.show(panel) { urls in
                for url in urls { self.addPin(url, to: scene.id) }
            }
        }
    }

    /// A pinned folder that moved: choose where it is now, keeping its place in the row.
    func locateMovedFolder(_ url: URL, in scene: SavedScene) {
        Task { @MainActor in
            let panel = NSOpenPanel()
            panel.title = "Where is \(ScenePins.name(url))?"
            panel.message = ScenePins.movedMessage(url, sceneName: scene.name)
            panel.prompt = "Choose Folder"
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.allowsMultipleSelection = false
            FrontOpenPanel.show(panel) { urls in
                guard let new = urls.first,
                      let current = self.store.scenes.first(where: { $0.id == scene.id }) else { return }
                self.store.upsert(ScenePins.replacing(url, with: new, in: current))
                self.status = "\(ScenePins.name(url)) in \(scene.name) now points to \(OpenItemsPolicy.label(new))"
            }
        }
    }

    /// Whether Add Front Browser Tab has a browser to read. Cheap: no AppleScript,
    /// just the running apps, so the menu can ask every time it's drawn.
    var anyBrowserRunning: Bool {
        BrowserKind.allCases.contains { $0 != .finder && runningBundleIDs.contains($0.rawValue) }
    }

    /// Add Front Browser Tab: the showing tab of the frontmost browser window. Reading
    /// it needs the Automation permission for that browser; when it fails, a notice
    /// says why (and offers System Settings) instead of failing silently.
    func addFrontBrowserTab(to scene: SavedScene) {
        Task { @MainActor in
            guard let kind = FrontItems.browser(frontToBack: WindowServer.frontToBackBundleIDs(),
                                                running: runningBundleIDs) else {
                explain(title: "No browser is open",
                        message: "Open a page in Safari, Chrome, Brave, Edge or Arc, then try again.")
                return
            }
            switch Browsers.run(FrontItems.frontTabScript(kind)) {
            case .failure(let failure):
                explainFailure(failure, reading: "\(kind.appName)'s front tab", app: kind.appName)
            case .success(let text):
                guard let url = ScenePins.site(from: text) else {
                    explain(title: "\(kind.appName)'s front tab isn't a website",
                            message: text.isEmpty ? "Its front window has no page open."
                                : "\(text) can't be pinned: only http and https pages can.")
                    return
                }
                addPin(url, to: scene.id)
            }
        }
    }

    /// Add Front Finder Folder: the folder the front Finder window shows.
    func addFrontFinderFolder(to scene: SavedScene) {
        Task { @MainActor in
            switch Browsers.run(FrontItems.frontFinderFolderScript) {
            case .failure(let failure):
                // -1728 / -1700: no Finder window, or one showing Recents, AirDrop or a search.
                if failure.number == -1728 || failure.number == -1700 {
                    explain(title: "No Finder folder is open",
                            message: "Open the folder in a Finder window, then try again. Recents, AirDrop and searches aren't folders.")
                } else {
                    explainFailure(failure, reading: "Finder's front window", app: "Finder")
                }
            case .success(let path):
                guard !path.isEmpty else { return }
                addPin(URL(filePath: path, directoryHint: .isDirectory), to: scene.id)
            }
        }
    }

    /// Adds what was dropped on the scene bar to the active scene: folders and web
    /// addresses. Anything else (a file, a mail message) is refused with a status line.
    func addDropped(_ urls: [URL]) {
        guard let scene = SceneBar.activeScene(in: self) else { return }
        let pins = urls.compactMap { url in
            ScenePins.dropped(url) { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        }
        guard !pins.isEmpty else {
            status = "Drop a folder or a web address to add it to \(scene.name)"
            return
        }
        for pin in pins { addPin(pin, to: scene.id) }
    }

    /// A notice in front, with one button: why a quick add didn't work.
    private func explain(title: String, message: String) {
        status = title
        confirmPanel.ask(title: title, message: message, confirmTitle: "OK", destructive: false,
                         showsCancel: false) { _ in }
    }

    private func explainFailure(_ failure: Browsers.Failure, reading what: String, app: String) {
        guard failure.number == -1743 else {
            explain(title: "Couldn't read \(what)", message: failure.description)
            return
        }
        status = "Not allowed to read \(what)"
        confirmPanel.ask(title: "Setpiece can't read \(what)",
                         message: "Allow Setpiece to control \(app) in System Settings › Privacy & Security › Automation, then try again.",
                         confirmTitle: "Open Settings", destructive: false) { open in
            guard open, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") else { return }
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Notes

    /// Sets or clears (nil or blank text) a scene's note.
    func setNote(_ text: String?, for id: SavedScene.ID) {
        guard var scene = store.scenes.first(where: { $0.id == id }) else { return }
        scene.note = text.flatMap { SceneNote(text: $0) }
        store.upsert(scene)
        status = scene.note == nil ? "Cleared the note for \(scene.name)" : "Left a note for \(scene.name)"
    }

    /// Opens the editor; saving sets the note.
    func editNote(_ scene: SavedScene) {
        noteEditor.open(sceneName: scene.name, text: scene.note?.text ?? "", actionTitle: "Save Note") { [weak self] text in
            self?.setNote(text, for: scene.id)
        }
    }

    /// Opens the editor; its Sleep button saves the note and starts the sleep countdown.
    func sleepWithNote(_ scene: SavedScene) {
        noteEditor.open(sceneName: scene.name, text: scene.note?.text ?? "", actionTitle: "Sleep") { [weak self] text in
            guard let self else { return }
            self.setNote(text, for: scene.id)
            if let current = self.store.scenes.first(where: { $0.id == scene.id }) { self.sleep(current) }
        }
    }

    // MARK: Sleep

    struct SleepReport: Codable {
        /// Apps asked to quit.
        var apps: [String] = []
        var quit: [String] = []
        var stillOpen: [String] = []
        var freedBytes: UInt64 = 0
        var windowsRemembered = 0
        var cancelled = false
        /// None of the scene's apps were open; it was only marked asleep.
        var markedOnly = false
        /// Started by a link while links may not quit apps: the scene was saved and
        /// its apps hidden, and they were left running (`apps` lists them).
        var leftRunning = false
        var hidden: [String] = []
    }

    /// Starts the countdown, then quits the scene's open apps and remembers what
    /// they had open. Restoring the scene wakes it.
    /// Returns the apps the countdown will quit; empty when nothing was open and
    /// the scene was only marked asleep, or when a link may not quit apps (then
    /// it's saved and its apps hidden at once, and they keep running).
    @discardableResult
    func sleep(_ scene: SavedScene, source: ActionSource = .app) -> [String] {
        restoreTask?.cancel()
        tidier.resume()
        let running = NSWorkspace.shared.runningApplications.compactMap { app -> HidePolicy.RunningApp? in
            guard let id = app.bundleIdentifier else { return nil }
            return .init(bundleID: id, isRegular: app.activationPolicy == .regular, isHidden: app.isHidden)
        }
        let active = store.scenes.first { $0.id == activeSceneID }
        let apps = SleepPolicy.appsToQuit(scene: scene.bundleIDs, running: running,
                                          activeSceneApps: Set(active?.bundleIDs ?? []),
                                          sleepingActiveScene: active?.id == scene.id,
                                          own: Bundle.main.bundleIdentifier)
        guard !apps.isEmpty else {
            // Nothing open: just mark it asleep.
            var asleep = scene
            asleep.sleep = SleepState(since: .now, runningBundleIDs: [], displayKey: DisplaySetup.key(),
                                      layout: Layout(windows: [], capturedAt: .now))
            store.upsert(asleep)
            status = "\(scene.name) is asleep (none of its apps were open)"
            writeLastRun(LastRun(action: "sleep", scene: scene.name, sleep: SleepReport(markedOnly: true)))
            return []
        }
        guard LinkQuitPolicy.mayQuitApps(source: source, linksMayQuitApps: AppSettings.shared.linksMayQuitApps) else {
            sleepWithoutQuitting(scene, apps: apps)
            return []
        }
        status = "Sleeping \(scene.name)…"
        sleepCountdown.start(sceneName: scene.name, apps: apps, onFinish: { [weak self] in
            Task { await self?.finishSleep(scene.id, apps: apps) }
        }, onCancel: { [weak self] _ in
            self?.status = "Sleep of \(scene.name) cancelled; nothing quit"
            self?.writeLastRun(LastRun(action: "sleep", scene: scene.name,
                                       sleep: SleepReport(apps: apps, cancelled: true)))
        })
        return apps
    }

    /// A link's sleep while links may not quit apps: remembers what the scene has
    /// open, as a sleep does, then hides its apps instead of quitting them. No
    /// countdown, since nothing quits. Restoring the scene wakes it as usual.
    private func sleepWithoutQuitting(_ scene: SavedScene, apps: [String]) {
        let displays = DisplaySetup.current()
        let (layout, _) = engine.snapshot(bundleIDs: apps, displays: displays)
        var hiding = LayoutEngine.Report()
        engine.hide(apps, report: &hiding)
        var asleep = scene
        asleep.sleep = SleepState(since: .now, runningBundleIDs: apps, displayKey: DisplaySetup.key(displays),
                                  layout: layout)
        store.upsert(asleep)
        let note = LinkQuitPolicy.leftRunningNote(apps.count)
        status = "\(scene.name) is asleep, hidden; \(note)"
        writeLastRun(LastRun(action: "sleep", scene: scene.name, notes: [note],
                             sleep: SleepReport(apps: apps, windowsRemembered: layout.windows.count,
                                                leftRunning: true, hidden: hiding.hidden)))
    }

    /// The countdown reached zero.
    private func finishSleep(_ id: SavedScene.ID, apps: [String]) async {
        guard var scene = store.scenes.first(where: { $0.id == id }) else { return }
        let displays = DisplaySetup.current()
        let (layout, _) = engine.snapshot(bundleIDs: apps, displays: displays)
        // Politely: an app with unsaved changes asks, and stays open if told to.
        let outcome = await GracefulQuit.run(apps)
        let report = SleepReport(
            apps: apps,
            quit: outcome.quit,
            stillOpen: outcome.stillOpen,
            freedBytes: outcome.freedBytes,
            windowsRemembered: layout.windows.count)
        scene.sleep = SleepState(since: .now, runningBundleIDs: apps, displayKey: DisplaySetup.key(displays),
                                 layout: layout, stillOpen: report.stillOpen, freedBytes: report.freedBytes)
        store.upsert(scene)
        let freed = ByteCountFormatter.string(fromByteCount: Int64(report.freedBytes), countStyle: .memory)
        status = "\(scene.name) is asleep: quit \(report.quit.count) apps, about \(freed) freed"
            + (report.stillOpen.isEmpty ? "" : "; still open: \(report.stillOpen.joined(separator: ", "))")
        writeLastRun(LastRun(action: "sleep", scene: scene.name, sleep: report))
    }

    // MARK: URL scheme

    /// setpiece://capture?name=Coding   saves open windows into that scene (created if missing)
    /// setpiece://restore?name=Coding   restores it
    /// setpiece://previous              goes back to the previous scene (⌃⌥Z)
    /// setpiece://sleep?name=Coding     sleeps it after the countdown; restore wakes it
    /// setpiece://cancel                calls off a sleep countdown
    /// setpiece://note?name=Coding&text=…   leaves a note (empty text clears it)
    /// sleep also takes &note=…, like the Sleep Scene shortcut
    /// setpiece://shortcut?name=Coding&shortcut=Focus%20On   runs that Shortcut on the way in (empty clears)
    /// setpiece://wallpaper?name=Coding        uses the wallpaper on screen now ("Use Current")
    /// setpiece://wallpaper?name=Coding&change=0   stops (1: starts) switching wallpaper for it
    /// setpiece://openitems?name=Coding&add=<URL or path>   adds an item (add= can repeat)
    /// setpiece://openitems?name=Coding&remove=<URL or path>   removes one; &clear=1 removes all
    /// setpiece://schedule?name=Coding&days=mon,tue&time=09:00   restores it then each week (days=off clears)
    /// setpiece://schedule-fired?name=Coding   runs its schedule now; ?at=2026-11-30T09:00 as if that minute came
    /// setpiece://notifications?hold=1   holds other scenes' notifications (0 stops); without hold, reports
    /// setpiece://watch?on=1&sites=1   suggests scenes for apps (and sites) you start using (on=0 stops)
    /// setpiece://suggest?app=com.figma.Desktop   asks now which scene an app fits (or site=<URL>; &card=0 skips the card)
    /// setpiece://arrange?name=Coding&style=columns   main-stack|columns|center|quarters|none; also &ratio=0.6&gap=8
    /// setpiece://exit?name=Coding&policy=quit     what switching into it does with other apps
    ///                                                  (hide, quit, leave; default uses Settings')
    /// setpiece://tour   opens the tour (first-run walkthrough) from its first page
    /// setpiece://adjust?name=Coding  opens Adjust Layout for it (needs no Accessibility access)
    /// Each writes its outcome to `lastRunURL`.
    /// Links quit no apps (sleep, the Quit exit policy on restore, previous,
    /// schedule-fired, display-changed) unless Settings › Let links quit apps is on.
    func handle(_ url: URL) {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let name = items.first { $0.name == "name" }?.value ?? "Scene"
        // Watching and suggesting don't need Accessibility (a Switch from the card checks it).
        switch url.host() {
        case "watch":
            if let on = items.first(where: { $0.name == "on" })?.value { activityWatcher.setOn(on != "0") }
            if let sites = items.first(where: { $0.name == "sites" })?.value { activityWatcher.setWatchesSites(sites != "0") }
            writeLastRun(LastRun(action: "watch", scene: "",
                                 watch: WatchReport(on: activityWatcher.isOn, sites: activityWatcher.watchesSites,
                                                    appleIntelligence: activityWatcher.availability.reason ?? "available")))
            return
        case "suggest":
            let app = items.first { $0.name == "app" }?.value
            let site = items.first { $0.name == "site" }?.value
            let card = items.first { $0.name == "card" }?.value != "0"
            Task {
                let report = await activityWatcher.suggestNow(bundleID: app, site: site, showCard: card)
                writeLastRun(LastRun(action: "suggest", scene: report.scene ?? "", error: report.error,
                                     suggestion: report))
            }
            return
        case "tour":
            // setpiece://tour: replays the tour from its first page (no Accessibility needed).
            let wasCompleted = AppSettings.shared.onboardingCompleted
            OnboardingWindowController.shared.show()
            writeLastRun(LastRun(action: "tour", scene: "",
                                 tour: TourReport(pages: OnboardingPage.allCases.map(\.rawValue),
                                                  completedBefore: wasCompleted)))
            return
        case "adjust":
            // The editor only reads and writes the store, so it opens without Accessibility access.
            guard let scene = store.scenes.first(where: { $0.name == name }) else {
                writeLastRun(LastRun(action: "adjust", scene: name, error: "no scene named \(name)"))
                return
            }
            adjustLayout(scene)
            writeLastRun(LastRun(action: "adjust", scene: name, notes: ["Adjust Layout open; nothing changes until Save"],
                                 arrangement: scene.arrangement))
            return
        default:
            break
        }
        guard refreshTrust() else {
            writeLastRun(LastRun(action: url.host() ?? "?", scene: name,
                                 error: "Setpiece has no Accessibility access"))
            return
        }
        switch url.host() {
        case "capture":
            // A scene this link creates takes every open window, as the link always
            // did; an existing one (even with no apps) captures just its own apps.
            let existing = store.scenes.first { $0.name == name }
            var scene = existing ?? SavedScene(name: name, bundleIDs: [])
            let notes = engine.capture(into: &scene, everything: existing == nil)
            store.upsert(scene)
            status = "Saved \(name)"
            let windows = scene.layouts[DisplaySetup.key()]?.windows ?? []
            writeLastRun(LastRun(action: "capture", scene: name,
                                 wallpapers: scene.wallpaperEnabled ? scene.wallpapers : nil,
                                 changesWallpaper: scene.wallpaperEnabled,
                                 captured: windows.map { w in
                                     "\(w.bundleID): \(w.title)"
                                         + (w.tabs.map { " [\($0.urls.count) \(BrowserKind(bundleID: w.bundleID)?.itemName ?? "tabs")]" } ?? "")
                                 },
                                 notes: notes.isEmpty ? nil : notes))
        case "restore":
            guard let scene = store.scenes.first(where: { $0.name == name }) else {
                writeLastRun(LastRun(action: "restore", scene: name, error: "no scene named \(name)"))
                return
            }
            restore(scene, source: .link)
        case "sleep":
            guard let scene = store.scenes.first(where: { $0.name == name }) else {
                writeLastRun(LastRun(action: "sleep", scene: name, error: "no scene named \(name)"))
                return
            }
            if let note = items.first(where: { $0.name == "note" })?.value {
                setNote(note, for: scene.id)
            }
            sleep(store.scenes.first { $0.id == scene.id } ?? scene, source: .link)
        case "note":
            guard let scene = store.scenes.first(where: { $0.name == name }) else {
                writeLastRun(LastRun(action: "note", scene: name, error: "no scene named \(name)"))
                return
            }
            let text = items.first { $0.name == "text" }?.value ?? ""
            setNote(text, for: scene.id)
            writeLastRun(LastRun(action: "note", scene: name,
                                 noteShown: store.scenes.first { $0.id == scene.id }?.note?.text))
        case "shortcut":
            guard let scene = store.scenes.first(where: { $0.name == name }) else {
                writeLastRun(LastRun(action: "shortcut", scene: name, error: "no scene named \(name)"))
                return
            }
            setShortcut(items.first { $0.name == "shortcut" }?.value, for: scene.id)
            writeLastRun(LastRun(action: "shortcut", scene: name,
                                 shortcutName: store.scenes.first { $0.id == scene.id }?.shortcutName))
        case "trigger":
            // setpiece://trigger?name=Desk&display=<UUID or name>&on=connect|disconnect|off
            guard let scene = store.scenes.first(where: { $0.name == name }) else {
                writeLastRun(LastRun(action: "trigger", scene: name, error: "no scene named \(name)"))
                return
            }
            let on = items.first { $0.name == "on" }?.value ?? "connect"
            let wanted = items.first { $0.name == "display" }?.value ?? ""
            if on == "off" {
                setDisplayTrigger(nil, for: scene.id)
            } else {
                let choices = TriggerDisplay.choices(attached: DisplayWatcher.attached(),
                                                     saved: store.scenes.compactMap(\.displayTrigger))
                guard ["connect", "disconnect"].contains(on),
                      let display = choices.first(where: { $0.id == wanted }) ?? choices.first(where: { $0.name == wanted })
                else {
                    writeLastRun(LastRun(action: "trigger", scene: name,
                                         error: "need display=<UUID or name of an attached display> and on=connect|disconnect|off"))
                    return
                }
                setDisplayTrigger(DisplayTrigger(displayID: display.id, displayName: display.name,
                                                 onDisconnect: on == "disconnect"), for: scene.id)
            }
            writeLastRun(LastRun(action: "trigger", scene: name,
                                 displayTrigger: store.scenes.first { $0.id == scene.id }?.displayTrigger))
        case "display-changed":
            // For checking triggers without unplugging anything:
            // setpiece://display-changed?connected=<UUID>&disconnected=<UUID>
            let change = DisplayChange(connected: Set(items.filter { $0.name == "connected" }.compactMap(\.value)),
                                       disconnected: Set(items.filter { $0.name == "disconnected" }.compactMap(\.value)))
            if DisplayTriggerPolicy.scene(for: change, among: store.scenes) == nil {
                writeLastRun(LastRun(action: "display-changed", scene: "", error: "no scene's trigger matches"))
            } else {
                displaysChanged(change, source: .link)
            }
        case "schedule":
            // setpiece://schedule?name=Work&days=mon,tue,wed&time=09:00   (days=off, or &off, clears)
            guard let scene = store.scenes.first(where: { $0.name == name }) else {
                writeLastRun(LastRun(action: "schedule", scene: name, error: "no scene named \(name)"))
                return
            }
            let daysText = items.first { $0.name == "days" }?.value
            if daysText == "off" || items.contains(where: { $0.name == "off" }) {
                setSchedule(nil, for: scene.id)
            } else {
                // Either part left out keeps what the scene has.
                let timeText = items.first { $0.name == "time" }?.value
                let days = daysText.map { Weekday.parse($0) } ?? scene.schedule?.daySet
                let time = timeText.map { SceneSchedule.parseTime($0) } ?? scene.schedule.map { (hour: $0.hour, minute: $0.minute) }
                guard let days, !days.isEmpty, let time else {
                    writeLastRun(LastRun(action: "schedule", scene: name,
                                         error: "need days=mon,tue,…|weekdays|weekends|daily|off and time=HH:MM (24-hour)"))
                    return
                }
                setSchedule(SceneSchedule(days: days, hour: time.hour, minute: time.minute), for: scene.id)
            }
            let updated = store.scenes.first { $0.id == scene.id }
            writeLastRun(LastRun(action: "schedule", scene: name, schedule: updated?.schedule,
                                 nextRun: updated.flatMap(nextScheduledRun)))
        case "schedule-fired":
            // For checking schedules without waiting:
            // setpiece://schedule-fired?name=Work         runs Work's schedule now
            // setpiece://schedule-fired?at=2026-11-30T09:00   as if that minute (local time, or with a UTC offset) came
            let calendar = SchedulePolicy.currentCalendar()
            if let atText = items.first(where: { $0.name == "at" })?.value {
                guard let at = SchedulePolicy.parseDate(atText, calendar: calendar) else {
                    writeLastRun(LastRun(action: "schedule-fired", scene: "", error: "at= needs yyyy-MM-ddTHH:mm"))
                    return
                }
                guard let (scene, schedule) = SchedulePolicy.due(at: at, among: store.scenes, calendar: calendar) else {
                    writeLastRun(LastRun(action: "schedule-fired", scene: "", error: "no scene's schedule fires at \(atText)"))
                    return
                }
                scheduleFired(scene, schedule, source: .link)
            } else {
                guard let scene = store.scenes.first(where: { $0.name == name }) else {
                    writeLastRun(LastRun(action: "schedule-fired", scene: name, error: "no scene named \(name)"))
                    return
                }
                guard let schedule = scene.schedule, !schedule.daySet.isEmpty else {
                    writeLastRun(LastRun(action: "schedule-fired", scene: name, error: "\(name) has no schedule"))
                    return
                }
                scheduleFired(scene, schedule, source: .link)
            }
        case "wallpaper":
            guard let scene = store.scenes.first(where: { $0.name == name }) else {
                writeLastRun(LastRun(action: "wallpaper", scene: name, error: "no scene named \(name)"))
                return
            }
            var notes: [String] = []
            if let change = items.first(where: { $0.name == "change" })?.value {
                setChangesWallpaper(change != "0", for: scene.id)
            } else {
                notes = useCurrentWallpaper(for: scene.id)
            }
            let updated = store.scenes.first { $0.id == scene.id }
            writeLastRun(LastRun(action: "wallpaper", scene: name,
                                 wallpapers: updated?.wallpapers, changesWallpaper: updated?.wallpaperEnabled,
                                 notes: notes.isEmpty ? nil : notes))
        case "openitems":
            guard let scene = store.scenes.first(where: { $0.name == name }) else {
                writeLastRun(LastRun(action: "openitems", scene: name, error: "no scene named \(name)"))
                return
            }
            var errors: [String] = []
            let parse = { (key: String) -> [URL] in
                items.filter { $0.name == key }.compactMap(\.value).compactMap { text in
                    let url = OpenItemsPolicy.item(from: text)
                    if url == nil { errors.append("not a link or path: \(text)") }
                    return url
                }
            }
            let add = parse("add"), remove = parse("remove")
            if items.contains(where: { $0.name == "clear" && $0.value != "0" }) { clearOpenItems(of: scene.id) }
            for url in remove { removeOpenItem(url, from: scene.id) }
            addOpenItems(add, to: scene.id)
            let updated = store.scenes.first { $0.id == scene.id }
            writeLastRun(LastRun(action: "openitems", scene: name,
                                 error: errors.isEmpty ? nil : errors.joined(separator: "; "),
                                 openItems: (updated?.openItemURLs ?? []).map { OpenItemsPolicy.label($0) },
                                 openItemsOpenedAt: updated?.openItemsOpenedAt))
        case "arrange":
            guard let scene = store.scenes.first(where: { $0.name == name }) else {
                writeLastRun(LastRun(action: "arrange", scene: name, error: "no scene named \(name)"))
                return
            }
            let styleName = items.first { $0.name == "style" }?.value
            let number = { (key: String) in items.first { $0.name == key }?.value.flatMap(Double.init) }
            let parsed: Arrangement.Style?? = styleName.map(Arrangement.parse(style:)) ?? .some(scene.arrangement?.style)
            guard let style = parsed else {
                writeLastRun(LastRun(action: "arrange", scene: name,
                                     error: "style must be main-stack, columns, center, quarters or none"))
                return
            }
            var arrangement = style.map { Arrangement(style: $0, mainRatio: scene.arrangement?.mainRatio ?? Arrangement.defaultRatio,
                                                      gap: scene.arrangement?.gap ?? Arrangement.defaultGap) }
            if let ratio = number("ratio") { arrangement?.mainRatio = ratio }
            if let gap = number("gap") { arrangement?.gap = gap }
            let results = setArrangement(arrangement, for: scene.id)
            writeLastRun(LastRun(action: "arrange", scene: name,
                                 notes: results == nil && arrangement != nil ? ["not the active scene: arranges on its next restore"] : nil,
                                 arrangement: store.scenes.first { $0.id == scene.id }?.arrangement,
                                 arranged: results))
        case "exit":
            // setpiece://exit?name=Coding&policy=hide|quit|leave|default
            guard let scene = store.scenes.first(where: { $0.name == name }) else {
                writeLastRun(LastRun(action: "exit", scene: name, error: "no scene named \(name)"))
                return
            }
            guard let choice = ExitPolicy.urlValue(items.first { $0.name == "policy" }?.value) else {
                writeLastRun(LastRun(action: "exit", scene: name, error: "need policy=hide|quit|leave|default"))
                return
            }
            setExitPolicy(choice.policy, for: scene.id)
            let saved = store.scenes.first { $0.id == scene.id }?.exitPolicy
            writeLastRun(LastRun(action: "exit", scene: name, exitPolicy: saved?.rawValue ?? "default",
                                 effectiveExitPolicy: ExitPolicy.effective(scene: saved, default: AppSettings.shared.exitPolicy).rawValue))
        case "cancel":
            // A sleep countdown, or a Quit policy's countdown (whose apps are then hidden).
            if !sleepCountdown.cancel() {
                writeLastRun(LastRun(action: "cancel", scene: "", error: "no countdown running"))
            }
        case "notifications":
            if let hold = items.first(where: { $0.name == "hold" })?.value {
                guard ["0", "1"].contains(hold) else {
                    writeLastRun(LastRun(action: "notifications", scene: "", error: "need hold=1 or hold=0"))
                    return
                }
                holdNotifications = hold == "1"
                status = holdNotifications ? "Holding other scenes' notifications" : "Not holding notifications"
            }
            writeLastRun(LastRun(action: "notifications", scene: currentScene?.name ?? "",
                                 notifications: notificationReport()))
        case "previous":
            if !restorePreviousScene(source: .link) {
                writeLastRun(LastRun(action: "previous", scene: "", error: "no previous scene"))
            }
        default:
            writeLastRun(LastRun(action: url.host() ?? "?", scene: name, error: "unknown action"))
        }
    }

    struct LastRun: Codable {
        var action: String
        var scene: String
        var finishedAt = Date()
        var error: String?
        /// capture and wallpaper: the scene's saved wallpapers by display UUID.
        var wallpapers: [String: DisplayWallpaper]?
        var changesWallpaper: Bool?
        /// shortcut: the Shortcut the scene now runs on the way in.
        var shortcutName: String?
        var captured: [String]?
        var notes: [String]?
        var restore: LayoutEngine.Report?
        var sleep: SleepReport?
        /// restore: the note shown on coming back; note: the note now on the scene.
        var noteShown: String?
        /// restore: what started it when it wasn't you ("display connected: …");
        /// trigger: the scene's display trigger after the change.
        var trigger: String?
        var displayTrigger: DisplayTrigger?
        /// openitems: the scene's items after the change, and when they last opened.
        /// (A restore reports what it opened under `restore.openItems`.)
        var openItems: [String]?
        var openItemsOpenedAt: Date?
        /// schedule: the scene's schedule after the change, and when it next fires.
        var schedule: SceneSchedule?
        var nextRun: Date?
        /// restore (while holding is on, or when some were shown) and notifications:
        /// what was held and shown.
        var notifications: NotificationHoldReport?
        /// watch: whether suggestions are on, and whether Apple Intelligence can answer.
        var watch: WatchReport?
        /// suggest: what was decided, the model's answer, and the card it asked.
        var suggestion: SuggestionReport?
        /// arrange and tidy: the scene's arrangement after the change.
        var arrangement: Arrangement?
        /// arrange and tidy: each display that was laid out.
        var arranged: [ArrangeResult]?
        /// exit: the scene's own choice ("default" when it has none), and what it comes to.
        var exitPolicy: String?
        var effectiveExitPolicy: String?
        /// tour: its pages, and whether it had been done before this replay.
        var tour: TourReport?
    }

    struct TourReport: Codable {
        var pages: [String]
        var completedBefore: Bool
    }

    static var lastRunURL: URL {
        SceneStore.defaultURL.deletingLastPathComponent().appending(path: "last-run.json")
    }

    private func writeLastRun(_ run: LastRun) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try? FileManager.default.createDirectory(at: Self.lastRunURL.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? encoder.encode(run).write(to: Self.lastRunURL, options: .atomic)
    }
}

struct MenuContent: View {
    let model: AppModel

    var body: some View {
        if !model.trusted {
            Button("Grant Accessibility Access…") { model.requestAccess() }
            Divider()
        } else {
            // Read once per menu: installed Chromium browsers and their Local State profiles.
            let profileBrowsers = SceneBrowserOpener.browsers()
            ForEach(Array(model.store.scenes.enumerated()), id: \.element.id) { index, scene in
                Menu {
                    Button("Restore") { model.restore(scene) }
                    Button("Save Current Layout") { model.saveLayout(scene) }
                    if model.canKeepLayoutFromBefore(scene) {
                        Button(LayoutUndo.menuTitle) { model.keepLayoutFromBefore(scene.id) }
                    }
                    Menu("Add App, Site or Folder") {
                        Section("Running Apps") {
                            let choices = model.addableApps(for: scene)
                            if choices.isEmpty {
                                Text("Every running app is in this scene")
                            } else {
                                ForEach(choices) { app in
                                    Button(app.name) { model.addApp(app.bundleID, to: scene.id) }
                                }
                            }
                            Button(AddAppByName.menuTitle) { model.askForAppByName(for: scene) }
                        }
                        Section("Sites and Folders") {
                            Button("Add Site…") { model.askForSite(for: scene) }
                            Button("Add Folder…") { model.chooseFolder(for: scene) }
                            // Read over AppleScript only when picked; a failure says why.
                            Button("Add Front Browser Tab") { model.addFrontBrowserTab(to: scene) }
                                .disabled(!model.anyBrowserRunning)
                            Button("Add Front Finder Folder") { model.addFrontFinderFolder(to: scene) }
                            if !model.anyBrowserRunning {
                                Text("No Safari, Chrome, Brave, Edge or Arc window to read")
                            }
                        }
                    }
                    Menu("Remove App, Site or Folder") {
                        let apps = model.sceneApps(for: scene)
                        let sites = ScenePins.sites(in: scene)
                        let folders = ScenePins.folders(in: scene)
                        if apps.isEmpty && sites.isEmpty && folders.isEmpty {
                            Text("This scene has no apps, sites or folders")
                        }
                        if !apps.isEmpty {
                            Section("Apps") {
                                ForEach(apps) { app in
                                    Button(app.name) { model.removeApp(app.bundleID, from: scene.id) }
                                }
                            }
                        }
                        if !sites.isEmpty {
                            Section("Sites") {
                                ForEach(sites, id: \.self) { url in
                                    Button(ScenePins.name(url)) { model.removePin(url, from: scene.id) }
                                }
                            }
                        }
                        if !folders.isEmpty {
                            Section("Folders") {
                                ForEach(folders, id: \.self) { url in
                                    Button(ScenePins.name(url)) { model.removePin(url, from: scene.id) }
                                }
                            }
                        }
                    }
                    Divider()
                    Toggle("Change Wallpaper", isOn: Binding(
                        get: { scene.wallpaperEnabled },
                        set: { model.setChangesWallpaper($0, for: scene.id) }))
                    Button("Use Current Wallpaper") { model.useCurrentWallpaper(for: scene.id) }
                    Menu("On the Way In: " + (scene.shortcutName ?? "Nothing")) {
                        Picker("Run Shortcut", selection: Binding(
                            get: { scene.shortcutName },
                            set: { model.setShortcut($0, for: scene.id) })) {
                            Text("Nothing").tag(String?.none)
                            Divider()
                            // A saved name that's no longer in the list still shows, so it can be seen and cleared.
                            ForEach(model.availableShortcuts + (scene.shortcutName.map { model.availableShortcuts.contains($0) ? [] : [$0] } ?? []),
                                    id: \.self) { Text($0).tag(Optional($0)) }
                        }
                        .pickerStyle(.inline)
                        Divider()
                        Button("Refresh Shortcuts List") { model.refreshShortcuts() }
                    }
                    DisplayTriggerMenu(model: model, scene: scene)
                    OpenItemsMenu(model: model, scene: scene)
                    BrowserProfileMenu(model: model, scene: scene, browsers: profileBrowsers)
                    ArcSpaceMenu(model: model, scene: scene)
                    DiaProfileMenu(model: model, scene: scene)
                    ScheduleMenu(model: model, scene: scene)
                    ArrangementMenu(model: model, scene: scene)
                    ExitPolicyMenu(model: model, scene: scene)
                    Button("Adjust Layout…") { model.adjustLayout(scene) }
                    if scene.wallpaperEnabled, let wallpapers = scene.wallpapers, !wallpapers.isEmpty {
                        Text("Wallpaper: " + wallpapers.values.map { $0.url.deletingPathExtension().lastPathComponent }
                            .sorted().joined(separator: ", "))
                    }
                    Divider()
                    if let note = scene.note {
                        Text("Note: \(note.text.prefix(60))")
                        Button("Edit Note…") { model.editNote(scene) }
                        Button("Done with Note") { model.setNote(nil, for: scene.id) }
                    } else {
                        Button("Leave a Note…") { model.editNote(scene) }
                    }
                    Divider()
                    if let sleep = scene.sleep {
                        Text("Asleep since \(sleep.since.formatted(date: .omitted, time: .shortened)) · restore to wake")
                    } else {
                        Button("Sleep…") { model.sleep(scene) }
                        Button("Sleep with Note…") { model.sleepWithNote(scene) }
                    }
                    Picker("Icon", selection: Binding(
                        get: { scene.symbol },
                        set: { model.setSymbol($0, for: scene.id) })) {
                        Text("None (Initial)").tag(String?.none)
                        Divider()
                        ForEach(SceneIcons.all, id: \.symbol) { icon in
                            Label(icon.name, systemImage: icon.symbol).tag(Optional(icon.symbol))
                        }
                    }
                    .pickerStyle(.menu)
                    Picker("Colour", selection: Binding(
                        get: { scene.color },
                        set: { model.setColor($0, for: scene.id) })) {
                        Text("None").tag(SceneColor?.none)
                        Divider()
                        ForEach(SceneColor.allCases, id: \.self) { color in
                            Label { Text(color.name) } icon: { Image(nsImage: color.swatch) }
                                .tag(Optional(color))
                        }
                    }
                    .pickerStyle(.menu)
                    Divider()
                    Text("\(scene.bundleIDs.count) apps · \(scene.layouts.count) display setups")
                    Button(DeleteScene.menuItem(for: scene).title, role: .destructive) { model.confirmDeleteScene(scene) }
                } label: {
                    let title = model.shortcutLabel(.scene(scene.id)).map { "\(scene.name)    \($0)" } ?? scene.name
                    if let color = scene.color {
                        Label { Text(title) } icon: { Image(nsImage: color.menuIcon(symbol: scene.symbol)) }
                    } else if let symbol = scene.symbol {
                        Label(title, systemImage: symbol)
                    } else {
                        Text(title)
                    }
                }
            }
            if !model.store.scenes.isEmpty { Divider() }
            Button("Previous Scene" + (model.shortcutLabel(.previousScene).map { "    \($0)" } ?? "")) {
                model.restorePreviousScene()
            }
                .disabled(model.previousSceneID == nil)
            Button("New Scene") { model.newScene() }
            Button("New Scene with Apps…") { model.newSceneWithApps() }
            Button("New Scene from Open Windows") { model.newSceneFromOpenWindows() }
            Toggle("Hold Other Scenes' Notifications", isOn: Binding(
                get: { model.holdNotifications }, set: { model.holdNotifications = $0 }))
            if !model.held.isEmpty {
                Text("\(model.held.count) held until you switch to their scene")
            }
            Divider()
            ActivityMenu(watcher: model.activityWatcher)
            Divider()
            if !model.status.isEmpty { Text(model.status) }
            if !model.lastEvent.isEmpty { Text("Last event: \(model.lastEvent)") }
        }
        Button("Settings…") {
            // After the menu closes, or activating the app doesn't take.
            Task { @MainActor in SettingsWindowController.shared.show() }
        }
        .keyboardShortcut(",")
        Button("Show Tour…") {
            Task { @MainActor in OnboardingWindowController.shared.show() }
        }
        Divider()
        Button("Quit") { NSApplication.shared.terminate(nil) }
            .keyboardShortcut("q")
    }
}

/// "‹Browser› Profile: …", one per installed Chrome, Brave or Edge with more than one
/// profile: the profile this scene keeps to (a browser profile for each scene).
struct BrowserProfileMenu: View {
    let model: AppModel
    let scene: SavedScene
    let browsers: [SceneBrowserProfiles.Browser]

    var body: some View {
        ForEach(browsers, id: \.kind) { browser in
            let chosen = scene.browserProfiles?[browser.kind.rawValue]
            if SceneBrowserProfiles.showsMenu(installed: true, choices: browser.profiles.count, chosen: chosen) {
                let current = chosen.map { SceneBrowserProfiles.name(of: $0, among: browser.profiles) ?? $0 }
                Menu("\(browser.kind.appName) Profile: " + (current ?? "Any")) {
                    Picker("\(browser.kind.appName) Profile", selection: Binding(
                        get: { chosen },
                        set: { model.setBrowserProfile($0, browser: browser.kind, for: scene.id) })) {
                        Text("Any Profile").tag(String?.none)
                        Divider()
                        ForEach(browser.profiles, id: \.directory) { profile in
                            Text(profile.names.first ?? profile.directory).tag(Optional(profile.directory))
                        }
                        // A saved profile that's gone still shows, so it can be seen and cleared.
                        if let chosen, SceneBrowserProfiles.name(of: chosen, among: browser.profiles) == nil {
                            Text(chosen).tag(Optional(chosen))
                        }
                    }
                    .pickerStyle(.inline)
                    Divider()
                    if let chosen, SceneBrowserProfiles.name(of: chosen, among: browser.profiles) == nil {
                        Text(SceneBrowserProfiles.goneMessage(browser.kind, directory: chosen))
                    } else {
                        Text("Its windows come out when you switch here (other profiles' are minimized); this scene's sites, and windows saved without a profile, open in it")
                    }
                }
            }
        }
    }
}

/// "Arc Space: …" when Arc is installed (or the scene names a space): the space this
/// scene keeps to. The label comes from the scene; Arc's spaces are read only by the
/// submenu's items, and only while Arc runs (`ArcSpaceList`, cached briefly).
struct ArcSpaceMenu: View {
    let model: AppModel
    let scene: SavedScene

    var body: some View {
        if scene.arcSpace != nil || SceneBrowserOpener.isInstalled(.arc) {
            Menu("Arc Space: " + (scene.arcSpace?.title ?? "Any")) {
                ArcSpaceMenuItems(model: model, scene: scene)
            }
        }
    }
}

struct ArcSpaceMenuItems: View {
    let model: AppModel
    let scene: SavedScene

    var body: some View {
        let read = ArcSpaceList.shared.spaces()
        let spaces = (try? read?.get()) ?? []
        let chosen = scene.arcSpace
        let choices = SceneArcSpaces.choices(spaces, chosen: chosen)
        Picker("Arc Space", selection: Binding(
            get: { SceneArcSpaces.selection(chosen, among: spaces) },
            set: { id in
                model.setArcSpace(id.flatMap { id in choices.first { $0.id == id } }, for: scene.id)
            })) {
            Text("Any Space").tag(String?.none)
            Divider()
            ForEach(choices, id: \.id) { Text($0.title).tag(Optional($0.id)) }
        }
        .pickerStyle(.inline)
        Divider()
        switch read {
        case nil:
            Text("Open Arc to list its spaces")
        case .failure(let f)?:
            Text("Couldn't read Arc's spaces: \(f.description)")
        case .success(let list)?:
            if let chosen, SceneArcSpaces.live(chosen, among: list) == nil {
                Text(SceneArcSpaces.goneMessage(chosen.title))
            } else if list.isEmpty {
                Text("Open an Arc window to list its spaces")
            } else {
                Text("Switching here shows it in Arc's front window, and this scene's sites open in it")
            }
        }
    }
}

/// "Dia Profile: …" when Dia is installed (or the scene names a profile): the Dia
/// profile this scene keeps to. Dia's profiles are read over AppleScript only by the
/// submenu's items, and only while Dia runs (`DiaProfileList`, cached briefly).
struct DiaProfileMenu: View {
    let model: AppModel
    let scene: SavedScene

    var body: some View {
        if SceneDiaProfiles.showsMenu(installed: DiaProfileList.isInstalled, chosen: scene.diaProfile) {
            Menu("Dia Profile: " + (scene.diaProfile ?? "Any")) {
                DiaProfileMenuItems(model: model, scene: scene)
            }
        }
    }
}

struct DiaProfileMenuItems: View {
    let model: AppModel
    let scene: SavedScene

    var body: some View {
        let read = DiaProfileList.shared.profiles()
        let profiles = (try? read?.get()) ?? []
        let chosen = scene.diaProfile
        Picker("Dia Profile", selection: Binding(
            get: { chosen },
            set: { model.setDiaProfile($0, for: scene.id) })) {
            Text("Any Profile").tag(String?.none)
            Divider()
            ForEach(SceneDiaProfiles.choices(profiles, chosen: chosen), id: \.self) { Text($0).tag(Optional($0)) }
        }
        .pickerStyle(.inline)
        Divider()
        switch read {
        case nil:
            Text("Open Dia to list its profiles")
        case .failure(let f)?:
            Text("Couldn't read Dia's profiles: \(f.description)")
        case .success(let list)?:
            if let chosen, !list.contains(chosen) {
                Text(SceneDiaProfiles.goneMessage(chosen))
            } else if list.isEmpty {
                Text("Open a Dia window to list its profiles")
            } else {
                Text("Switching here shows it in Dia's front window, and this scene's sites open in it")
            }
        }
    }
}

/// "Other Apps: …": what switching into this scene does with apps outside it.
struct ExitPolicyMenu: View {
    let model: AppModel
    let scene: SavedScene

    var body: some View {
        let global = AppSettings.shared.exitPolicy
        let effective = ExitPolicy.effective(scene: scene.exitPolicy, default: global)
        Menu("Other Apps: " + effective.title + (scene.exitPolicy == nil ? " (Default)" : "")) {
            Picker("Other Apps", selection: Binding(
                get: { scene.exitPolicy },
                set: { model.setExitPolicy($0, for: scene.id) })) {
                Text("Default (\(global.title))").tag(ExitPolicy?.none)
                Divider()
                ForEach(ExitPolicy.allCases) { Text($0.title).tag(Optional($0)) }
            }
            .pickerStyle(.inline)
            Divider()
            Text("Quit asks other scenes' apps to quit after a countdown")
        }
    }
}

/// "Start When: …": restore the scene when a display connects or disconnects.
struct DisplayTriggerMenu: View {
    let model: AppModel
    let scene: SavedScene

    var body: some View {
        let choices = TriggerDisplay.choices(attached: DisplayWatcher.attached(),
                                             saved: model.store.scenes.compactMap(\.displayTrigger))
        Menu("Start When: " + (scene.displayTrigger?.summary ?? "Never")) {
            Button(scene.displayTrigger == nil ? "✓ Never" : "Never") { model.setDisplayTrigger(nil, for: scene.id) }
            ForEach(choices) { display in
                Section(display.attached ? display.name : "\(display.name) (not connected)") {
                    ForEach([false, true], id: \.self) { onDisconnect in
                        let trigger = DisplayTrigger(displayID: display.id, displayName: display.name, onDisconnect: onDisconnect)
                        let isSet = scene.displayTrigger?.displayID == display.id && scene.displayTrigger?.onDisconnect == onDisconnect
                        Button((isSet ? "✓ " : "") + (onDisconnect ? "Disconnects" : "Connects")) {
                            model.setDisplayTrigger(trigger, for: scene.id)
                        }
                    }
                }
            }
        }
    }
}

/// "Open Items: …": files and links opened the first time you come into the scene each day.
struct OpenItemsMenu: View {
    let model: AppModel
    let scene: SavedScene

    var body: some View {
        let items = scene.openItemURLs
        Menu("Open Items: " + (items.isEmpty ? "None" : "\(items.count)")) {
            if items.isEmpty {
                Text("Nothing opens with this scene")
            } else {
                ForEach(items, id: \.absoluteString) { url in
                    Menu(OpenItemsPolicy.shortLabel(url)) {
                        Text(OpenItemsPolicy.label(url))
                        Button("Remove") { model.removeOpenItem(url, from: scene.id) }
                    }
                }
                if let at = scene.openItemsOpenedAt {
                    Text("Last opened " + at.formatted(date: Calendar.current.isDateInToday(at) ? .omitted : .abbreviated,
                                                       time: .shortened))
                }
            }
            Divider()
            Button("Add Files…") { model.chooseOpenItemFiles(for: scene) }
            Button("Add Link…") { model.askForOpenItemLink(for: scene) }
            if !items.isEmpty {
                Button("Clear", role: .destructive) { model.clearOpenItems(of: scene.id) }
            }
        }
    }
}

/// "Suggest Scenes": watch the apps (and sites) you start using and suggest scenes for them.
struct ActivityMenu: View {
    let watcher: ActivityWatcher

    var body: some View {
        Toggle("Suggest Scenes for New Apps", isOn: Binding(get: { watcher.isOn }, set: { watcher.setOn($0) }))
        if watcher.isOn {
            Toggle("Include Browser Sites", isOn: Binding(get: { watcher.watchesSites }, set: { watcher.setWatchesSites($0) }))
            Text(watcher.statusLine)
            if !watcher.lastNote.isEmpty { Text("Last: \(watcher.lastNote)") }
            Button("Forget Never and Not Now Answers") { watcher.forgetAnswers() }
        }
    }
}

/// "Arrangement: …": lay the scene's windows out by style instead of saved frames.
struct ArrangementMenu: View {
    let model: AppModel
    let scene: SavedScene

    var body: some View {
        Menu("Arrangement: " + (scene.arrangement?.style.title ?? "None")) {
            Picker("Arrangement", selection: Binding(
                get: { scene.arrangement?.style },
                set: { style in
                    model.setArrangement(style.map { Arrangement(style: $0,
                                                                 mainRatio: scene.arrangement?.mainRatio ?? Arrangement.defaultRatio,
                                                                 gap: scene.arrangement?.gap ?? Arrangement.defaultGap) },
                                         for: scene.id)
                })) {
                Text("None (Saved Frames)").tag(Arrangement.Style?.none)
                Divider()
                ForEach(Arrangement.Style.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
            }
            .pickerStyle(.inline)
            if scene.arrangement != nil, scene.id == model.activeSceneID {
                Divider()
                Button("Tidy Now") { model.tidyNow() }
            }
        }
    }
}
