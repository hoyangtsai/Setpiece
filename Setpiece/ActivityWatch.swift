import Foundation

// Watching what you use and suggesting scenes for it with Apple
// Intelligence. Everything in this file is pure: the decisions (when to ask, dedupe, rate
// limits) and turning the model's answer into a scene. The model itself sits behind
// `SceneClassifier` (see SceneClassifier.swift), so tests use a fake.

/// Something you started using: an app, or the site in a browser's front tab.
enum Activity: Equatable, Hashable, Sendable {
    case app(bundleID: String, name: String)
    /// A bare domain ("figma.com").
    case site(domain: String)

    /// The key suggestions are remembered by ("Never", "Not Now").
    var key: String {
        switch self {
        case .app(let id, _): "app:\(id)"
        case .site(let domain): "site:\(domain)"
        }
    }

    /// What the card calls it: the app's name, or the domain.
    var displayName: String {
        switch self {
        case .app(_, let name): name
        case .site(let domain): domain
        }
    }
}

enum SiteDomain {
    /// The domain a site is remembered by: the host of an http(s) URL, lowercased,
    /// without "www.". nil for anything else (file:, about:blank, a new tab page).
    /// Accepts a bare domain too ("figma.com").
    static func domain(from string: String) -> String? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let withScheme = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard let components = URLComponents(string: withScheme),
              let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
              var host = components.host?.lowercased(), host.contains(".")
        else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        while host.hasSuffix(".") { host.removeLast() }
        return host.isEmpty ? nil : host
    }

    /// `domain` is `site` or one of its subdomains ("app.figma.com" is under "figma.com").
    static func matches(_ domain: String, site: String) -> Bool {
        domain == site || domain.hasSuffix("." + site)
    }
}

extension SavedScene {
    /// The sites this scene holds: the ones added from suggestions, then the domains of
    /// its saved browser tabs, without duplicates.
    var knownSites: [String] {
        var seen = Set<String>()
        var result: [String] = []
        let fromTabs = layouts.keys.sorted().flatMap { key in
            (layouts[key]?.windows ?? []).flatMap { w -> [String] in
                guard let kind = BrowserKind(bundleID: w.bundleID), kind != .finder else { return [] }
                return w.tabs?.urls ?? []
            }
        }
        for site in (sites ?? []) + fromTabs.compactMap(SiteDomain.domain(from:)) where seen.insert(site).inserted {
            result.append(site)
        }
        return result
    }

    /// The app or site is already part of this scene.
    func contains(_ activity: Activity) -> Bool {
        switch activity {
        case .app(let id, _):
            return bundleIDs.contains(id) || appsWithSavedWindows.contains(id)
        case .site(let domain):
            return knownSites.contains { SiteDomain.matches(domain, site: $0) }
        }
    }
}

/// What the watcher remembers between suggestions. Saved as JSON.
struct SuggestionMemory: Codable, Equatable, Sendable {
    /// Activity keys answered "Never": never asked about again.
    var never: Set<String> = []
    /// Activity keys not to ask about until the date: "Not Now", a card that timed out,
    /// or the model finding no scene.
    var snoozedUntil: [String: Date] = [:]
    /// When the last card showed, for the rate limit.
    var lastCardAt: Date?
    /// Apps suggested for each scene, for the scene bar's + menu: scene ID (its UUID
    /// string) → bundle ID → when. An app gets here by staying in front while the scene
    /// was active without being in it, or by Apple Intelligence picking the scene for
    /// it (a card). Optional so older files decode.
    var sceneApps: [String: [String: Date]]?

    /// How long an app stays suggested for a scene after it was last noted there.
    static let sceneAppsFor: TimeInterval = 30 * 24 * 60 * 60
    /// The most apps remembered per scene; the least recent go first.
    static let maxSceneApps = 20

    /// Reads the file `ActivityWatcher` saves: its dates are ISO 8601, so the
    /// decoder must say so too (with the default, a saved file never read back).
    static func decode(_ data: Data) throws -> SuggestionMemory {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(SuggestionMemory.self, from: data)
    }

    mutating func snooze(_ key: String, until date: Date) {
        snoozedUntil[key] = max(date, snoozedUntil[key] ?? .distantPast)
    }

    /// Drops snoozes that have run out, and scene apps not noted for `sceneAppsFor`,
    /// so the file doesn't grow forever.
    mutating func prune(now: Date) {
        snoozedUntil = snoozedUntil.filter { $0.value > now }
        if let apps = sceneApps {
            let kept = apps.mapValues { $0.filter { now.timeIntervalSince($0.value) < Self.sceneAppsFor } }
                .filter { !$0.value.isEmpty }
            sceneApps = kept.isEmpty ? nil : kept
        }
    }

    /// Notes `bundleID` as an app for `scene`, unless it's already in it, is Setpiece
    /// or a system app suggestions leave out. Returns whether that's worth saving now:
    /// a new app for the scene, or one last noted over an hour ago.
    @discardableResult
    mutating func noteSceneApp(_ bundleID: String, for scene: SavedScene, own: String?, now: Date) -> Bool {
        guard bundleID != own, !ActivityPolicy.excludedApps.contains(bundleID),
              !scene.contains(.app(bundleID: bundleID, name: "")) else { return false }
        let key = scene.id.uuidString
        var apps = sceneApps ?? [:]
        var forScene = apps[key] ?? [:]
        let last = forScene[bundleID]
        forScene[bundleID] = now
        while forScene.count > Self.maxSceneApps,
              let oldest = forScene.min(by: { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key })?.key {
            forScene[oldest] = nil
        }
        apps[key] = forScene
        sceneApps = apps
        return last.map { now.timeIntervalSince($0) > 60 * 60 } ?? true
    }

    /// The apps suggested for a scene, most recently noted first (ties by bundle ID),
    /// leaving out ones answered Never and ones not noted for `sceneAppsFor`.
    func suggestedApps(for sceneID: UUID, now: Date) -> [String] {
        (sceneApps?[sceneID.uuidString] ?? [:])
            .filter { !never.contains("app:" + $0.key) && now.timeIntervalSince($0.value) < Self.sceneAppsFor }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .map(\.key)
    }
}

enum Suggestion: Equatable, Sendable {
    /// "Add Figma to Design?"
    case add(Activity, sceneID: UUID, sceneName: String)
    /// "Switch to Design?": the app or site belongs to a scene that isn't the active one.
    case switchTo(Activity, sceneID: UUID, sceneName: String)

    var activity: Activity {
        switch self {
        case .add(let a, _, _), .switchTo(let a, _, _): a
        }
    }

    var sceneID: UUID {
        switch self {
        case .add(_, let id, _), .switchTo(_, let id, _): id
        }
    }

    var title: String {
        switch self {
        case .add(let a, _, let name): "Add \(a.displayName) to \(name)?"
        case .switchTo(_, _, let name): "Switch to \(name)?"
        }
    }

    var kindName: String {
        switch self {
        case .add: "add"
        case .switchTo: "switch"
        }
    }
}

enum ActivityPolicy {
    /// At most one card this often.
    static let minimumCardInterval: TimeInterval = 10 * 60
    /// "Not Now", or a card left to time out: ask again after this.
    static let notNowFor: TimeInterval = 24 * 60 * 60
    /// The model found no scene: don't ask it about the same thing again for this long.
    static let noSceneFor: TimeInterval = 24 * 60 * 60
    /// The model failed (busy, guardrails, unavailable): try again after this.
    static let failedFor: TimeInterval = 60 * 60
    /// How long an app has to stay in front before it counts as being used.
    static let dwell: Duration = .seconds(3)

    /// Apps never suggested: the system's own shell and Setpiece.
    static let excludedApps: Set<String> = [
        "com.apple.finder", "com.apple.dock", "com.apple.loginwindow", "com.apple.systemuiserver",
        "com.apple.Spotlight", "com.apple.SecurityAgent", "com.apple.UserNotificationCenter",
        "com.apple.notificationcenterui", "com.apple.controlcenter", "com.apple.systempreferences",
        "com.apple.ScreenSaver.Engine", "com.apple.coreservices.uiagent",
    ]

    enum Decision: Equatable, Sendable {
        case skip(String)
        /// In no scene: ask the model which one it fits.
        case askModel
        /// In exactly one scene, and not the active one.
        case suggestSwitch(sceneID: UUID, sceneName: String)
    }

    /// Whether to do anything about `activity` now. `ignoreMemory` skips "Never",
    /// snoozes and the rate limit (for `setpiece://suggest`).
    static func decide(_ activity: Activity, scenes: [SavedScene], activeSceneID: UUID?,
                       memory: SuggestionMemory, now: Date, own: String?,
                       ignoreMemory: Bool = false) -> Decision {
        if case .app(let id, _) = activity, id == own || excludedApps.contains(id) {
            return .skip("not an app Setpiece suggests")
        }
        guard !scenes.isEmpty else { return .skip("no scenes yet") }
        if !ignoreMemory {
            if memory.never.contains(activity.key) { return .skip("you said Never") }
            if let until = memory.snoozedUntil[activity.key], until > now { return .skip("not now") }
            if !canShowCard(memory: memory, now: now) { return .skip("a card showed recently") }
        }
        let owners = scenes.filter { $0.contains(activity) }
        if owners.contains(where: { $0.id == activeSceneID }) { return .skip("already in the active scene") }
        // A browser in some scene says little about where you are: its front tab's site decides.
        if case .app(let id, _) = activity, BrowserKind(bundleID: id) != nil, !owners.isEmpty {
            return .skip("a browser: its sites decide")
        }
        switch owners.count {
        case 0: return .askModel
        case 1: return .suggestSwitch(sceneID: owners[0].id, sceneName: owners[0].name)
        default: return .skip("in several scenes")
        }
    }

    static func canShowCard(memory: SuggestionMemory, now: Date) -> Bool {
        guard let last = memory.lastCardAt else { return true }
        return now.timeIntervalSince(last) >= minimumCardInterval
    }

    /// The model picked a scene: suggest adding to it, unless it's already in it
    /// (the scene changed meanwhile). nil for no scene.
    static func addSuggestion(for activity: Activity, answer scene: SavedScene?) -> Suggestion? {
        guard let scene, !scene.contains(activity) else { return nil }
        return .add(activity, sceneID: scene.id, sceneName: scene.name)
    }

    // MARK: Answers

    enum Answer: Equatable, Sendable { case add, notNow, never }

    /// Records the answer to a card. Timing out counts as Not Now.
    static func record(_ answer: Answer, for suggestion: Suggestion, in memory: inout SuggestionMemory, now: Date) {
        switch answer {
        case .never: memory.never.insert(suggestion.activity.key)
        case .notNow: memory.snooze(suggestion.activity.key, until: now.addingTimeInterval(notNowFor))
        case .add: memory.snoozedUntil[suggestion.activity.key] = nil
        }
    }

    /// The scene after "Add". An app joins as the Add App menu adds one (`AddApp.adding`):
    /// its bundle ID once, and `windows` (its windows now) saved for `setupKey`, so
    /// the next capture doesn't drop it. A site's domain is appended once; `windows`
    /// don't apply to it.
    static func adding(_ activity: Activity, to scene: SavedScene, windows: [WindowSnapshot],
                       setupKey: String, now: Date) -> SavedScene {
        var scene = scene
        switch activity {
        case .app(let id, _):
            scene = AddApp.adding(id, windows: windows, setupKey: setupKey, to: scene, now: now)
        case .site(let domain):
            var sites = scene.sites ?? []
            if !sites.contains(domain) { sites.append(domain) }
            scene.sites = sites
        }
        return scene
    }
}

// MARK: The model's question and answer

/// What the model is told about one scene.
struct SceneSummary: Equatable, Sendable {
    var name: String
    /// App names (not bundle IDs: the model knows "Figma" better than "com.figma.Desktop").
    var apps: [String]
    var sites: [String]
}

/// What the model is told about the new app or site.
struct ActivityDescription: Equatable, Sendable {
    var activity: Activity
    /// The App Store category from the app's Info.plist ("Graphics & Design"), if any.
    var category: String?
}

enum ScenePrompt {
    static let none = "none"
    /// The on-device model has a small context: keep the scene list short.
    static let maxScenes = 24
    static let maxItemsPerScene = 12

    static let instructions = """
    You sort a person's apps and websites into their workspaces, called scenes. \
    Each scene has a name and the apps and websites already in it. \
    Given one new app or website, answer with the name of the one scene it clearly belongs with, \
    copied exactly from the list. If no scene is a clear fit, answer "none". \
    Never invent a scene name.
    """

    static func prompt(for item: ActivityDescription, scenes: [SceneSummary]) -> String {
        var lines = ["Scenes:"]
        for scene in scenes.prefix(maxScenes) {
            var parts: [String] = []
            if !scene.apps.isEmpty { parts.append("apps: " + scene.apps.prefix(maxItemsPerScene).joined(separator: ", ")) }
            if !scene.sites.isEmpty { parts.append("websites: " + scene.sites.prefix(maxItemsPerScene).joined(separator: ", ")) }
            lines.append("- \(scene.name)" + (parts.isEmpty ? "" : " (\(parts.joined(separator: "; ")))"))
        }
        lines.append("")
        switch item.activity {
        case .app(let id, let name):
            lines.append("New app: \(name) (\(id))" + (item.category.map { ", category \($0)" } ?? ""))
        case .site(let domain):
            lines.append("New website: \(domain)")
        }
        lines.append("Which scene does it belong with? Answer with one scene name from the list, or \"\(none)\".")
        return lines.joined(separator: "\n")
    }

    /// The scene the model's answer names, or nil for "none", an empty answer, or a
    /// name that isn't one of the scenes. Matching ignores case, surrounding quotes
    /// and punctuation, and a leading "Scene:".
    static func scene(from answer: String, among scenes: [SavedScene]) -> SavedScene? {
        let cleaned = normalize(answer)
        guard !cleaned.isEmpty, cleaned != none else { return nil }
        if let exact = scenes.first(where: { normalize($0.name) == cleaned }) { return exact }
        // "Design scene", "The Design scene": exactly one scene name as a whole phrase.
        let words = " " + cleaned + " "
        let hits = scenes.filter { scene in
            let n = normalize(scene.name)
            return !n.isEmpty && words.contains(" " + n + " ")
        }
        return hits.count == 1 ? hits[0] : nil
    }

    static func normalize(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let junk = CharacterSet(charactersIn: "\"'“”‘’`.!?,:;()[]*")
        t = t.trimmingCharacters(in: junk.union(.whitespacesAndNewlines))
        for prefix in ["scene:", "scene "] where t.hasPrefix(prefix) {
            t = String(t.dropFirst(prefix.count)).trimmingCharacters(in: junk.union(.whitespacesAndNewlines))
        }
        return t.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

// MARK: The model, behind a protocol

/// Whether the model can answer, and why not.
enum ClassifierAvailability: Equatable, Sendable {
    case available
    case unavailable(String)

    var isAvailable: Bool { self == .available }
    var reason: String? {
        if case .unavailable(let why) = self { return why }
        return nil
    }
}

/// Picks the scene an app or site fits. The real one is Apple's on-device model;
/// tests use a fake.
protocol SceneClassifier: Sendable {
    func availability() -> ClassifierAvailability
    /// The model's raw answer: a scene name or "none". Validate with `ScenePrompt.scene(from:among:)`.
    func answer(for item: ActivityDescription, scenes: [SceneSummary]) async throws -> String
}

/// One full round for an activity in no scene: ask, then validate the answer.
enum SceneSuggester {
    struct Outcome: Equatable, Sendable {
        var rawAnswer: String?
        var suggestion: Suggestion?
        var error: String?
    }

    static func suggest(for item: ActivityDescription, scenes: [SavedScene], summaries: [SceneSummary],
                        classifier: some SceneClassifier) async -> Outcome {
        if case .unavailable(let why) = classifier.availability() {
            return Outcome(error: why)
        }
        do {
            let raw = try await classifier.answer(for: item, scenes: summaries)
            let scene = ScenePrompt.scene(from: raw, among: scenes)
            return Outcome(rawAnswer: raw, suggestion: ActivityPolicy.addSuggestion(for: item.activity, answer: scene))
        } catch {
            return Outcome(error: String(describing: error))
        }
    }
}
