import AppKit
import SwiftUI

// The scene bar's mini-map: hovering a scene's tab shows, just above the bar, that
// scene's saved layout for the displays attached now (the displays to scale, its
// windows as rounded rectangles with their app icons), its name and its note. It's
// a card panel of its own beside the bar panel.

// MARK: Content

/// Pure: what the preview shows for a scene on the current display setup.
struct SceneBarPreviewContent: Equatable, Sendable {
    var sceneID: SavedScene.ID
    var name: String
    /// The scene's keyboard shortcut, as the menu shows it.
    var shortcut: String?
    var note: String?
    var displays: [Display]
    /// The saved windows, on the display they were saved on, clipped to it.
    var tiles: [MiniMapTile]
    /// Whether the scene has a layout saved for these displays at all.
    var hasLayout: Bool

    static let noLayout = "No layout saved for these displays"
    static let noWindows = "No windows saved for these displays"

    /// What the map says instead of windows, if it has none to show.
    var emptyMessage: String? {
        if !hasLayout { return Self.noLayout }
        return tiles.isEmpty ? Self.noWindows : nil
    }

    init(scene: SavedScene, displays: [Display], shortcut: String? = nil) {
        sceneID = scene.id
        name = scene.name
        self.shortcut = shortcut
        note = scene.note?.text
        self.displays = displays
        let layout = scene.layouts[DisplaySetup.key(displays)]
        hasLayout = layout != nil
        tiles = Self.tiles(layout?.windows ?? [], displays: displays)
    }

    /// The windows at their saved frames, as `MiniMapContent` places them, except that a
    /// window saved on a display that isn't attached is left out rather than moved to the
    /// first one, and each is cut to its display's bounds (nothing hangs off the map).
    static func tiles(_ windows: [WindowSnapshot], displays: [Display]) -> [MiniMapTile] {
        let known = Set(displays.map(\.id))
        return MiniMapContent.savedTiles(windows.filter { known.contains($0.displayID) }, displays: displays)
            .compactMap { tile in
                guard let display = displays.first(where: { $0.id == tile.displayID }) else { return nil }
                let clipped = tile.frame.intersection(display.bounds)
                guard !clipped.isNull, clipped.width >= 1, clipped.height >= 1 else { return nil }
                var t = tile
                t.frame = clipped
                return t
            }
    }

    /// The map's size: `width` wide, as tall as the displays' union needs at that width,
    /// kept between `minHeight` and `maxHeight` (the map centres the displays in it).
    static func mapSize(displays: [Display], width: CGFloat = 240,
                        minHeight: CGFloat = 80, maxHeight: CGFloat = 160) -> CGSize {
        let world = displays.map(\.bounds).reduce(CGRect.null) { $0.union($1) }
        guard !world.isNull, world.width > 0, world.height > 0 else { return CGSize(width: width, height: minHeight) }
        let height = (width - 16) * world.height / world.width + 16   // `MiniMapLayout`'s 8 pt padding
        return CGSize(width: width, height: min(max(height, minHeight), maxHeight).rounded())
    }
}

// MARK: Placement

/// Pure: where the preview goes. Screen space here is AppKit's (bottom-left origin, y up).
struct SceneBarPreviewPlacement: Equatable, Sendable {
    /// The card.
    var card: CGRect
    /// The strip between the tab's top and the card: part of the preview, so the pointer
    /// can go up from the tab into the card without leaving both. Empty if they touch.
    var bridge: CGRect
    /// The preview's window: the card and the bridge.
    var window: CGRect { bridge.isEmpty ? card : card.union(bridge) }

    /// Space between the bar's top edge and the card.
    static let gap: CGFloat = 6
    /// The least space between the card and the visible frame's edges.
    static let margin: CGFloat = 8

    /// The card centred over the tab, `gap` above the bar, kept inside `visible` (the bar's
    /// screen minus the menu bar and Dock): pushed in from the sides, and down if the
    /// screen is too short for it above the bar.
    init(cardSize: CGSize, tab: CGRect, barTop: CGFloat, visible: CGRect) {
        let m = Self.margin
        let minX = visible.minX + m, maxX = visible.maxX - m - cardSize.width
        let x = maxX < minX ? minX : min(max(tab.midX - cardSize.width / 2, minX), maxX)
        let y = min(barTop + Self.gap, visible.maxY - m - cardSize.height)
        card = CGRect(x: x.rounded(), y: y.rounded(), width: cardSize.width, height: cardSize.height)
        let height = card.minY - tab.maxY
        bridge = height > 0
            ? CGRect(x: tab.minX, y: tab.maxY, width: tab.width, height: height)
            : .zero
    }

    /// A rect SwiftUI measured `in: .global` in a borderless window whose content fills it
    /// (top-left origin, y down), on screen.
    static func screenRect(_ global: CGRect, in windowFrame: CGRect) -> CGRect {
        CGRect(x: windowFrame.minX + global.minX, y: windowFrame.maxY - global.maxY,
               width: global.width, height: global.height)
    }

    /// Whether `point` is in the preview, give or take `slop` points. The pointer that
    /// just left a tab upward is a fraction of a point above it, in the bridge.
    func contains(_ point: CGPoint, slop: CGFloat = 1) -> Bool {
        card.insetBy(dx: -slop, dy: -slop).contains(point)
            || (!bridge.isEmpty && bridge.insetBy(dx: 0, dy: -slop).contains(point))
    }
}

/// How the preview comes and goes.
enum SceneBarPreviewMotion {
    /// How long the pointer rests on a tab before its preview shows, so passing over doesn't flash it.
    static let hoverDelay = Duration.milliseconds(400)
    /// The fade and grow in. With Reduce Motion: none, it's just there.
    static let appearDuration = 0.14
    static let appearScale = 0.96

    static func fadeDuration(reduceMotion: Bool) -> TimeInterval { reduceMotion ? 0 : appearDuration }
}

// MARK: Controller

extension EnvironmentValues {
    /// The scene bar's preview, for its tabs to report hovering to. nil elsewhere.
    @Entry var sceneBarPreview: SceneBarPreviewController? = nil
}

/// Shows and hides the preview as the pointer moves over the scene bar's tabs and the
/// preview. It never takes focus: its panel can't become key, and nothing activates the app.
/// The only timer is the hover delay; after that, hover enter/exit events drive it.
@MainActor
final class SceneBarPreviewController {
    private let model: AppModel
    /// The bar the tabs are in, for turning their frames into screen points.
    weak var bar: NSWindow?
    private var panel: SceneBarPreviewPanel?

    private struct Hovered: Equatable {
        var sceneID: SavedScene.ID
        var shortcut: String?
        /// The tab, in the bar's SwiftUI `.global` space.
        var frame: CGRect
    }
    /// The tab under the pointer.
    private var hovered: Hovered?
    /// The pointer is over the row of tabs (a tab, or the space between two).
    private var overTabs = false
    /// The pointer is over the preview (the card, or the bridge down to the tab).
    private var overPreview = false
    /// The scene the preview is showing, and where.
    private var shown: (sceneID: SavedScene.ID, placement: SceneBarPreviewPlacement)?
    /// The hover delay running for the hovered tab.
    private var pending: Task<Void, Never>?
    /// Bumped on every fresh appearance, so the card grows in again.
    private var appearance = 0

    init(model: AppModel) {
        self.model = model
    }

    // MARK: Events

    /// The pointer came onto or left a scene's tab.
    func tab(_ sceneID: SavedScene.ID, shortcut: String?, frame: CGRect, hovering: Bool) {
        if hovering {
            hovered = Hovered(sceneID: sceneID, shortcut: shortcut, frame: frame)
            pending?.cancel()
            pending = nil
            if shown != nil {
                // Sliding along the tabs: the preview moves straight to this one.
                show()
            } else {
                pending = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: SceneBarPreviewMotion.hoverDelay)
                    guard !Task.isCancelled, let self else { return }
                    self.pending = nil
                    self.show()
                }
            }
        } else {
            guard hovered?.sceneID == sceneID else { return }
            hovered = nil
            pending?.cancel()
            pending = nil
            settle()
        }
    }

    /// The tab moved or resized (the bar grew, the scene became active).
    func tabMoved(_ sceneID: SavedScene.ID, frame: CGRect) {
        guard hovered?.sceneID == sceneID else { return }
        hovered?.frame = frame
        if shown?.sceneID == sceneID { show() }
    }

    /// The pointer came onto or left the row of tabs.
    func tabs(hovering: Bool) {
        overTabs = hovering
        if !hovering { settle() }
    }

    /// The pointer came onto or left the preview.
    fileprivate func preview(hovering: Bool) {
        overPreview = hovering
        if !hovering { settle() }
    }

    /// A tab was clicked: switching scenes, so put the preview away until the pointer comes back.
    func dismiss() {
        pending?.cancel()
        pending = nil
        hovered = nil
        hide()
    }

    /// The bar was placed again. A new scene or a hidden bar puts the preview away;
    /// otherwise it follows its tab.
    func barChanged(sceneChanged: Bool, visible: Bool) {
        if sceneChanged || !visible {
            dismiss()
        } else if shown != nil {
            show()
        }
    }

    /// Leaving a tab, the row or the preview: hides the preview unless the pointer is
    /// still on one of them. Into the space between two tabs it stays, so sliding to the
    /// next tab moves it there without a gap; up into the preview it stays too, before
    /// the preview's own hover arrives.
    private func settle() {
        guard hovered == nil, !overTabs, !overPreview else { return }
        if let shown, shown.placement.contains(NSEvent.mouseLocation) { return }
        hide()
    }

    // MARK: Showing

    private func show() {
        guard let hovered, let bar, bar.isVisible,
              let scene = model.store.scenes.first(where: { $0.id == hovered.sceneID }),
              let screen = bar.screen else {
            hide()
            return
        }
        let content = SceneBarPreviewContent(scene: scene, displays: DisplaySetup.current(),
                                             shortcut: hovered.shortcut)
        let card = SceneBarPreviewCard(content: content, scene: scene)
        let size = NSHostingView(rootView: card).fittingSize
        let tab = SceneBarPreviewPlacement.screenRect(hovered.frame, in: bar.frame)
        // The bar sits at the bottom of its window, which can be held taller while it animates.
        let barTop = bar.frame.minY + (bar.contentView?.fittingSize.height ?? bar.frame.height)
        let placement = SceneBarPreviewPlacement(cardSize: size, tab: tab, barTop: barTop,
                                                 visible: screen.visibleFrame)
        let fresh = shown == nil
        if fresh { appearance += 1 }
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let panel = self.panel ?? SceneBarPreviewPanel(level: bar.level)
        self.panel = panel
        panel.show(SceneBarPreviewRoot(card: card, placement: placement, appearance: appearance,
                                       animates: fresh && !reduceMotion,
                                       hover: { [weak self] in self?.preview(hovering: $0) }),
                   frame: placement.window, fade: fresh ? SceneBarPreviewMotion.fadeDuration(reduceMotion: reduceMotion) : 0)
        shown = (scene.id, placement)
    }

    private func hide() {
        shown = nil
        overPreview = false
        panel?.orderOut(nil)
    }
}

// MARK: Panel

/// The preview's own small window: borderless, non-activating, never key, one level above
/// the bar, so it shows without taking focus from the app you're in or resizing the bar.
@MainActor
private final class SceneBarPreviewPanel: NSPanel {
    private let host = NSHostingView(rootView: AnyView(EmptyView()))

    init(level barLevel: NSWindow.Level) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        isFloatingPanel = true
        level = NSWindow.Level(rawValue: barLevel.rawValue + 1)
        // Same Spaces as the bar: not over a full-screen app.
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        hidesOnDeactivate = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        animationBehavior = .none
        // The controller sets the frame; the content doesn't size the window.
        host.sizingOptions = []
        contentView = host
        PanelStyle.adopt(self)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func show(_ root: SceneBarPreviewRoot, frame: CGRect, fade: TimeInterval) {
        host.rootView = AnyView(root)
        setFrame(frame, display: true)
        invalidateShadow()
        guard !isVisible else { return }
        alphaValue = fade > 0 ? 0 : 1
        orderFrontRegardless()
        if fade > 0 {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = fade
                animator().alphaValue = 1
            }
        }
    }
}

// MARK: Views

/// The card and the bridge, at their places in the preview's window.
private struct SceneBarPreviewRoot: View {
    let card: SceneBarPreviewCard
    let placement: SceneBarPreviewPlacement
    let appearance: Int
    let animates: Bool
    let hover: (Bool) -> Void

    var body: some View {
        let window = placement.window
        // Window space has y up; SwiftUI's has y down.
        let cardTop = window.maxY - placement.card.maxY
        ZStack(alignment: .topLeading) {
            if !placement.bridge.isEmpty {
                // All but invisible, but not clear: the window server sends the pointer
                // through fully clear pixels, and this is the way up from the tab.
                Rectangle()
                    .fill(Color.black.opacity(0.02))
                    .frame(width: placement.bridge.width, height: placement.bridge.height)
                    .offset(x: placement.bridge.minX - window.minX, y: window.maxY - placement.bridge.maxY)
                    .onHover(perform: hover)
            }
            GrowIn(animates: animates) { card }
                .id(appearance)
                .offset(x: placement.card.minX - window.minX, y: cardTop)
                .onHover(perform: hover)
        }
        .frame(width: window.width, height: window.height, alignment: .topLeading)
    }
}

/// Grows in from a little smaller as it appears, from the bottom, toward the bar.
private struct GrowIn<Content: View>: View {
    let animates: Bool
    @ViewBuilder let content: Content
    @State private var grown = false

    var body: some View {
        content
            .scaleEffect(grown || !animates ? 1 : SceneBarPreviewMotion.appearScale, anchor: .bottom)
            .onAppear {
                guard animates else { return }
                withAnimation(.easeOut(duration: SceneBarPreviewMotion.appearDuration)) { grown = true }
            }
    }
}

/// The scene's name (and shortcut), its note, and its mini-map.
struct SceneBarPreviewCard: View {
    let content: SceneBarPreviewContent
    let scene: SavedScene

    var body: some View {
        let mapSize = SceneBarPreviewContent.mapSize(displays: content.displays)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                SceneGlyph(scene: scene, size: 12)
                    .foregroundStyle(scene.color.map { AnyShapeStyle($0.color) } ?? AnyShapeStyle(.secondary))
                Text(content.name)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let shortcut = content.shortcut {
                    Text(shortcut)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            if let note = content.note {
                Label { Text(note).lineLimit(3) } icon: { Image(systemName: "note.text") }
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            SceneBarPreviewMap(content: content)
                .frame(width: mapSize.width, height: mapSize.height)
        }
        .padding(10)
        .frame(width: mapSize.width + 20)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.18)))
        .accessibilityElement(children: .combine)
    }
}

/// The displays to scale, as the Adjust Layout… map draws them, with the scene's windows
/// as rounded rectangles holding their app's icon. Read-only, no labels or tooltips.
private struct SceneBarPreviewMap: View {
    let content: SceneBarPreviewContent

    var body: some View {
        GeometryReader { geo in
            let map = MiniMapLayout(displays: content.displays, size: geo.size)
            ZStack(alignment: .topLeading) {
                ForEach(content.displays, id: \.id) { d in
                    let r = map.toMap(d.bounds)
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color.primary.opacity(0.08))
                        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Color.primary.opacity(0.25)))
                        .overlay(alignment: .top) {
                            Rectangle().fill(Color.primary.opacity(0.12))
                                .frame(height: max(0, map.toMap(d.visibleFrame).minY - r.minY))
                        }
                        .frame(width: r.width, height: r.height)
                        .offset(x: r.minX, y: r.minY)
                }
                ForEach(content.tiles) { tile in
                    let r = map.toMap(tile.frame)
                    let shape = RoundedRectangle(cornerRadius: 2.5)
                    shape
                        .fill(Color.accentColor.opacity(0.18))
                        .background(shape.fill(.background.opacity(0.85)))
                        .overlay(shape.strokeBorder(Color.accentColor.opacity(0.6)))
                        .overlay { icon(tile.bundleID, in: r.size) }
                        .frame(width: max(r.width, 2), height: max(r.height, 2))
                        .offset(x: r.minX, y: r.minY)
                }
                if let message = content.emptyMessage {
                    Text(message)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12)
                        .frame(width: geo.size.width, height: geo.size.height)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
        .accessibilityLabel(content.emptyMessage ?? accessibilityApps)
    }

    @ViewBuilder private func icon(_ bundleID: String, in size: CGSize) -> some View {
        let side = min(22, size.width * 0.6, size.height * 0.6)
        if side >= 6, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            // The same image every time (see `AppIcons`), so nothing blinks as the preview moves.
            Image(nsImage: AppIcons.icon(for: url)).resizable().frame(width: side, height: side)
        }
    }

    private var accessibilityApps: String {
        var seen = Set<String>()
        let names = content.tiles.map(\.bundleID).filter { seen.insert($0).inserted }.map(AppLabels.name)
        return "Saved windows: " + names.joined(separator: ", ")
    }
}
