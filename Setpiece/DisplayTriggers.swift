import AppKit
import OSLog

private let triggerLog = Logger(subsystem: "dev.layoutkeeper.LayoutKeeper", category: "triggers")

/// Restore a scene when a given display connects or disconnects.
struct DisplayTrigger: Codable, Equatable, Sendable {
    /// The display's UUID, the same key layouts and wallpapers use.
    var displayID: String
    /// Its name when the trigger was set, for menus while it's unplugged.
    var displayName: String
    /// false: when it connects; true: when it disconnects.
    var onDisconnect: Bool

    var summary: String { "\(onDisconnect ? "Disconnecting" : "Connecting") \(displayName)" }
}

/// Which displays came and went between two looks at the attached ones.
struct DisplayChange: Equatable, Sendable {
    var connected: Set<String>
    var disconnected: Set<String>

    init(connected: Set<String> = [], disconnected: Set<String> = []) {
        self.connected = connected
        self.disconnected = disconnected
    }

    /// A resolution, arrangement or mirroring change attaches and removes nothing,
    /// so it never fires a trigger.
    init(before: Set<String>, after: Set<String>) {
        self.init(connected: after.subtracting(before), disconnected: before.subtracting(after))
    }

    var isEmpty: Bool { connected.isEmpty && disconnected.isEmpty }
}

enum DisplayTriggerPolicy {
    /// The scene a change starts: the first, in menu order, whose trigger it matches.
    /// One switch per change, even when several displays come and go at once.
    static func scene(for change: DisplayChange, among scenes: [SavedScene]) -> (SavedScene, DisplayTrigger)? {
        for scene in scenes {
            guard let t = scene.displayTrigger else { continue }
            let hit = t.onDisconnect ? change.disconnected.contains(t.displayID) : change.connected.contains(t.displayID)
            if hit { return (scene, t) }
        }
        return nil
    }

    /// Setting a trigger on one scene takes the same display and direction off the
    /// others, so a display change only ever has one scene to go to.
    static func setting(_ trigger: DisplayTrigger?, on id: SavedScene.ID, in scenes: [SavedScene]) -> [SavedScene] {
        scenes.map { scene in
            var scene = scene
            if scene.id == id {
                scene.displayTrigger = trigger
            } else if let trigger, let other = scene.displayTrigger,
                      other.displayID == trigger.displayID, other.onDisconnect == trigger.onDisconnect {
                scene.displayTrigger = nil
            }
            return scene
        }
    }

    /// For last-run.json: "display connected: DELL U2720Q".
    static func reason(_ t: DisplayTrigger) -> String {
        "display \(t.onDisconnect ? "disconnected" : "connected"): \(t.displayName)"
    }
}

/// A display a trigger can be set for: one attached now, or a scene's saved one.
struct TriggerDisplay: Identifiable, Equatable, Sendable {
    var id: String
    var name: String
    var attached: Bool

    /// Attached displays first, by name, then any saved trigger's display that's unplugged.
    static func choices(attached: [(id: String, name: String)], saved: [DisplayTrigger]) -> [TriggerDisplay] {
        var list = attached.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .map { TriggerDisplay(id: $0.id, name: $0.name, attached: true) }
        for t in saved where !list.contains(where: { $0.id == t.displayID }) {
            list.append(TriggerDisplay(id: t.displayID, name: t.displayName, attached: false))
        }
        return list
    }
}

/// Watches for displays coming and going. Plugging in a display sends several
/// screen-change notifications over a second or so, and so does waking with one
/// attached; the watcher waits for them to settle before comparing.
@MainActor
final class DisplayWatcher {
    static let settle: Duration = .milliseconds(1500)
    private var known: Set<String>
    private var pending: Task<Void, Never>?
    private var token: NSObjectProtocol?
    private let onChange: (DisplayChange) -> Void

    init(onChange: @escaping (DisplayChange) -> Void) {
        self.onChange = onChange
        known = Self.attachedIDs()
        token = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                       object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensChanged() }
        }
        triggerLog.notice("watching displays: \(self.known.count) attached")
    }

    static func attachedIDs() -> Set<String> { Set(attached().map(\.id)) }

    static func attached() -> [(id: String, name: String)] {
        NSScreen.screens.compactMap { s in DisplaySetup.uuid(of: s).map { ($0, s.localizedName) } }
    }

    private func screensChanged() {
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: Self.settle)
            guard !Task.isCancelled, let self else { return }
            let now = Self.attachedIDs()
            let change = DisplayChange(before: known, after: now)
            known = now
            guard !change.isEmpty else { return }
            triggerLog.notice("displays changed: +\(change.connected.count) -\(change.disconnected.count)")
            onChange(change)
        }
    }
}
