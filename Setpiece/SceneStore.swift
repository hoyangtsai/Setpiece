import Foundation
import Observation
import OSLog

/// Scenes saved as one JSON file in Application Support.
@MainActor
@Observable
final class SceneStore {
    private(set) var scenes: [SavedScene] = []
    /// Called after every change to `scenes` (the hotkeys follow the list).
    @ObservationIgnored var onChange: (() -> Void)?
    private let url: URL

    init(url: URL = SceneStore.defaultURL) {
        self.url = url
        load()
    }

    /// scenes.json, in `dataDirectory`. Every other file Setpiece keeps
    /// (suggestions, held notifications, last-run.json) sits beside it.
    nonisolated static var defaultURL: URL {
        dataDirectory.appending(path: "scenes.json")
    }

    /// Where Setpiece keeps its files, worked out once per launch.
    nonisolated static let dataDirectory: URL = dataDirectory(
        environment: ProcessInfo.processInfo.environment,
        applicationSupport: URL.applicationSupportDirectory,
        temporary: URL.temporaryDirectory,
        runID: UUID().uuidString)

    /// The folder keeps the app's old name (LayoutKeeper) so scenes saved before the
    /// rename to Setpiece are still found.
    /// ~/Library/Application Support/LayoutKeeper, except when the app is only hosting
    /// the unit tests (`OnboardingPolicy.isTestHost`): then a new folder in the
    /// temporary directory for this run, so a test run starts with no scenes and never
    /// reads or writes your real ones.
    nonisolated static func dataDirectory(environment: [String: String], applicationSupport: URL,
                                          temporary: URL, runID: String) -> URL {
        if OnboardingPolicy.isTestHost(environment) {
            return temporary.appending(path: "Setpiece-TestHost-\(runID)", directoryHint: .isDirectory)
        }
        return applicationSupport.appending(path: "LayoutKeeper", directoryHint: .isDirectory)
    }

    func upsert(_ scene: SavedScene) {
        if let i = scenes.firstIndex(where: { $0.id == scene.id }) {
            scenes[i] = scene
        } else {
            scenes.append(scene)
        }
        save()
        onChange?()
    }

    func delete(_ id: SavedScene.ID) {
        scenes.removeAll { $0.id == id }
        save()
        onChange?()
    }

    private func load() {
        guard let data = try? Data(contentsOf: url) else { return }
        do {
            scenes = try JSONDecoder().decode([SavedScene].self, from: data)
        } catch {
            // Keep the unreadable file instead of overwriting it on the next save.
            let backup = url.deletingPathExtension().appendingPathExtension("unreadable.json")
            try? FileManager.default.moveItem(at: url, to: backup)
            Logger(subsystem: "dev.layoutkeeper.LayoutKeeper", category: "store")
                .error("store unreadable, moved to \(backup.path, privacy: .public): \(error)")
        }
    }

    /// Scene names Siri and Spotlight phrases were last told about.
    private var announcedNames: [String] = []

    private func save() {
        // "Switch to <scene>" phrases list scene names: refresh them when the names change.
        let names = scenes.map(\.name)
        if names != announcedNames {
            announcedNames = names
            SetpieceShortcuts.updateAppShortcutParameters()
        }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(scenes).write(to: url, options: .atomic)
        } catch {
            Logger(subsystem: "dev.layoutkeeper.LayoutKeeper", category: "store")
                .error("save failed: \(error)")
        }
    }
}
