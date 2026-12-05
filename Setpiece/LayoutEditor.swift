import AppKit
import SwiftUI

// MARK: Dragging and resizing

/// Pure: moving or resizing a window rectangle in display points, snapping its
/// edges to the visible frame's edges and halves, and keeping it on the display.
enum FrameEditor {
    enum Handle: CaseIterable, Hashable, Sendable {
        case move, top, bottom, left, right, topLeft, topRight, bottomLeft, bottomRight

        var movesMinX: Bool { [.left, .topLeft, .bottomLeft].contains(self) }
        var movesMaxX: Bool { [.right, .topRight, .bottomRight].contains(self) }
        var movesMinY: Bool { [.top, .topLeft, .topRight].contains(self) }
        var movesMaxY: Bool { [.bottom, .bottomLeft, .bottomRight].contains(self) }

        /// Where the handle sits on the rectangle, as fractions of its width and height.
        var anchor: (CGFloat, CGFloat) {
            (movesMinX ? 0 : movesMaxX ? 1 : 0.5, movesMinY ? 0 : movesMaxY ? 1 : 0.5)
        }
    }

    /// Windows never get smaller than this by resizing.
    static let minimumSize = CGSize(width: 120, height: 80)

    /// The lines edges snap to: the visible frame's edges and its middle.
    static func guides(_ visible: CGRect) -> (x: [CGFloat], y: [CGFloat]) {
        ([visible.minX, visible.midX, visible.maxX], [visible.minY, visible.midY, visible.maxY])
    }

    /// The guide closest to `value`, if one is within `threshold`.
    static func snap(_ value: CGFloat, to guides: [CGFloat], threshold: CGFloat) -> CGFloat? {
        guard threshold > 0 else { return nil }
        return guides.filter { abs($0 - value) <= threshold }.min { abs($0 - value) < abs($1 - value) }
    }

    /// `rect` made to fit `visible`: no bigger than it, and moved inside it.
    static func clamp(_ rect: CGRect, in visible: CGRect) -> CGRect {
        let w = min(rect.width, visible.width), h = min(rect.height, visible.height)
        return CGRect(x: min(max(rect.minX, visible.minX), visible.maxX - w),
                      y: min(max(rect.minY, visible.minY), visible.maxY - h), width: w, height: h)
    }

    /// The window `start` after dragging `handle` by `delta` (display points). A move
    /// snaps the nearest of its left edge, right edge or centre (likewise top, bottom,
    /// middle) to a guide; a resize snaps only the edges it moves. Whole points.
    static func drag(_ start: CGRect, handle: Handle, by delta: CGSize, in visible: CGRect,
                     threshold: CGFloat, minimum: CGSize = minimumSize) -> CGRect {
        guard visible.width > 0, visible.height > 0 else { return start }
        let s = clamp(start, in: visible)
        let (gx, gy) = guides(visible)
        if handle == .move {
            var r = s.offsetBy(dx: delta.width, dy: delta.height)
            r.origin.x += shift(edges: [r.minX, r.maxX], centre: r.midX, guides: gx, centreGuide: visible.midX, threshold: threshold)
            r.origin.y += shift(edges: [r.minY, r.maxY], centre: r.midY, guides: gy, centreGuide: visible.midY, threshold: threshold)
            r = clamp(r, in: visible)
            return CGRect(x: r.minX.rounded(), y: r.minY.rounded(), width: r.width.rounded(), height: r.height.rounded())
        }
        let minW = min(minimum.width, visible.width), minH = min(minimum.height, visible.height)
        func edge(_ v: CGFloat, _ g: [CGFloat], lo: CGFloat, hi: CGFloat) -> CGFloat {
            let snapped = snap(v, to: g, threshold: threshold) ?? v
            return min(max(snapped, lo), max(lo, hi)).rounded()
        }
        var minX = s.minX, maxX = s.maxX, minY = s.minY, maxY = s.maxY
        if handle.movesMinX { minX = edge(s.minX + delta.width, gx, lo: visible.minX, hi: maxX - minW) }
        if handle.movesMaxX { maxX = edge(s.maxX + delta.width, gx, lo: minX + minW, hi: visible.maxX) }
        if handle.movesMinY { minY = edge(s.minY + delta.height, gy, lo: visible.minY, hi: maxY - minH) }
        if handle.movesMaxY { maxY = edge(s.maxY + delta.height, gy, lo: minY + minH, hi: visible.maxY) }
        return CGRect(x: minX.rounded(), y: minY.rounded(),
                      width: (maxX - minX).rounded(), height: (maxY - minY).rounded())
    }

    /// The smallest shift that puts an edge (or the centre) on a guide within `threshold`; 0 if none.
    private static func shift(edges: [CGFloat], centre: CGFloat, guides: [CGFloat], centreGuide: CGFloat,
                              threshold: CGFloat) -> CGFloat {
        let candidates = edges.compactMap { e in snap(e, to: guides, threshold: threshold).map { $0 - e } }
            + [snap(centre, to: [centreGuide], threshold: threshold).map { $0 - centre }].compactMap { $0 }
        return candidates.min { abs($0) < abs($1) } ?? 0
    }
}

// MARK: The draft

/// Pure: what the Adjust Layout window is editing for one scene on one display setup.
/// Nothing reaches the store until `applied(to:)`'s result is saved.
struct LayoutDraft: Equatable {
    /// The display setup being edited (`DisplaySetup.key`) and its displays.
    var displayKey: String
    var displays: [Display]
    /// nil: saved frames.
    var style: Arrangement.Style?
    var mainRatio: Double
    var gap: Double
    /// The setup's saved windows, edited in place.
    var windows: [WindowSnapshot]
    /// The layout as it was when the draft was made; nil when none was saved for this setup.
    let original: Layout?
    let originalArrangement: Arrangement?
    let bundleIDs: [String]

    init(scene: SavedScene, displays: [Display]) {
        self.displays = displays
        displayKey = DisplaySetup.key(displays)
        style = scene.arrangement?.style
        mainRatio = scene.arrangement?.mainRatio ?? Arrangement.defaultRatio
        gap = scene.arrangement?.gap ?? Arrangement.defaultGap
        original = scene.layouts[displayKey]
        originalArrangement = scene.arrangement
        windows = original?.windows ?? []
        bundleIDs = scene.bundleIDs
    }

    var hasLayout: Bool { original != nil && !windows.isEmpty }

    var arrangement: Arrangement? {
        style.map { Arrangement(style: $0, mainRatio: mainRatio, gap: gap).clamped }
    }

    var framesEdited: Bool { windows != (original?.windows ?? []) }

    var isChanged: Bool { arrangement != originalArrangement || framesEdited }

    /// The mini-map's rectangles: saved windows, or the arrangement's slots (filled
    /// with stand-ins, one per app, when this setup has no saved layout).
    var tiles: [MiniMapTile] {
        guard let arrangement else { return MiniMapContent.savedTiles(windows, displays: displays) }
        let shown = hasLayout ? windows : MiniMapContent.standIns(bundleIDs: bundleIDs, displays: displays)
        var scene = SavedScene(name: "", bundleIDs: bundleIDs)
        scene.arrangement = arrangement
        return MiniMapContent.tiles(shown, frontmost: original?.frontmostBundleID, displays: displays,
                                    arrangement: { scene.arrangement(forDisplay: $0) })
    }

    /// The visible frame a saved window is placed in.
    func visibleFrame(of index: Int) -> CGRect? {
        guard windows.indices.contains(index) else { return nil }
        return MiniMapContent.display(for: windows[index], in: displays)?.visibleFrame
    }

    /// A saved window's frame in display points.
    func frame(of index: Int) -> CGRect? {
        visibleFrame(of: index).map { windows[index].normalizedFrame.denormalized(in: $0) }
    }

    /// Drags saved window `index` from `start` (its frame when the drag began).
    mutating func drag(_ index: Int, from start: CGRect, handle: FrameEditor.Handle, by delta: CGSize,
                       threshold: CGFloat) {
        guard let visible = visibleFrame(of: index) else { return }
        let frame = FrameEditor.drag(start, handle: handle, by: delta, in: visible, threshold: threshold)
        windows[index].normalizedFrame = frame.normalized(in: visible)
        // Where you put it is yours now, even under the scene bar.
        windows[index].startingDesk = nil
    }

    /// `scene` (as the store has it now) with this draft's changes: the arrangement,
    /// and, only if frames were edited, this setup's windows. Other display setups'
    /// layouts and everything else on the scene are left as they are.
    func applied(to scene: SavedScene) -> SavedScene {
        var s = scene
        s.arrangement = arrangement
        if framesEdited, var layout = s.layouts[displayKey] ?? original {
            layout.windows = windows
            s.layouts[displayKey] = layout
        }
        return s
    }
}

// MARK: The window

/// The Adjust Layout window: one at a time. Setpiece comes forward while it's
/// open, as with the note editor. Closing it, or Cancel, discards the draft.
@MainActor
final class LayoutEditorController: NSObject, NSWindowDelegate {
    private var window: NSWindow?

    func open(_ scene: SavedScene, model: AppModel) {
        close()
        let editor = LayoutEditorModel(scene: scene, displays: DisplaySetup.current(), app: model)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 540),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "Adjust Layout: \(scene.name)"
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 520, height: 420)
        window.delegate = self
        editor.close = { [weak self] in self?.close() }
        window.contentView = NSHostingView(rootView: LayoutEditorView(editor: editor))
        window.setContentSize(NSSize(width: 680, height: 540))
        window.center()
        self.window = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func close() {
        let w = window
        window = nil
        w?.delegate = nil
        w?.close()
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
    }
}

@MainActor
@Observable
final class LayoutEditorModel {
    let sceneID: SavedScene.ID
    private(set) var sceneName: String
    var draft: LayoutDraft
    var selected: Int?
    /// The scene as last saved: what Revert goes back to.
    private var saved: SavedScene
    @ObservationIgnored private var dragStart: (index: Int, handle: FrameEditor.Handle, frame: CGRect)?
    @ObservationIgnored private let app: AppModel
    @ObservationIgnored var close: () -> Void = {}

    init(scene: SavedScene, displays: [Display], app: AppModel) {
        sceneID = scene.id
        sceneName = scene.name
        saved = scene
        draft = LayoutDraft(scene: scene, displays: displays)
        self.app = app
    }

    /// Apply Now only moves windows of the scene that's active.
    var isActiveScene: Bool { app.activeSceneID == sceneID && app.trusted }

    var editing: MiniMapEditing? {
        guard draft.style == nil, draft.hasLayout else { return nil }
        return MiniMapEditing(
            selected: selected,
            select: { [weak self] in self?.selected = $0 },
            begin: { [weak self] i, h in
                guard let self, let f = self.draft.frame(of: i) else { return }
                self.dragStart = (i, h, f)
            },
            change: { [weak self] i, delta, threshold in
                guard let self, let start = self.dragStart, start.index == i else { return }
                self.draft.drag(i, from: start.frame, handle: start.handle, by: delta, threshold: threshold)
            },
            end: { [weak self] _ in self?.dragStart = nil })
    }

    func revert() {
        draft = LayoutDraft(scene: saved, displays: draft.displays)
        selected = nil
    }

    /// Writes the draft into the scene. Never moves a window.
    @discardableResult
    func save() -> Bool {
        guard let updated = app.saveLayoutEdit(draft, for: sceneID) else { return false }
        saved = updated
        sceneName = updated.name
        draft = LayoutDraft(scene: updated, displays: draft.displays)
        return true
    }

    /// Saves, then lays the active scene's windows out to match.
    func applyNow() {
        guard save() else { return }
        app.applyLayoutNow(sceneID)
    }
}

struct LayoutEditorView: View {
    @Bindable var editor: LayoutEditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Picker("Arrangement", selection: $editor.draft.style) {
                    Text("None (Saved Frames)").tag(Arrangement.Style?.none)
                    Divider()
                    ForEach(Arrangement.Style.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
                }
                .pickerStyle(.menu)
                .frame(maxWidth: 300)
                Spacer()
                Text(setupSummary).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if let style = editor.draft.style {
                HStack(spacing: 10) {
                    Text(style == .center ? "Centre width" : "Main width")
                    Slider(value: $editor.draft.mainRatio, in: Arrangement.ratioRange, step: 0.05)
                        .disabled(!style.promotesFront)
                    Text("\(Int((editor.draft.mainRatio * 100).rounded()))%").monospacedDigit().frame(width: 40, alignment: .trailing)
                    Text("Gap")
                    Slider(value: $editor.draft.gap, in: Arrangement.gapRange, step: 1)
                    Text("\(Int(editor.draft.gap)) pt").monospacedDigit().frame(width: 44, alignment: .trailing)
                }
                .font(.system(size: 12))
            }
            MiniMap(displays: editor.draft.displays, tiles: editor.draft.tiles, editing: editor.editing)
                .frame(minHeight: 240)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
                .animation(.snappy(duration: 0.2), value: editor.draft.style)
            Text(hint).font(.system(size: 11)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Revert") { editor.revert() }
                    .disabled(!editor.draft.isChanged)
                    .help("Back to the scene as last saved")
                Spacer()
                Button("Apply Now") { editor.applyNow() }
                    .disabled(!editor.isActiveScene)
                    .help(editor.isActiveScene
                          ? (editor.draft.style == nil
                             ? "Save, then restore the scene so its windows move to these frames"
                             : "Save, then arrange the scene's open windows like this")
                          : "Only for the active scene: switch to it first")
                Button("Cancel") { editor.close() }.keyboardShortcut(.cancelAction)
                Button("Save") { if editor.save() { editor.close() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!editor.draft.isChanged)
            }
        }
        .padding(16)
        .frame(minWidth: 520, maxWidth: .infinity, minHeight: 420, maxHeight: .infinity)
    }

    private var setupSummary: String {
        let n = editor.draft.displays.count
        return n == 1 ? "This display" : "These \(n) displays"
    }

    private var hint: String {
        let d = editor.draft
        if d.style != nil {
            return (d.hasLayout ? "How a restore arranges the saved windows" : "No layout saved for these displays: one window per app stands in")
                + ". Slot 1 is the main window. Saving doesn't move any window; Apply Now does, on the active scene."
        }
        guard d.hasLayout else {
            return "No layout saved for these displays yet: switch to the scene, arrange its windows and use Save Current Layout."
        }
        if let i = editor.selected, let f = d.frame(of: i), d.windows.indices.contains(i) {
            return "\(AppLabels.name(d.windows[i].bundleID)): \(Int(f.width)) × \(Int(f.height)) pt at \(Int(f.minX)), \(Int(f.minY)). "
                + "Drag to move, drag a handle to resize; edges snap to the display's edges and middle (hold ⌥ to place freely)."
        }
        return "Click a window to select it, drag to move it, drag its handles to resize. Edges snap to the display's edges and middle; hold ⌥ to place freely. Saving doesn't move any window."
    }
}
