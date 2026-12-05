import AppIntents
import Foundation

// Shortcuts actions: Switch to Scene, Switch to Previous
// Scene, Sleep Scene (with a note), Open Scene Switcher and Get Current Scene.
//
// The intent type names, SceneEntity's id (the scene's saved UUID) and the
// phrases below are what saved shortcuts and Siri replay: rename them only on purpose.

// MARK: Scene entity

struct SceneEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Scene"
    static let defaultQuery = SceneQuery()

    /// The scene's UUID from scenes.json: stable across launches and renames.
    let id: UUID
    @Property(title: "Name") var name: String
    @Property(title: "Is Asleep") var isAsleep: Bool
    @Property(title: "Note") var note: String?
    var symbol: String?

    init(scene: SavedScene) {
        id = scene.id
        symbol = scene.symbol
        name = scene.name
        isAsleep = scene.sleep != nil
        note = scene.note?.text
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)",
                              subtitle: isAsleep ? "Asleep" : nil,
                              image: .init(systemName: symbol ?? "rectangle.3.group"))
    }
}

struct SceneQuery: EntityStringQuery {
    @Dependency private var model: AppModel

    func entities(for identifiers: [SceneEntity.ID]) async throws -> [SceneEntity] {
        let scenes = await MainActor.run { model.store.scenes }
        return SceneLookup.scenes(scenes, withIDs: identifiers).map(SceneEntity.init)
    }

    func entities(matching string: String) async throws -> [SceneEntity] {
        let scenes = await MainActor.run { model.store.scenes }
        return SceneLookup.scenes(scenes, matching: string).map(SceneEntity.init)
    }

    /// Every scene, in menu order: there are only ever a handful.
    func suggestedEntities() async throws -> [SceneEntity] {
        await MainActor.run { model.store.scenes }.map(SceneEntity.init)
    }
}

/// The lookups the query and intents make, free of the model so tests cover them.
enum SceneLookup {
    /// In the order asked for; ids of deleted scenes are left out.
    static func scenes(_ scenes: [SavedScene], withIDs ids: [UUID]) -> [SavedScene] {
        let byID = Dictionary(scenes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return ids.compactMap { byID[$0] }
    }

    /// Names containing `string`, ignoring case and accents; exact matches first.
    static func scenes(_ scenes: [SavedScene], matching string: String) -> [SavedScene] {
        let query = string.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return scenes }
        let hits = scenes.filter { $0.name.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        return hits.filter { $0.name.compare(query, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
            + hits.filter { $0.name.compare(query, options: [.caseInsensitive, .diacriticInsensitive]) != .orderedSame }
    }

    /// Sleep Scene with no scene chosen sleeps the current one.
    static func sleepTarget(requested: UUID?, current: UUID?, scenes: [SavedScene]) -> SavedScene? {
        guard let id = requested ?? current else { return nil }
        return scenes.first { $0.id == id }
    }
}

// MARK: Errors

enum SceneIntentError: Error, CustomLocalizedStringResourceConvertible {
    case noAccess
    case sceneGone
    case noCurrentScene
    case noPreviousScene
    case noScenes

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .noAccess: "Setpiece needs Accessibility access to arrange windows. Open Setpiece's menu to allow it."
        case .sceneGone: "That scene no longer exists in Setpiece."
        case .noCurrentScene: "No scene has been switched to yet."
        case .noPreviousScene: "There's no previous scene yet: switch between two scenes first."
        case .noScenes: "Setpiece has no scenes yet. Save one from its menu."
        }
    }
}

// MARK: Intents

struct SwitchToSceneIntent: AppIntent {
    static let title: LocalizedStringResource = "Switch to Scene"
    static let description = IntentDescription("Restores a scene's windows, tabs and wallpaper, and hides apps outside it.")

    @Parameter(title: "Scene") var scene: SceneEntity
    @Dependency private var model: AppModel

    static var parameterSummary: some ParameterSummary {
        Summary("Switch to \(\.$scene)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<SceneEntity> & ProvidesDialog {
        guard model.refreshTrust() else { throw SceneIntentError.noAccess }
        guard let saved = model.store.scenes.first(where: { $0.id == scene.id }) else { throw SceneIntentError.sceneGone }
        let report = await model.restoreAndWait(saved, source: .shortcuts)
        let current = model.store.scenes.first { $0.id == saved.id } ?? saved
        let moved = report.map { "\($0.placed) windows moved" } ?? "another switch took over"
        return .result(value: SceneEntity(scene: current), dialog: "Switched to \(current.name): \(moved).")
    }
}

struct SwitchToPreviousSceneIntent: AppIntent {
    static let title: LocalizedStringResource = "Switch to Previous Scene"
    static let description = IntentDescription("Goes back to the scene you were in before this one, like ⌃⌥Z.")

    @Dependency private var model: AppModel

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<SceneEntity> & ProvidesDialog {
        guard model.refreshTrust() else { throw SceneIntentError.noAccess }
        guard let previous = model.previousScene else { throw SceneIntentError.noPreviousScene }
        _ = await model.restoreAndWait(previous, source: .shortcuts)
        let current = model.store.scenes.first { $0.id == previous.id } ?? previous
        return .result(value: SceneEntity(scene: current), dialog: "Back to \(current.name).")
    }
}

struct SleepSceneIntent: AppIntent {
    static let title: LocalizedStringResource = "Sleep Scene"
    static let description = IntentDescription(
        "Quits a scene's apps after a 5-second countdown you can cancel, and remembers what was open. Switching to the scene wakes it.")

    @Parameter(title: "Scene", description: "Leave empty to put the current scene to sleep.")
    var scene: SceneEntity?
    @Parameter(title: "Note", description: "Shown when you come back to the scene.",
               inputOptions: String.IntentInputOptions(multiline: true))
    var note: String?
    @Dependency private var model: AppModel

    static var parameterSummary: some ParameterSummary {
        Summary("Put \(\.$scene) to sleep") {
            \.$note
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard model.refreshTrust() else { throw SceneIntentError.noAccess }
        guard let target = SceneLookup.sleepTarget(requested: scene?.id, current: model.activeSceneID,
                                                   scenes: model.store.scenes) else {
            throw scene == nil ? SceneIntentError.noCurrentScene : SceneIntentError.sceneGone
        }
        if let note, !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            model.setNote(note, for: target.id)
        }
        // Last, after everything that could fail: the countdown is the user's chance to cancel.
        let apps = model.sleep(model.store.scenes.first { $0.id == target.id } ?? target, source: .shortcuts)
        return .result(dialog: apps.isEmpty
            ? "None of \(target.name)'s apps are open. It's marked asleep."
            : "Sleeping \(target.name) in 5 seconds: \(apps.count) apps will quit. Cancel in the countdown to keep them.")
    }
}

struct OpenSceneSwitcherIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Scene Switcher"
    static let description = IntentDescription(
        "Shows the scene switcher. Tab or the arrow keys move, Return or a click switches, Esc cancels.")

    @Dependency private var model: AppModel

    @MainActor
    func perform() async throws -> some IntentResult {
        guard model.refreshTrust() else { throw SceneIntentError.noAccess }
        guard model.switcher?.openSticky() == true else { throw SceneIntentError.noScenes }
        return .result()
    }
}

struct GetCurrentSceneIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Current Scene"
    static let description = IntentDescription("Gives the scene most recently switched to, for use in other actions.")

    @Dependency private var model: AppModel

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<SceneEntity> {
        guard let current = model.currentScene else { throw SceneIntentError.noCurrentScene }
        return .result(value: SceneEntity(scene: current))
    }
}

// MARK: Siri and Spotlight phrases

struct SetpieceShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: SwitchToSceneIntent(),
                    phrases: ["Switch to \(\.$scene) in \(.applicationName)",
                              "Switch \(.applicationName) to \(\.$scene)"],
                    shortTitle: "Switch to Scene", systemImageName: "rectangle.3.group")
        AppShortcut(intent: SwitchToPreviousSceneIntent(),
                    phrases: ["Go back to my last scene in \(.applicationName)",
                              "Switch back in \(.applicationName)"],
                    shortTitle: "Previous Scene", systemImageName: "arrow.uturn.backward")
        AppShortcut(intent: SleepSceneIntent(),
                    phrases: ["Sleep \(\.$scene) in \(.applicationName)",
                              "Put \(\.$scene) to sleep in \(.applicationName)"],
                    shortTitle: "Sleep Scene", systemImageName: "moon")
        AppShortcut(intent: OpenSceneSwitcherIntent(),
                    phrases: ["Open the \(.applicationName) switcher"],
                    shortTitle: "Scene Switcher", systemImageName: "square.grid.3x1.below.line.grid.1x2")
    }
}
