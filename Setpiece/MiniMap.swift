import AppKit
import SwiftUI

// MARK: Geometry

/// Pure: where a display setup goes in a mini-map of a given size. Displays keep
/// their real sizes and positions relative to each other, scaled uniformly and
/// centred. Display space is the global CG/AX space (top-left origin, y down), and
/// so is map space, so no flipping is needed.
struct MiniMapLayout: Equatable, Sendable {
    /// The union of the displays' bounds, in display points.
    var world: CGRect
    /// Map points per display point.
    var scale: CGFloat
    /// Where `world`'s top-left corner lands in the map.
    var offset: CGPoint

    init(displays: [Display], size: CGSize, padding: CGFloat = 8) {
        let world = displays.map(\.bounds).reduce(CGRect.null) { $0.union($1) }
        let w = size.width - 2 * padding, h = size.height - 2 * padding
        guard !world.isNull, world.width > 0, world.height > 0, w > 0, h > 0 else {
            self.world = .zero
            scale = 0
            offset = .zero
            return
        }
        self.world = world
        scale = min(w / world.width, h / world.height)
        offset = CGPoint(x: (size.width - world.width * scale) / 2,
                         y: (size.height - world.height * scale) / 2)
    }

    var isEmpty: Bool { scale <= 0 }

    func toMap(_ p: CGPoint) -> CGPoint {
        CGPoint(x: offset.x + (p.x - world.minX) * scale, y: offset.y + (p.y - world.minY) * scale)
    }

    func toMap(_ r: CGRect) -> CGRect {
        CGRect(origin: toMap(r.origin), size: CGSize(width: r.width * scale, height: r.height * scale))
    }

    func toDisplay(_ p: CGPoint) -> CGPoint {
        guard scale > 0 else { return world.origin }
        return CGPoint(x: world.minX + (p.x - offset.x) / scale, y: world.minY + (p.y - offset.y) / scale)
    }

    /// A drag's translation in map points → display points.
    func toDisplay(_ d: CGSize) -> CGSize {
        guard scale > 0 else { return .zero }
        return CGSize(width: d.width / scale, height: d.height / scale)
    }

    func toDisplay(_ r: CGRect) -> CGRect {
        CGRect(origin: toDisplay(r.origin), size: CGSize(width: toDisplay(r.size).width, height: toDisplay(r.size).height))
    }

    /// A distance in map points (a snap threshold, say) → display points.
    func toDisplay(_ length: CGFloat) -> CGFloat { scale > 0 ? length / scale : 0 }
}

/// One rectangle in the mini-map: a saved window, or a slot of the arrangement.
struct MiniMapTile: Identifiable, Equatable, Sendable {
    /// Index into the layout's windows. A slot tile carries the window that would fill it.
    var id: Int
    var displayID: String
    /// Display points, global CG/AX space.
    var frame: CGRect
    var bundleID: String
    var title: String
    /// Arrangement slots: 1 is the main slot. nil for saved windows.
    var slot: Int? = nil
}

/// Pure: what the mini-map shows for a scene on a display setup.
enum MiniMapContent {
    /// The display a saved window restores onto: its own if attached, else the first,
    /// as restore does.
    static func display(for window: WindowSnapshot, in displays: [Display]) -> Display? {
        displays.first { $0.id == window.displayID } ?? displays.first
    }

    /// Saved windows at their saved frames.
    static func savedTiles(_ windows: [WindowSnapshot], displays: [Display]) -> [MiniMapTile] {
        windows.enumerated().compactMap { i, w in
            guard let d = display(for: w, in: displays) else { return nil }
            return MiniMapTile(id: i, displayID: d.id, frame: w.normalizedFrame.denormalized(in: d.visibleFrame),
                               bundleID: w.bundleID, title: w.title)
        }
    }

    /// The arrangement's slots, filled the way a restore would: windows on their saved
    /// display, left to right, with the front app's first window as the main one.
    /// Displays without an arrangement show their windows at saved frames.
    static func tiles(_ windows: [WindowSnapshot], frontmost: String?, displays: [Display],
                      arrangement: (String) -> Arrangement?) -> [MiniMapTile] {
        let saved = savedTiles(windows, displays: displays)
        let items = saved.map { ArrangeItem(id: $0.id, frame: $0.frame, display: $0.displayID) }
        let order = ArrangementOrder.savedOrder(windows)
        let frontApp = HidePolicy.appToActivate(frontmost: frontmost, windows: windows)
        let front = frontApp.flatMap { app in order.first { windows[$0].bundleID == app } }
        let plans = ArrangementPlanner.plan(items, displays: displays, arrangement: arrangement,
                                            previous: order, frontToBack: front.map { [$0] } ?? [])
        let arranged = Set(plans.map(\.displayID))
        var out = saved.filter { !arranged.contains($0.displayID) }
        for plan in plans {
            for (n, slot) in plan.slots.enumerated() {
                let w = windows[slot.id]
                out.append(MiniMapTile(id: slot.id, displayID: plan.displayID, frame: slot.frame,
                                       bundleID: w.bundleID, title: w.title, slot: n + 1))
            }
        }
        return out
    }

    /// With no layout saved for this display setup: one stand-in window per scene app,
    /// on the first display, so an arrangement still has something to preview.
    static func standIns(bundleIDs: [String], displays: [Display]) -> [WindowSnapshot] {
        guard let first = displays.first else { return [] }
        return bundleIDs.enumerated().map { i, id in
            WindowSnapshot(bundleID: id, title: "", documentURL: nil, displayID: first.id,
                           normalizedFrame: CGRect(x: 0.05 + 0.03 * Double(i), y: 0.05 + 0.03 * Double(i),
                                                   width: 0.6, height: 0.6),
                           appIndex: 0)
        }
    }
}

// MARK: View

/// App names and icons for the map's labels, looked up once each.
@MainActor
enum AppLabels {
    private static var names: [String: String] = [:]
    private static var icons: [String: NSImage] = [:]

    static func name(_ bundleID: String) -> String {
        if let n = names[bundleID] { return n }
        let n = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            .map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") }
            ?? bundleID
        names[bundleID] = n
        return n
    }

    static func icon(_ bundleID: String) -> NSImage? {
        if let i = icons[bundleID] { return i }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let i = NSWorkspace.shared.icon(forFile: url.path)
        icons[bundleID] = i
        return i
    }
}

/// The display setup to scale, with the scene's windows (or its arrangement's slots)
/// as labelled rectangles. Read-only unless `editing` is given; then saved windows
/// can be dragged and resized, and the selected one shows handles.
struct MiniMap: View {
    let displays: [Display]
    let tiles: [MiniMapTile]
    var editing: MiniMapEditing? = nil

    var body: some View {
        GeometryReader { geo in
            let map = MiniMapLayout(displays: displays, size: geo.size)
            ZStack(alignment: .topLeading) {
                ForEach(displays, id: \.id) { d in
                    let r = map.toMap(d.bounds)
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color.primary.opacity(0.08))
                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.primary.opacity(0.25)))
                        .overlay(alignment: .top) {
                            // The menu bar and Dock: the part of the display windows don't use.
                            Rectangle().fill(Color.primary.opacity(0.12))
                                .frame(height: max(0, map.toMap(d.visibleFrame).minY - r.minY))
                        }
                        .frame(width: r.width, height: r.height)
                        .offset(x: r.minX, y: r.minY)
                }
                ForEach(orderedTiles) { tile in
                    MiniMapTileView(tile: tile, map: map,
                                    display: displays.first { $0.id == tile.displayID },
                                    editing: editing)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .contentShape(Rectangle())
            .onTapGesture { editing?.select(nil) }
        }
    }

    /// The selected window on top.
    private var orderedTiles: [MiniMapTile] {
        guard let s = editing?.selected else { return tiles }
        return tiles.filter { $0.id != s } + tiles.filter { $0.id == s }
    }
}

/// What the map needs to edit saved windows.
struct MiniMapEditing {
    var selected: Int?
    var select: (Int?) -> Void
    /// A drag began on a window (with that handle).
    var begin: (Int, FrameEditor.Handle) -> Void
    /// The drag moved: total translation and snap threshold, both in display points.
    var change: (Int, CGSize, CGFloat) -> Void
    var end: (Int) -> Void
    /// Edges within this many map points of a guide snap to it.
    static let snapDistance: CGFloat = 6
}

private struct MiniMapTileView: View {
    let tile: MiniMapTile
    let map: MiniMapLayout
    let display: Display?
    let editing: MiniMapEditing?

    var body: some View {
        let r = map.toMap(tile.frame)
        let selected = editing?.selected == tile.id && tile.slot == nil
        let shape = RoundedRectangle(cornerRadius: 3)
        shape
            .fill(Color.accentColor.opacity(selected ? 0.35 : 0.18))
            .background(shape.fill(.background.opacity(0.85)))
            .overlay(shape.strokeBorder(Color.accentColor.opacity(selected ? 1 : 0.6), lineWidth: selected ? 2 : 1))
            .overlay { label(r.size) }
            .overlay { if selected { handles(r.size) } }
            .frame(width: max(r.width, 2), height: max(r.height, 2))
            .contentShape(Rectangle())
            .gesture(drag(.move))
            .onTapGesture { editing?.select(tile.id) }
            .offset(x: r.minX, y: r.minY)
            .help(AppLabels.name(tile.bundleID) + (tile.title.isEmpty ? "" : ": \(tile.title)")
                  + (tile.slot.map { $0 == 1 ? " (main slot)" : " (slot \($0))" } ?? ""))
    }

    @ViewBuilder private func label(_ size: CGSize) -> some View {
        let iconSize = min(28, size.width * 0.5, size.height * 0.5)
        VStack(spacing: 2) {
            if iconSize >= 8, let icon = AppLabels.icon(tile.bundleID) {
                Image(nsImage: icon).resizable().frame(width: iconSize, height: iconSize)
            }
            if size.height > 34, size.width > 40 {
                Text(tile.slot.map { "\($0). " } ?? "")
                    .font(.system(size: 10, weight: .semibold))
                + Text(AppLabels.name(tile.bundleID)).font(.system(size: 10, weight: .medium))
            }
            if size.height > 60, size.width > 60, !tile.title.isEmpty {
                Text(tile.title).font(.system(size: 9)).foregroundStyle(.secondary)
            }
        }
        .lineLimit(1)
        .padding(2)
        .allowsHitTesting(false)
    }

    /// Corner and edge handles of the selected window.
    private func handles(_ size: CGSize) -> some View {
        let k: CGFloat = 8
        return ZStack(alignment: .topLeading) {
            ForEach(FrameEditor.Handle.allCases.filter { $0 != .move }, id: \.self) { h in
                let (ux, uy) = h.anchor
                Rectangle()
                    .fill(Color.accentColor)
                    .frame(width: k, height: k)
                    .contentShape(Rectangle().inset(by: -3))
                    .offset(x: ux * size.width - k / 2, y: uy * size.height - k / 2)
                    .gesture(drag(h))
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    private func drag(_ handle: FrameEditor.Handle) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { value in
                guard let editing, tile.slot == nil else { return }
                if !dragging {
                    dragging = true
                    editing.select(tile.id)
                    editing.begin(tile.id, handle)
                }
                // Snaps within 6 map points; ⌥ while dragging places freely.
                let threshold = NSEvent.modifierFlags.contains(.option) ? 0 : map.toDisplay(MiniMapEditing.snapDistance)
                editing.change(tile.id, map.toDisplay(value.translation), threshold)
            }
            .onEnded { _ in
                guard let editing, tile.slot == nil else { return }
                dragging = false
                editing.end(tile.id)
            }
    }

    @State private var dragging = false
}
