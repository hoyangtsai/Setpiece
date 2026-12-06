import AppKit
import SwiftUI

/// What updated a scene's layout.
enum LayoutUpdateSource: Equatable, Sendable {
    /// Save Current Layout, from the menu.
    case saved
    /// A learned layout (Settings › Learn layouts as I move windows).
    case learned
    /// Save in Adjust Layout.
    case adjusted
}

/// "‹Scene›'s layout updated · Where you moved things is kept · Keep the layout
/// from before": a small card shown with each update, so the way back is offered where
/// you are rather than only in the menu. When it shows, stays and goes, kept pure for tests.
///
/// Every update shows it, Save Current Layout included: that item sits just under
/// Restore, and a slip there replaces the saved layout with no other sign but the
/// status line. A learned layout saves at each pause in a drag, so learned updates to
/// one scene in a row, each within `visibleFor` of the last, are one run: one card,
/// its time restarted, and one undo back to before the run (`LayoutUndoHistory`).
struct LayoutUpdatedCardPolicy: Equatable, Sendable {
    /// How long the card stays: about as long as a notification banner.
    static let visibleFor: TimeInterval = 8
    /// With the pointer over the card at its time, it waits this much longer.
    static let holdWhileHovered: TimeInterval = 2

    struct Shown: Equatable, Sendable {
        var sceneID: UUID
        var source: LayoutUpdateSource
        var hidesAt: Date
    }

    /// The learned run in progress: its scene and its latest update.
    struct Run: Equatable, Sendable {
        var sceneID: UUID
        var lastAt: Date
    }

    enum Effect: Equatable, Sendable {
        /// Nothing to do on screen.
        case none
        /// Show the card for `shown`, replacing any card up.
        case show
        /// The card up stays, with a new time (`shown.hidesAt`).
        case refresh
        /// Take the card down.
        case hide
    }

    private(set) var shown: Shown?
    private(set) var run: Run?

    /// Whether an update carries on the learned run: learned, the same scene, and
    /// within `visibleFor` of the run's last update, which no click has ended.
    func continuesRun(_ sceneID: UUID, source: LayoutUpdateSource, at now: Date) -> Bool {
        guard source == .learned, let run, run.sceneID == sceneID else { return false }
        return now < run.lastAt.addingTimeInterval(Self.visibleFor)
    }

    /// A scene's layout was updated. `undoable`: Keep the Layout from Before can put
    /// back what it replaced (not when a run came back to where it started).
    /// `cardsOn`: the setting.
    mutating func updated(_ sceneID: UUID, source: LayoutUpdateSource, at now: Date,
                          undoable: Bool, cardsOn: Bool) -> Effect {
        let continuing = continuesRun(sceneID, source: source, at: now)
        run = source == .learned ? Run(sceneID: sceneID, lastAt: now) : nil
        let hidesAt = now.addingTimeInterval(Self.visibleFor)
        guard cardsOn, undoable else {
            // A card for this scene would now undo something else; off, none stays.
            guard let shown, !cardsOn || shown.sceneID == sceneID else { return .none }
            self.shown = nil
            return .hide
        }
        if continuing, shown?.sceneID == sceneID {
            shown?.hidesAt = hidesAt
            return .refresh
        }
        shown = Shown(sceneID: sceneID, source: source, hidesAt: hidesAt)
        return .show
    }

    /// The card's time came. Over the card, the pointer holds it a little longer.
    mutating func expire(at now: Date, pointerInside: Bool) -> Effect {
        guard let shown, now >= shown.hidesAt else { return .none }
        if pointerInside {
            self.shown?.hidesAt = now.addingTimeInterval(Self.holdWhileHovered)
            return .refresh
        }
        self.shown = nil
        return .hide
    }

    /// The card's × was clicked: it goes, and the run ends, so the next move is a new
    /// card and a new undo.
    mutating func closed() -> Effect {
        run = nil
        guard shown != nil else { return .none }
        shown = nil
        return .hide
    }

    /// Keep the Layout from Before was used on the scene (card or menu): its card goes,
    /// and its run ends.
    mutating func undone(_ sceneID: UUID) -> Effect {
        if run?.sceneID == sceneID { run = nil }
        guard shown?.sceneID == sceneID else { return .none }
        shown = nil
        return .hide
    }

    static func title(sceneName: String) -> String {
        "\(sceneName)'s layout updated"
    }

    /// The line for a learned update; the others say what was saved.
    static func message(_ source: LayoutUpdateSource) -> String {
        switch source {
        case .learned: "Where you moved things is kept."
        case .saved: "Saved where its windows are now."
        case .adjusted: "Saved as you set it in Adjust Layout."
        }
    }
}

/// Where the card sits.
enum LayoutUpdatedCardPlacement {
    /// Centred just above the scene bar when it's showing, as the Dock offer and the
    /// mini-map are: near the scene tabs it's about. Without the bar, the top right of
    /// `visible` (the screen's visible frame), where notification banners come.
    static func frame(size: CGSize, bar: CGRect?, visible: CGRect) -> CGRect {
        if let bar {
            return CGRect(x: (bar.midX - size.width / 2).rounded(), y: (bar.maxY + 8).rounded(),
                          width: size.width, height: size.height)
        }
        return CGRect(x: (visible.maxX - size.width - 16).rounded(), y: (visible.maxY - size.height - 12).rounded(),
                      width: size.width, height: size.height)
    }
}

/// Shows the card. Like the Dock offer it never takes the keyboard or focus (a
/// borderless non-activating panel, which can't become key), so only a click acts.
@MainActor
final class LayoutUpdatedCardController {
    private var policy = LayoutUpdatedCardPolicy()
    private var panel: NSPanel?
    private var timer: Task<Void, Never>?
    /// Hides or brings back the card when a full-screen app comes or goes.
    private var spaceWatch: SpaceChangeWatcher?
    /// Keep the Layout from Before on the card's scene.
    var onKeep: ((UUID) -> Void)?
    private let enabled = !OnboardingPolicy.isTestHost(ProcessInfo.processInfo.environment)

    var isShowing: Bool { policy.shown != nil }

    /// Asked before the update is recorded: whether it joins the learned run in progress.
    func continuesRun(_ sceneID: UUID, source: LayoutUpdateSource, at now: Date = .now) -> Bool {
        policy.continuesRun(sceneID, source: source, at: now)
    }

    /// After the update is recorded: shows, refreshes or hides the card.
    func updated(_ scene: SavedScene, source: LayoutUpdateSource, undoable: Bool, cardsOn: Bool, at now: Date = .now) {
        let effect = policy.updated(scene.id, source: source, at: now, undoable: undoable, cardsOn: cardsOn && enabled)
        apply(effect, sceneName: scene.name)
    }

    /// Keep the Layout from Before was used on `sceneID`.
    func undone(_ sceneID: UUID) {
        apply(policy.undone(sceneID), sceneName: "")
    }

    private func apply(_ effect: LayoutUpdatedCardPolicy.Effect, sceneName: String) {
        switch effect {
        case .none: return
        case .show:
            guard let shown = policy.shown else { return }
            show(sceneName: sceneName, shown: shown)
        case .refresh:
            schedule()
        case .hide:
            close()
        }
    }

    private func show(sceneName: String, shown: LayoutUpdatedCardPolicy.Shown) {
        let sceneID = shown.sceneID
        let card = LayoutUpdatedCard(
            title: LayoutUpdatedCardPolicy.title(sceneName: sceneName),
            message: LayoutUpdatedCardPolicy.message(shown.source),
            keep: { [weak self] in self?.onKeep?(sceneID) },
            close: { [weak self] in
                guard let self else { return }
                self.apply(self.policy.closed(), sceneName: "")
            })
        let panel = self.panel ?? makePanel()
        let host = NSHostingView(rootView: card)
        host.sizingOptions = [.intrinsicContentSize]
        panel.contentView = host
        host.layoutSubtreeIfNeeded()
        panel.setFrame(Self.frame(size: host.fittingSize), display: true)
        let wasVisible = panel.isVisible
        self.panel = panel
        if wasVisible {
            // Replacing a card, maybe one fading out: fully up again at once.
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                panel.animator().alphaValue = 1
            }
        } else {
            // Out of the way of a full-screen app on its display, and back once it's left.
            if spaceWatch == nil {
                spaceWatch = SpaceChangeWatcher { [weak self] in
                    guard let self, self.isShowing, let panel = self.panel else { return }
                    panel.alphaValue = 1
                    FullScreenWindows.show(panel)
                }
            }
            if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                panel.alphaValue = 1
                FullScreenWindows.show(panel)
            } else {
                panel.alphaValue = 0
                FullScreenWindows.show(panel)
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.2
                    panel.animator().alphaValue = 1
                }
            }
        }
        schedule()
    }

    /// Above the scene bar while it's on screen, else the top right of the pointer's screen.
    private static func frame(size: CGSize) -> CGRect {
        let bar = NSApp.windows.first { $0 is SceneBarPanel && $0.isVisible }
        let pointer = NSEvent.mouseLocation
        let screen = bar?.screen
            ?? NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main ?? NSScreen.screens.first
        return LayoutUpdatedCardPlacement.frame(size: size, bar: bar?.frame,
                                                visible: screen?.visibleFrame ?? .zero)
    }

    /// Wakes at the card's time; the pointer over it holds it a little longer.
    private func schedule() {
        timer?.cancel()
        guard let hidesAt = policy.shown?.hidesAt else { return }
        timer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(max(0, hidesAt.timeIntervalSinceNow)))
            guard !Task.isCancelled, let self else { return }
            let inside = self.panel?.frame.contains(NSEvent.mouseLocation) ?? false
            switch self.policy.expire(at: .now, pointerInside: inside) {
            case .hide: self.close()
            case .none, .refresh, .show: self.schedule()
            }
        }
    }

    private func close() {
        timer?.cancel()
        timer = nil
        guard let panel, panel.isVisible else { return }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            panel.orderOut(nil)
            return
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.2
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self, weak panel] in
            MainActor.assumeIsolated {
                // Shown again while fading: leave it up.
                guard let self, let panel, self.policy.shown == nil else { return }
                panel.orderOut(nil)
            }
        })
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        // With the scene bar and the Dock offer: above the Dock, so it never hides the card.
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        PanelStyle.adopt(panel)
        return panel
    }
}

private struct LayoutUpdatedCard: View {
    let title: String
    let message: String
    let keep: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "rectangle.3.group")
                    .font(.system(size: 16))
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .frame(width: 18, height: 18)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Close")
                .accessibilityLabel("Close")
            }
            HStack {
                Spacer()
                Button(LayoutUndo.menuTitle, action: keep)
            }
        }
        .padding(14)
        .frame(width: 320)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.18)))
    }
}
