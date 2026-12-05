import Foundation

/// "Keep the layout from before": the way back after a scene's layout is updated.
/// It's offered under "‹Scene›'s layout updated. Where you moved things is kept."
/// once a scene has remembered where you moved things. An update is Save Current
/// Layout, a learned layout (Settings › Learn layouts) or a Save in Adjust Layout;
/// a card (`LayoutUpdatedCard.swift`) and the scene's menu then offer Keep the Layout
/// from Before, which puts back what the update replaced (`LayoutUndoHistory` keeps
/// the last few). Kept pure for tests.
struct LayoutUndo: Codable, Equatable, Sendable {
    /// What an update can change: every display setup's saved windows, the app list
    /// (a capture adds the apps it found) and the arrangement (Adjust Layout).
    struct Saved: Codable, Equatable, Sendable {
        var layouts: [String: Layout]
        var bundleIDs: [String]
        var arrangement: Arrangement?

        init(_ scene: SavedScene) {
            layouts = scene.layouts
            bundleIDs = scene.bundleIDs
            arrangement = scene.arrangement
        }
    }

    var sceneID: UUID
    var before: Saved
    var after: Saved

    /// The undo once `after` has replaced `before`. Updates in a row to the same scene
    /// (learning saves at every pause in a drag) go back to the layout before the first
    /// of them. Nothing changed: `previous` stands. Back to where the run started:
    /// nothing to undo.
    static func recording(before: SavedScene, after: SavedScene, previous: LayoutUndo?) -> LayoutUndo? {
        let old = Saved(before), new = Saved(after)
        guard before.id == after.id, old != new else { return previous }
        if let previous, previous.sceneID == after.id, previous.after == old {
            return previous.before == new ? nil : LayoutUndo(sceneID: after.id, before: previous.before, after: new)
        }
        return LayoutUndo(sceneID: after.id, before: old, after: new)
    }

    /// `scene` as it was before the update, everything else (name, sites, notes, …)
    /// as it is now. nil for another scene, or once the scene's layouts, apps or
    /// arrangement have changed since (another save, Add App, Remove App): putting the
    /// old ones back then would undo that too.
    func reverted(_ scene: SavedScene) -> SavedScene? {
        guard scene.id == sceneID, Saved(scene) == after else { return nil }
        var scene = scene
        scene.layouts = before.layouts
        scene.bundleIDs = before.bundleIDs
        scene.arrangement = before.arrangement
        return scene
    }

    static let menuTitle = "Keep the Layout from Before"
}

/// The last few updates of each scene's layout, newest last, so Keep the Layout from
/// Before can step back more than once: each use puts back what one update replaced,
/// and the one before it is offered next. Saved to layout-undos.json beside
/// scenes.json after each change and read at launch (`load`, `save`), so the way back
/// survives a relaunch. Each entry keeps the whole state its update left (`after`),
/// so after a relaunch it's offered only while the scene still has exactly that: any
/// change since, in the app or to scenes.json while it was closed, makes it stale.
///
/// A run of learned updates (the saves at each pause in a drag, while the "layout
/// updated" card is still up) is one entry going back to before the run; any other
/// update, or one after the card has gone, is an entry of its own. Kept pure for tests.
struct LayoutUndoHistory: Codable, Equatable, Sendable {
    /// Updates kept per scene; older ones are dropped.
    static let perScene = 3

    private(set) var entries: [LayoutUndo] = []

    /// Remembers that `after` replaced `before`. `continuingRun`: the update carries on
    /// the run the newest entry stands for, so it joins that entry instead (and an
    /// entry whose run is back where it started is dropped). Nothing changed: nothing kept.
    mutating func record(before: SavedScene, after: SavedScene, continuingRun: Bool) {
        if continuingRun, let last = entries.last, last.sceneID == after.id, last.after == LayoutUndo.Saved(before) {
            entries.removeLast()
            if let joined = LayoutUndo.recording(before: before, after: after, previous: last) {
                entries.append(joined)
            }
            return
        }
        guard let fresh = LayoutUndo.recording(before: before, after: after, previous: nil) else { return }
        entries.append(fresh)
        while entries.filter({ $0.sceneID == after.id }).count > Self.perScene,
              let oldest = entries.firstIndex(where: { $0.sceneID == after.id }) {
            entries.remove(at: oldest)
        }
    }

    /// The scene's newest update, while it can still be put back (nothing else has
    /// changed the scene since).
    func undo(for scene: SavedScene) -> LayoutUndo? {
        guard let last = entries.last(where: { $0.sceneID == scene.id }), last.reverted(scene) != nil else { return nil }
        return last
    }

    func canRevert(_ scene: SavedScene) -> Bool {
        undo(for: scene) != nil
    }

    /// `scene` with its newest update undone, which leaves the history; the update
    /// before it is offered next. nil: nothing to put back.
    mutating func revert(_ scene: SavedScene) -> SavedScene? {
        guard let index = entries.lastIndex(where: { $0.sceneID == scene.id }),
              let reverted = entries[index].reverted(scene) else { return nil }
        entries.remove(at: index)
        return reverted
    }

    /// The history as `scenes` are now, for a launch: entries of scenes that are gone
    /// are dropped, and so is every entry of a scene whose newest one can no longer be
    /// put back (the scene changed since, so none behind it can be reached either).
    /// At most `perScene` are kept per scene, the newest.
    func keeping(_ scenes: [SavedScene]) -> LayoutUndoHistory {
        let byID = Dictionary(scenes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let live = Set(byID.compactMap { id, scene in
            entries.last(where: { $0.sceneID == id })?.reverted(scene) != nil ? id : nil
        })
        var kept: [LayoutUndo] = []
        var counts: [UUID: Int] = [:]
        for entry in entries.reversed() where live.contains(entry.sceneID) {
            counts[entry.sceneID, default: 0] += 1
            if counts[entry.sceneID, default: 0] <= Self.perScene { kept.append(entry) }
        }
        var history = LayoutUndoHistory()
        history.entries = kept.reversed()
        return history
    }

    /// layout-undos.json, beside scenes.json in `SceneStore.dataDirectory` (a
    /// throwaway folder when the app is hosting the tests).
    static var defaultURL: URL {
        SceneStore.dataDirectory.appending(path: "layout-undos.json")
    }

    /// The history saved at `url`, made to fit `scenes` (`keeping`). A missing or
    /// unreadable file is an empty history: losing the way back is better than failing.
    static func load(from url: URL, scenes: [SavedScene]) -> LayoutUndoHistory {
        guard let data = try? Data(contentsOf: url),
              let history = try? JSONDecoder().decode(LayoutUndoHistory.self, from: data) else {
            return LayoutUndoHistory()
        }
        return history.keeping(scenes)
    }

    /// Writes the history to `url`, atomically; an empty history removes the file.
    func save(to url: URL) throws {
        if entries.isEmpty {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            return
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}
