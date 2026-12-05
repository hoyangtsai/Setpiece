import AppKit
import Observation
import ServiceManagement

/// Every key Setpiece keeps in its defaults domain (`dev.layoutkeeper.LayoutKeeper`).
/// The raw values are what `defaults read/write` sees, so never rename one.
enum SettingsKey: String, CaseIterable {
    /// Bool, default true: restore hides regular apps outside the scene.
    case hideOtherApps
    /// [String] of bundle IDs: apps restore never hides.
    case neverHiddenApps
    /// String, a `PanelAppearance` raw value, default "system".
    case panelAppearance
    /// String, an `ExitPolicy` raw value (hide, quit, leave): what switching into a
    /// scene does with other apps, for scenes without their own choice. When absent,
    /// `hideOtherApps` decides (true: hide, false: leave).
    case exitPolicy
    /// Bool, default false: a `setpiece://` link may quit apps (sleep, the Quit
    /// exit policy). Off, a link's sleep or switch leaves apps running.
    case linksMayQuitApps
    /// Dictionary of String to String: the shortcuts changed in Settings › Shortcuts.
    /// Keys are `switcher`, `previousScene` and `scene.<UUID>`; values are combos
    /// like `ctrl+opt+18` (modifiers, then the virtual key code), "" for none.
    /// Anything not in it keeps its default. See `ShortcutMap`.
    case shortcuts
    /// State rather than preferences, kept here so every key is in one list.
    case activeSceneID, previousSceneID
    /// Bool, default false: the tour was finished, skipped or closed (or skipped
    /// for someone who already had scenes), so it doesn't open at launch.
    case onboardingCompleted
    /// String, a `SceneBarDisplay` raw value ("main", "pointer", "display:<UUID>"),
    /// default "main": which display the scene bar shows on.
    case sceneBarDisplay
    /// String: the name of the display in `sceneBarDisplay`, shown while it's unplugged.
    case sceneBarDisplayName
    /// Bool, default false: "Don't Ask Again" on the offer to hide the Dock automatically.
    case dockOfferDeclined
    /// Bool, default false: moving or resizing a window of the active scene's apps
    /// updates that scene's saved layout (see `LayoutLearner`).
    case learnLayouts
    /// Bool, default true: a card shows each update of a scene's layout, with Keep the
    /// Layout from Before (see `LayoutUpdatedCardPolicy`).
    case layoutUpdatedCard
    /// Bool, default false: Caps Lock acts as Hyper (⌃⌥⇧⌘) while Setpiece runs
    /// (Settings › Shortcuts; see `HyperKey`).
    case capsLockHyper
    /// [String] of keyboard IDs ("vendor-product-location"), state rather than a
    /// preference: the keyboards Setpiece added its Caps Lock → F18 entry to, set
    /// before the change and cleared once it's removed, so a crash's leftover is
    /// removed at the next launch.
    case capsLockHyperApplied
    /// Bool, state rather than a preference: Setpiece is holding ⌃⌥⇧⌘ down for
    /// Caps Lock. Set before they're pressed and removed once they're let go, so if
    /// Setpiece and its watchdog both die while it's set, the next launch lets go.
    case capsLockHyperHeld
}

/// How Setpiece's own panels (scene bar, switcher, note card, countdown) look.
enum PanelAppearance: String, CaseIterable, Identifiable, Sendable {
    case system, light, dark

    var id: Self { self }

    var title: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    /// nil follows the system setting.
    var appearanceName: NSAppearance.Name? {
        switch self {
        case .system: nil
        case .light: .aqua
        case .dark: .darkAqua
        }
    }
}

/// The defaults Setpiece reads and writes everywhere: the app's own domain, except
/// when the app is only hosting the unit tests (`OnboardingPolicy.isTestHost`). Then
/// it's a separate suite, emptied at launch, so a test run starts from default settings
/// and never reads or changes yours (the active scene, Hide Other Apps, shortcuts…).
/// Like `SceneStore.dataDirectory` for the app's files.
enum AppDefaults {
    /// The suite a test run uses: one name, emptied at each launch, so test runs don't
    /// leave a new preferences file behind every time.
    static let testHostSuite = "dev.layoutkeeper.LayoutKeeper.TestHost"

    /// nil for the app's own domain (`UserDefaults.standard`).
    static func suiteName(environment: [String: String], testSuite: String = testHostSuite) -> String? {
        OnboardingPolicy.isTestHost(environment) ? testSuite : nil
    }

    /// Worked out once per launch. UserDefaults is thread-safe (as `.standard` is used
    /// from anywhere), but isn't marked Sendable, hence `nonisolated(unsafe)`.
    nonisolated(unsafe) static let shared: UserDefaults = make(environment: ProcessInfo.processInfo.environment)

    /// `testSuite` is only for tests of this, so they don't empty the suite the
    /// running test host is using.
    static func make(environment: [String: String], testSuite: String = testHostSuite) -> UserDefaults {
        guard let name = suiteName(environment: environment, testSuite: testSuite),
              let suite = UserDefaults(suiteName: name) else { return .standard }
        suite.removePersistentDomain(forName: name)
        return suite
    }
}

/// Setpiece's settings, read from and written straight to `defaults`, so a
/// `defaults write` takes effect at the next restore. Observable, so SwiftUI views
/// that read a setting redraw when it changes through here.
@MainActor
final class AppSettings: Observable {
    static let shared = AppSettings(defaults: AppDefaults.shared)

    let defaults: UserDefaults
    private let registrar = ObservationRegistrar()

    /// Tests pass a `UserDefaults(suiteName:)` so they never touch the app's domain.
    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    static let defaultHideOtherApps = true
    static let defaultPanelAppearance = PanelAppearance.system

    var hideOtherApps: Bool {
        get {
            registrar.access(self, keyPath: \.hideOtherApps)
            return defaults.object(forKey: SettingsKey.hideOtherApps.rawValue) as? Bool ?? Self.defaultHideOtherApps
        }
        set {
            registrar.withMutation(of: self, keyPath: \.hideOtherApps) {
                defaults.set(newValue, forKey: SettingsKey.hideOtherApps.rawValue)
            }
        }
    }

    /// Bundle IDs, in the order they were added.
    var neverHiddenApps: [String] {
        get {
            registrar.access(self, keyPath: \.neverHiddenApps)
            return defaults.stringArray(forKey: SettingsKey.neverHiddenApps.rawValue) ?? []
        }
        set {
            registrar.withMutation(of: self, keyPath: \.neverHiddenApps) {
                defaults.set(NeverHiddenPolicy.adding(newValue, to: []), forKey: SettingsKey.neverHiddenApps.rawValue)
            }
        }
    }

    var panelAppearance: PanelAppearance {
        get {
            registrar.access(self, keyPath: \.panelAppearance)
            return defaults.string(forKey: SettingsKey.panelAppearance.rawValue)
                .flatMap(PanelAppearance.init(rawValue:)) ?? Self.defaultPanelAppearance
        }
        set {
            registrar.withMutation(of: self, keyPath: \.panelAppearance) {
                defaults.set(newValue.rawValue, forKey: SettingsKey.panelAppearance.rawValue)
            }
        }
    }

    /// The default exit policy. Writing it also keeps `hideOtherApps` in step
    /// (false only for Leave Alone), so the older key never contradicts it.
    var exitPolicy: ExitPolicy {
        get {
            registrar.access(self, keyPath: \.exitPolicy)
            return ExitPolicy.resolve(stored: defaults.string(forKey: SettingsKey.exitPolicy.rawValue),
                                      hideOtherApps: defaults.object(forKey: SettingsKey.hideOtherApps.rawValue) as? Bool)
        }
        set {
            registrar.withMutation(of: self, keyPath: \.exitPolicy) {
                defaults.set(newValue.rawValue, forKey: SettingsKey.exitPolicy.rawValue)
                hideOtherApps = newValue != .leave
            }
        }
    }

    static let defaultLinksMayQuitApps = false

    /// "Let links quit apps": off, an action started by a link does everything but quit.
    var linksMayQuitApps: Bool {
        get {
            registrar.access(self, keyPath: \.linksMayQuitApps)
            return defaults.object(forKey: SettingsKey.linksMayQuitApps.rawValue) as? Bool ?? Self.defaultLinksMayQuitApps
        }
        set {
            registrar.withMutation(of: self, keyPath: \.linksMayQuitApps) {
                defaults.set(newValue, forKey: SettingsKey.linksMayQuitApps.rawValue)
            }
        }
    }

    /// Whether the tour has been done; Show Tour… replays it either way.
    var onboardingCompleted: Bool {
        get {
            registrar.access(self, keyPath: \.onboardingCompleted)
            return defaults.bool(forKey: SettingsKey.onboardingCompleted.rawValue)
        }
        set {
            registrar.withMutation(of: self, keyPath: \.onboardingCompleted) {
                defaults.set(newValue, forKey: SettingsKey.onboardingCompleted.rawValue)
            }
        }
    }

    /// Which display the scene bar shows on.
    var sceneBarDisplay: SceneBarDisplay {
        get {
            registrar.access(self, keyPath: \.sceneBarDisplay)
            return defaults.string(forKey: SettingsKey.sceneBarDisplay.rawValue)
                .flatMap(SceneBarDisplay.init(rawValue:)) ?? .default
        }
        set {
            registrar.withMutation(of: self, keyPath: \.sceneBarDisplay) {
                defaults.set(newValue.rawValue, forKey: SettingsKey.sceneBarDisplay.rawValue)
            }
        }
    }

    /// The chosen display's name, kept for when it isn't attached.
    var sceneBarDisplayName: String? {
        get {
            registrar.access(self, keyPath: \.sceneBarDisplayName)
            return defaults.string(forKey: SettingsKey.sceneBarDisplayName.rawValue)
        }
        set {
            registrar.withMutation(of: self, keyPath: \.sceneBarDisplayName) {
                defaults.set(newValue, forKey: SettingsKey.sceneBarDisplayName.rawValue)
            }
        }
    }

    /// "Don't Ask Again" on the offer to hide the Dock automatically.
    var dockOfferDeclined: Bool {
        get {
            registrar.access(self, keyPath: \.dockOfferDeclined)
            return defaults.bool(forKey: SettingsKey.dockOfferDeclined.rawValue)
        }
        set {
            registrar.withMutation(of: self, keyPath: \.dockOfferDeclined) {
                defaults.set(newValue, forKey: SettingsKey.dockOfferDeclined.rawValue)
            }
        }
    }

    static let defaultLearnLayouts = false

    /// Learn layouts as I move windows. Off by default.
    var learnLayouts: Bool {
        get {
            registrar.access(self, keyPath: \.learnLayouts)
            return defaults.object(forKey: SettingsKey.learnLayouts.rawValue) as? Bool ?? Self.defaultLearnLayouts
        }
        set {
            registrar.withMutation(of: self, keyPath: \.learnLayouts) {
                defaults.set(newValue, forKey: SettingsKey.learnLayouts.rawValue)
            }
        }
    }

    static let defaultLayoutUpdatedCard = true

    /// Show a card when a layout is updated. On by default.
    var showsLayoutUpdatedCard: Bool {
        get {
            registrar.access(self, keyPath: \.showsLayoutUpdatedCard)
            return defaults.object(forKey: SettingsKey.layoutUpdatedCard.rawValue) as? Bool ?? Self.defaultLayoutUpdatedCard
        }
        set {
            registrar.withMutation(of: self, keyPath: \.showsLayoutUpdatedCard) {
                defaults.set(newValue, forKey: SettingsKey.layoutUpdatedCard.rawValue)
            }
        }
    }

    /// Caps Lock as Hyper. Off by default; `HyperKeyController` applies it.
    var capsLockHyper: Bool {
        get {
            registrar.access(self, keyPath: \.capsLockHyper)
            return defaults.bool(forKey: SettingsKey.capsLockHyper.rawValue)
        }
        set {
            registrar.withMutation(of: self, keyPath: \.capsLockHyper) {
                defaults.set(newValue, forKey: SettingsKey.capsLockHyper.rawValue)
            }
        }
    }

    /// The shortcuts changed from their defaults (`.some(nil)` is "none").
    var shortcutOverrides: ShortcutMap.Overrides {
        get {
            registrar.access(self, keyPath: \.shortcutOverrides)
            let stored = defaults.dictionary(forKey: SettingsKey.shortcuts.rawValue) ?? [:]
            return ShortcutMap.overrides(from: stored.compactMapValues { $0 as? String })
        }
        set {
            registrar.withMutation(of: self, keyPath: \.shortcutOverrides) {
                if newValue.isEmpty {
                    defaults.removeObject(forKey: SettingsKey.shortcuts.rawValue)
                } else {
                    defaults.set(ShortcutMap.encode(newValue), forKey: SettingsKey.shortcuts.rawValue)
                }
            }
        }
    }

    /// The live shortcut of each target, for this scene list.
    func shortcuts(sceneIDs: [UUID]) -> [ShortcutTarget: KeyCombo] {
        ShortcutMap.resolve(shortcutOverrides, sceneIDs: sceneIDs)
    }

    /// nil clears it (no shortcut, not the default).
    func setShortcut(_ combo: KeyCombo?, for target: ShortcutTarget) {
        var overrides = shortcutOverrides
        overrides[target] = .some(combo)
        shortcutOverrides = overrides
    }

    func resetShortcuts() {
        shortcutOverrides = [:]
    }

    /// `shortcuts` was changed outside this object (`defaults write`): views that
    /// show shortcuts redraw.
    func shortcutsChangedExternally() {
        registrar.withMutation(of: self, keyPath: \.shortcutOverrides) {}
    }

    func addNeverHidden(_ bundleIDs: [String]) {
        neverHiddenApps = NeverHiddenPolicy.adding(bundleIDs, to: neverHiddenApps)
    }

    func removeNeverHidden(_ bundleIDs: Set<String>) {
        neverHiddenApps.removeAll { bundleIDs.contains($0) }
    }
}

extension UserDefaults {
    /// For KVO only: named like the key, so `defaults write … shortcuts` is observed.
    @objc dynamic var shortcuts: [String: Any]? {
        dictionary(forKey: SettingsKey.shortcuts.rawValue)
    }
}

/// The never-hidden list's rules, kept pure for tests.
enum NeverHiddenPolicy {
    struct Candidate: Equatable, Sendable {
        var bundleID: String
        var name: String
        var isRegular: Bool
    }

    /// `list` with `new` appended, skipping blanks and IDs already there.
    static func adding(_ new: [String], to list: [String]) -> [String] {
        var seen = Set<String>()
        return (list + new).filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// Running apps that can go on the list: regular apps not already listed and
    /// not Setpiece itself, by name.
    static func addable(running: [Candidate], listed: [String], own: String?) -> [Candidate] {
        let listed = Set(listed)
        var seen = Set<String>()
        return running
            .filter { $0.isRegular && $0.bundleID != own && !listed.contains($0.bundleID) && seen.insert($0.bundleID).inserted }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

/// Puts Setpiece's panels in the chosen appearance. Each panel calls `adopt`
/// when it's made; `refresh` re-applies the setting to every adopted panel.
@MainActor
enum PanelStyle {
    static let identifier = NSUserInterfaceItemIdentifier("dev.layoutkeeper.panel")

    static func adopt(_ panel: NSWindow) {
        panel.identifier = identifier
        apply(AppSettings.shared.panelAppearance, to: panel)
    }

    static func refresh() {
        let appearance = AppSettings.shared.panelAppearance
        for window in NSApp.windows where window.identifier == identifier {
            apply(appearance, to: window)
        }
    }

    private static func apply(_ appearance: PanelAppearance, to window: NSWindow) {
        let wanted = appearance.appearanceName.flatMap(NSAppearance.init(named:))
        if window.appearance?.name != wanted?.name { window.appearance = wanted }
    }
}

/// Launch at login, through `SMAppService.mainApp`.
@MainActor
@Observable
final class LoginItem {
    private(set) var status: SMAppService.Status = SMAppService.mainApp.status
    private(set) var error: String?

    var isOn: Bool { LoginItemPolicy.isOn(status) }
    var note: String? { error ?? LoginItemPolicy.note(status) }

    func refresh() {
        status = SMAppService.mainApp.status
    }

    /// Only ever called from the Settings toggle.
    func set(_ on: Bool) {
        error = nil
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            self.error = "Couldn't \(on ? "turn on" : "turn off") launch at login: \(error.localizedDescription)"
        }
        refresh()
    }

    func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}

enum LoginItemPolicy {
    /// Waiting for approval counts as on: it's registered, and the note says what's left.
    static func isOn(_ status: SMAppService.Status) -> Bool {
        status == .enabled || status == .requiresApproval
    }

    static func note(_ status: SMAppService.Status) -> String? {
        switch status {
        case .enabled, .notRegistered: nil
        case .requiresApproval: "Allow Setpiece in System Settings › General › Login Items to finish."
        case .notFound: "macOS can't find this copy of Setpiece as a login item. Move it to Applications and try again."
        @unknown default: nil
        }
    }

    static func needsApproval(_ status: SMAppService.Status) -> Bool { status == .requiresApproval }
}
