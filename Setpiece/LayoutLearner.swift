import AppKit
import OSLog

private let log = Logger(subsystem: "dev.layoutkeeper.LayoutKeeper", category: "learn")

// MARK: Learning layouts

/// When to learn, kept pure for tests. Moves of the active scene's apps collect
/// until windows have been still for `quiet`, then are learned once. Setpiece's
/// own moves (a restore, an arrangement) are ignored while they run and for
/// `settle` afterwards, since AX reports them after the fact.
struct LearnClock: Equatable, Sendable {
    /// How long windows must be still before a layout is learned: a drag saves once.
    static let quiet: TimeInterval = 2
    /// How long after Setpiece's own moves end their AX events are still ignored.
    static let settle: TimeInterval = 2

    /// Apps moved since the last learn.
    private(set) var pending: Set<String> = []
    private(set) var lastMoveAt: Date?
    /// Own moves under way; restores can overlap (a newer one starts as an older one stops).
    private(set) var ownMoves = 0
    private(set) var suppressedUntil: Date?

    func isSuppressed(at now: Date) -> Bool {
        ownMoves > 0 || suppressedUntil.map { now < $0 } ?? false
    }

    /// When the pending moves are due to be learned; nil with nothing pending.
    var dueAt: Date? {
        pending.isEmpty ? nil : lastMoveAt.map { $0.addingTimeInterval(Self.quiet) }
    }

    /// A window of `bundleID` moved or resized. Returns when to learn, or nil when
    /// the move is Setpiece's own and ignored.
    @discardableResult
    mutating func moved(_ bundleID: String, at now: Date) -> Date? {
        guard !isSuppressed(at: now) else { return nil }
        pending.insert(bundleID)
        lastMoveAt = now
        return dueAt
    }

    /// The apps to learn now, clearing them; nil before windows have been still
    /// for `quiet`, with nothing pending, or while suppressed.
    mutating func take(at now: Date) -> Set<String>? {
        guard let due = dueAt, now >= due else { return nil }
        let apps = pending
        clear()
        return isSuppressed(at: now) ? nil : apps
    }

    /// A restore or arrangement starts moving windows: what was pending is dropped,
    /// since those windows are about to be put somewhere else.
    mutating func ownMovesBegan() {
        ownMoves += 1
        clear()
    }

    mutating func ownMovesEnded(at now: Date) {
        ownMoves = max(0, ownMoves - 1)
        if ownMoves == 0 { suppressedUntil = now.addingTimeInterval(Self.settle) }
    }

    /// Drops pending moves (the setting went off, or another scene became active).
    mutating func clear() {
        pending = []
        lastMoveAt = nil
    }
}

enum LearnPolicy {
    /// Whether a move of one of `bundleID`'s windows counts: the setting is on, a
    /// scene is active and awake, and the app is in its app list (an empty list is
    /// no apps). Setpiece's own windows never count.
    static func learns(_ bundleID: String, enabled: Bool, scene: SavedScene?, own: String?) -> Bool {
        guard enabled, let scene, scene.sleep == nil, bundleID != own else { return false }
        return scene.bundleIDs.contains(bundleID)
    }

    /// The quiet cue in the menu's status line.
    static func status(sceneName: String) -> String {
        "Learned \(sceneName)'s layout"
    }
}

/// Merging learned windows into a scene's saved layout.
enum LearnedLayout {
    /// The scene with `live`'s windows of `apps` saved in the layout for `setupKey`.
    /// Only the scene's own apps are learned. An app with no readable window now
    /// (all minimized, full screen, hidden or on another Space) keeps its saved
    /// windows; other apps' saved windows, other display setups and the saved front
    /// app are left as they were, like `AddApp.adding`. A learned app's windows take
    /// the place of its first saved window, so the layout's order (an arrangement's
    /// slot order) stays put. A browser window whose tabs couldn't be read keeps the
    /// tabs saved for the same window. Returns nil when nothing changed.
    static func merging(_ live: Layout, apps: Set<String>, into scene: SavedScene,
                        setupKey: String, now: Date) -> SavedScene? {
        let sceneApps = Set(scene.bundleIDs)
        let learned = live.windows.filter { apps.contains($0.bundleID) && sceneApps.contains($0.bundleID) }
        guard !learned.isEmpty else { return nil }
        var scene = scene
        guard var layout = scene.layouts[setupKey] else {
            // No layout for these displays yet: start one with what was read.
            let front = live.frontmostBundleID.flatMap { id in learned.contains { $0.bundleID == id } ? id : nil }
            scene.layouts[setupKey] = Layout(windows: learned, capturedAt: now, frontmostBundleID: front)
            return scene
        }
        let byApp = Dictionary(grouping: learned, by: \.bundleID).mapValues { windows in
            windows.map { keepingTabs($0, saved: layout.windows) }
        }
        var windows: [WindowSnapshot] = []
        var placed = Set<String>()
        for saved in layout.windows {
            guard let replacement = byApp[saved.bundleID] else {
                windows.append(saved)
                continue
            }
            if placed.insert(saved.bundleID).inserted { windows += replacement }
        }
        for (bundleID, replacement) in byApp.sorted(by: { $0.key < $1.key }) where !placed.contains(bundleID) {
            windows += replacement
        }
        guard windows != layout.windows else { return nil }
        layout.windows = windows
        layout.capturedAt = now
        scene.layouts[setupKey] = layout
        return scene
    }

    private static func keepingTabs(_ window: WindowSnapshot, saved: [WindowSnapshot]) -> WindowSnapshot {
        guard window.tabs == nil, let number = window.windowNumber,
              let old = saved.first(where: { $0.bundleID == window.bundleID && $0.windowNumber == number }),
              old.tabs != nil else { return window }
        var window = window
        window.tabs = old.tabs
        return window
    }
}

extension UserDefaults {
    /// For KVO only: named like the key, so `defaults write … learnLayouts` is observed.
    @objc dynamic var learnLayouts: Bool {
        bool(forKey: SettingsKey.learnLayouts.rawValue)
    }
}

/// Learning layouts: with Settings › General › Learn layouts as
/// I move windows on, moving or resizing a window of an app in the active scene
/// updates that scene's saved layout for the current display setup, once windows
/// have been still for `LearnClock.quiet`. Off, nothing watches moves.
@MainActor
final class LayoutLearner {
    private let engine: LayoutEngine
    private let settings: AppSettings
    /// The active scene, read fresh each time.
    var activeScene: () -> SavedScene? = { nil }
    /// Saves the updated scene and shows the cue.
    var onLearn: ((SavedScene) -> Void)?

    private var clock = LearnClock()
    /// The scene the pending moves belong to.
    private var sceneID: SavedScene.ID?
    private var timer: Task<Void, Never>?
    private var observation: NSKeyValueObservation?

    init(engine: LayoutEngine, settings: AppSettings = .shared) {
        self.engine = engine
        self.settings = settings
        engine.movingWindows = { [weak self] moving in self?.ownMoves(moving) }
        engine.observer.onMove = { [weak self] pid in self?.windowMoved(pid: pid) }
        engine.observer.watchesMoves = settings.learnLayouts
        // From Settings or `defaults write`.
        observation = settings.defaults.observe(\.learnLayouts, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.settingChanged() }
        }
    }

    private func settingChanged() {
        let on = settings.learnLayouts
        engine.observer.watchesMoves = on
        if !on { stop() }
        log.info("learning layouts \(on ? "on" : "off", privacy: .public)")
    }

    private func ownMoves(_ moving: Bool) {
        if moving {
            clock.ownMovesBegan()
            timer?.cancel()
            timer = nil
        } else {
            clock.ownMovesEnded(at: .now)
        }
    }

    private func windowMoved(pid: pid_t) {
        guard let bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier,
              let scene = activeScene(),
              LearnPolicy.learns(bundleID, enabled: settings.learnLayouts, scene: scene,
                                 own: Bundle.main.bundleIdentifier) else { return }
        if scene.id != sceneID {
            clock.clear()
            sceneID = scene.id
        }
        guard let due = clock.moved(bundleID, at: .now) else { return }
        schedule(at: due)
    }

    private func schedule(at due: Date) {
        timer?.cancel()
        timer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(max(0, due.timeIntervalSinceNow)))
            guard !Task.isCancelled else { return }
            self?.fire()
        }
    }

    private func stop() {
        timer?.cancel()
        timer = nil
        clock.clear()
    }

    private func fire() {
        timer = nil
        let now = Date.now
        guard let apps = clock.take(at: now) else {
            // Woke a little early: try again when due.
            if let due = clock.dueAt { schedule(at: due) }
            return
        }
        guard settings.learnLayouts, AX.isTrusted, let scene = activeScene(), scene.id == sceneID,
              scene.sleep == nil else { return }
        let wanted = apps.filter(scene.bundleIDs.contains)
        guard !wanted.isEmpty else { return }
        let displays = DisplaySetup.current()
        let key = DisplaySetup.key(displays)
        // A display setup with no layout yet gets every app of the scene, not just the moved one.
        let learn = scene.layouts[key] == nil ? Set(scene.bundleIDs) : wanted
        let (live, _) = engine.snapshot(bundleIDs: learn.sorted(), displays: displays)
        guard let updated = LearnedLayout.merging(live, apps: learn, into: scene, setupKey: key, now: now) else { return }
        log.info("learned \(learn.sorted(), privacy: .public) for \(scene.name, privacy: .public)")
        onLearn?(updated)
    }
}
