import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// URLs collected from a drop's item providers, which call back on their own queues.
private final class DroppedURLs: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []
    func append(_ url: URL) { lock.withLock { urls.append(url) } }
    var all: [URL] { lock.withLock { urls } }
}

/// Setpiece's own dock: scene tabs on the left, the active scene's apps
/// in the middle, and + to save a new scene. macOS has no API for putting
/// anything inside the system Dock, so this is a borderless panel of our own.
/// It sits just above the system Dock, or at the bottom edge when the Dock
/// auto-hides, on the display chosen in Settings (`SceneBarDisplay`).
@MainActor
final class SceneBarPanel: NSPanel {
    private let model: AppModel
    /// The scene whose apps the bar showed last time it was placed: a different one
    /// means the row was swapped, which isn't animated.
    private var shownSceneID: SavedScene.ID?
    /// Shrinks the window to the bar once a resize animation has played out.
    private var settle: Task<Void, Never>?
    /// The display the bar was last placed on (`SceneBarScreen.Candidate.id`).
    private var shownScreenID: String?
    /// With "the display with the pointer": checks once a second which display the
    /// pointer is on. Only exists in that mode.
    private var pointerTimer: Timer?
    /// The one-time offer to hide the Dock automatically.
    private let dockOffer = DockOfferController()
    /// The mini-map shown above a hovered scene tab (`SceneBarPreview.swift`).
    private let preview: SceneBarPreviewController
    /// The second look after a Space change (see `init`).
    private var spaceRecheck: Task<Void, Never>?

    init(model: AppModel) {
        self.model = model
        preview = SceneBarPreviewController(model: model)
        super.init(contentRect: .zero,
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        // Above the Dock, so the Dock's reveal animation never covers it.
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 1)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        // Pinned to the bottom centre, so while the window is held wider or taller than
        // the bar during an animation (see `reposition`), the bar stays where it sits.
        let host = NSHostingView(rootView: SceneBar(model: model)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .environment(\.sceneBarPreview, preview))
        host.sizingOptions = [.intrinsicContentSize]
        contentView = host
        PanelStyle.adopt(self)
        preview.bar = self

        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reposition() }
        }
        // Following the pointer: switching Spaces or apps is when it most often has
        // moved to another display, so look then too, not only on the timer.
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didActivateApplicationNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.followPointer() }
            }
        }
        // Entering or leaving a full-screen app switches Space: hide or bring back the bar.
        // Look again once the switch has settled, in case its windows were still moving.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.reposition()
                self.spaceRecheck?.cancel()
                self.spaceRecheck = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(600))
                    guard !Task.isCancelled else { return }
                    self?.reposition()
                }
            }
        }
        track()
        // App badges: the Dock doesn't announce changes, so read it while the bar shows.
        model.refreshBadges()
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isVisible else { return }
                self.model.refreshBadges()
            }
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        badgeTimer = timer
    }

    /// Lives as long as the panel (the app's lifetime); it holds the panel weakly.
    private var badgeTimer: Timer?

    // Clicking the bar must not pull focus away from the app the user is in.
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Re-place the bar whenever anything that changes its size or visibility changes.
    private func track() {
        withObservationTracking {
            reposition()
        } onChange: { [weak self] in
            // Let SwiftUI lay out the new content before measuring it.
            Task { @MainActor in self?.track() }
        }
    }

    func reposition() {
        // The active scene's running apps set the width.
        _ = model.activeSceneID
        _ = model.runningBundleIDs
        let choice = AppSettings.shared.sceneBarDisplay
        watchPointer(choice == .pointer)
        // Out of the way of a full-screen app on its display, as the Dock is.
        guard model.trusted, !model.store.scenes.isEmpty, let host = contentView,
              let placed = SceneBarScreen.current(choice),
              !FullScreenWindows.cover(placed.screen) else {
            orderOut(nil)
            dockOffer.barHidden()
            preview.barChanged(sceneChanged: false, visible: false)
            return
        }
        shownScreenID = placed.id
        let screen = placed.screen
        host.layoutSubtreeIfNeeded()
        let target = SceneBarMotion.barFrame(size: host.fittingSize, screen: screen.frame,
                                             visible: screen.visibleFrame)
        // The bar's content springs to its new size in SwiftUI. The window is clear
        // around the bar, so rather than racing that spring with a window animation,
        // hold the window big enough for both the old and the new bar until it settles.
        let sceneID = SceneBar.activeScene(in: model)?.id
        let sceneChanged = sceneID != shownSceneID
        let animates = SceneBarMotion.animatesResize(
            wasShowing: isVisible, sceneChanged: sceneID != shownSceneID,
            reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        shownSceneID = sceneID
        settle?.cancel()
        settle = nil
        let held = animates ? SceneBarMotion.heldFrame(current: frame, target: target) : target
        setFrame(held, display: true)
        if held != target {
            settle = Task { @MainActor [weak self] in
                try? await Task.sleep(for: SceneBarMotion.settleTime)
                guard !Task.isCancelled, let self else { return }
                setFrame(target, display: true)
                invalidateShadow()
            }
        }
        orderFrontRegardless()
        dockOffer.barPlaced(on: screen, barFrame: target)
        preview.barChanged(sceneChanged: sceneChanged, visible: true)
    }

    /// Starts or stops the once-a-second pointer check.
    private func watchPointer(_ on: Bool) {
        guard on != (pointerTimer != nil) else { return }
        pointerTimer?.invalidate()
        pointerTimer = nil
        guard on else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.followPointer() }
        }
        timer.tolerance = 0.3
        RunLoop.main.add(timer, forMode: .common)
        pointerTimer = timer
    }

    /// Moves the bar if the pointer is now on another display; otherwise does nothing.
    private func followPointer() {
        guard isVisible, AppSettings.shared.sceneBarDisplay == .pointer,
              SceneBarScreen.current(.pointer)?.id != shownScreenID else { return }
        reposition()
    }
}

struct SceneBar: View {
    let model: AppModel
    /// Apps shown as icons; the rest go in the "more" menu.
    static let maxApps = 8

    /// The last restored scene; until one is restored (or if it was deleted),
    /// the first scene, so the bar never opens without an active tab.
    private var activeScene: SavedScene? { Self.activeScene(in: model) }

    static func activeScene(in model: AppModel) -> SavedScene? {
        model.store.scenes.first { $0.id == model.activeSceneID } ?? model.store.scenes.first
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.sceneBarPreview) private var preview
    @State private var dropTargeted = false
    /// The + button's AppKit view, which its menu pops up from.
    @State private var addAnchor = MenuAnchorBox()

    /// The thin line between the tabs and the apps, and between the apps and the pins.
    private var divider: some View {
        Rectangle()
            .fill(.primary.opacity(0.15))
            .frame(width: 1, height: 34)
    }

    /// The URLs in a drop (a folder from Finder, a link from a browser), handed over
    /// on the main actor once they've all loaded.
    private static func loadURLs(_ providers: [NSItemProvider], done: @escaping @MainActor ([URL]) -> Void) {
        let group = DispatchGroup()
        let found = DroppedURLs()
        for provider in providers where provider.canLoadObject(ofClass: NSURL.self) {
            group.enter()
            _ = provider.loadObject(ofClass: NSURL.self) { object, _ in
                // Finder can hand over a file reference URL (file:///.file/id=…): use its path.
                if let url = object as? NSURL { found.append((url.filePathURL ?? url as URL)) }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            let urls = found.all
            MainActor.assumeIsolated { done(urls) }
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                ForEach(Array(model.store.scenes.enumerated()), id: \.element.id) { index, scene in
                    SceneTab(scene: scene,
                             isActive: scene.id == activeScene?.id,
                             shortcut: model.shortcutLabel(.scene(scene.id))) {
                        model.restore(scene)
                    } delete: {
                        model.confirmDeleteScene(scene)
                    }
                }
            }
            // Sliding from tab to tab crosses the space between them: the preview stays up.
            .contentShape(Rectangle())
            .onHover { preview?.tabs(hovering: $0) }
            // Open apps get icons, then the scene's sites and folders behind a divider.
            // Apps past their cap, quit apps and pins past theirs go in the +N menu at
            // the end, where they can still be opened and removed from the scene.
            if let scene = activeScene, case let row = appRow(for: scene),
               !row.icons.isEmpty || !row.pins.isEmpty || row.hasMore {
                divider
                HStack(spacing: 8) {
                    ForEach(row.icons) { $0.transition(SceneBarMotion.tileTransition(reduceMotion: reduceMotion)) }
                    if !row.icons.isEmpty && !row.pins.isEmpty {
                        divider.transition(SceneBarMotion.tileTransition(reduceMotion: reduceMotion))
                    }
                    ForEach(row.pins) { $0.transition(SceneBarMotion.tileTransition(reduceMotion: reduceMotion)) }
                    if row.hasMore {
                        MoreApps(more: row.more, quit: row.quit, pins: row.morePins, sceneName: scene.name,
                                 missing: row.missing) { [model] id in model.removeApp(id, from: scene.id) }
                            .transition(SceneBarMotion.tileTransition(reduceMotion: reduceMotion))
                    }
                }
            }
            // Add App, Site or Folder to the active scene, with New Scene at the bottom:
            // an AppKit menu popped up from the button (see `SceneBarAddMenuPopup`).
            Button {
                guard let view = addAnchor.view else { return }
                SceneBarAddMenuPopup.show(from: view, model: model, scene: activeScene)
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(.primary.opacity(0.07)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .background(MenuAnchor(box: addAnchor))
            .help(SceneBarAddMenu.help(sceneName: activeScene?.name))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous)
            .strokeBorder(.white.opacity(0.18)))
        // Dropping a folder or a web address pins it to the active scene.
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
            }
        }
        .onDrop(of: [.fileURL, .url], isTargeted: $dropTargeted) { providers in
            Self.loadURLs(providers) { [model] urls in model.addDropped(urls) }
            return true
        }
        .fixedSize()
        // Like the Dock: an app that joins grows in while its neighbours slide apart,
        // one that leaves shrinks and fades while they close up, and the bar's edge
        // follows. Switching scenes swaps the row at once (the inner modifier wins
        // when both values change), so a whole row of icons never pops in together.
        .animation(nil, value: activeScene?.id)
        .animation(SceneBarMotion.animation(reduceMotion: reduceMotion), value: shownApps)
    }

    /// The icons, the pins, then the +N button if it shows: what the row animates on.
    private var shownApps: [String] {
        guard let scene = activeScene else { return [] }
        let row = appRow(for: scene)
        return row.icons.map(\.id) + row.pins.map(\.id) + (row.hasMore ? ["+N"] : [])
    }

    private struct TileRow {
        var icons: [AppTile]
        var more: [AppTile]
        var quit: [AppTile]
        var pins: [PinTile]
        var morePins: [PinTile]
        /// Quit apps that aren't installed any more: no icon, but still removable.
        var missing: [SceneBarApps.MissingEntry] = []
        var hasMore: Bool { !more.isEmpty || !quit.isEmpty || !morePins.isEmpty || !missing.isEmpty }
    }

    /// The scene's apps, sites and folders as tiles, split as `SceneBarApps.row` says:
    /// each with its Remove from Scene item (right-click, or the +N menu's submenu).
    private func appRow(for scene: SavedScene) -> TileRow {
        let row = SceneBarApps.row(in: scene, running: model.runningBundleIDs,
                                   launchDates: model.appLaunchDates,
                                   isInstalled: { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil },
                                   maxIcons: Self.maxApps)
        let badges = model.appBadges
        let tile = { (id: String) -> AppTile? in
            AppTile(id, badge: badges[id].map(DockBadges.displayText),
                    removal: RemoveApp.barMenuItem(for: id, in: scene)) { [model] in
                model.removeApp(id, from: scene.id)
            }
        }
        let pin = { (url: URL) -> PinTile in
            PinTile(url: url, sceneName: scene.name,
                    missing: ScenePins.isMissing(url) { FileManager.default.fileExists(atPath: $0) },
                    open: { [model] in model.openPin(url, in: scene) },
                    remove: { [model] in model.removePin(url, from: scene.id) })
        }
        return TileRow(icons: row.icons.compactMap(tile), more: row.more.compactMap(tile),
                       quit: row.quit.compactMap(tile), pins: row.pins.map(pin), morePins: row.morePins.map(pin),
                       missing: row.missing.map { SceneBarApps.missingEntry($0, name: model.appName(for: $0)) })
    }
}

/// The active scene is a filled pill with its icon and name; the others are
/// round icon buttons.
private struct SceneTab: View {
    let scene: SavedScene
    let isActive: Bool
    let shortcut: String?
    let action: () -> Void
    /// Right-click › Delete <scene>…: asks, then deletes the scene.
    let delete: () -> Void
    @State private var hovering = false
    /// The tab in the bar's `.global` space, for placing the preview over it.
    @State private var frame: CGRect = .zero
    @Environment(\.sceneBarPreview) private var preview

    var body: some View {
        Button {
            preview?.dismiss()
            action()
        } label: {
            HStack(spacing: 7) {
                icon
                if isActive {
                    Text(scene.name)
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                }
            }
            .foregroundStyle(foreground)
            .padding(.horizontal, isActive ? 16 : 0)
            .frame(minWidth: 40, minHeight: 40)
            .background {
                Capsule().fill(fill)
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        // Hovering shows the scene's mini-map, name and note above the bar (which
        // replaces the tooltip, so there aren't two popups).
        .onHover { inside in
            hovering = inside
            preview?.tab(scene.id, shortcut: shortcut, frame: frame, hovering: inside)
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { new in
            frame = new
            preview?.tabMoved(scene.id, frame: new)
        }
        .accessibilityHint(scene.note.map { "Note: \($0.text)" } ?? "")
        .contextMenu {
            Button(deletion.title, role: .destructive, action: delete)
                .disabled(!deletion.isEnabled)
            if let note = deletion.note { Text(note) }
        }
        .animation(.snappy(duration: 0.2), value: isActive)
    }

    /// Untinted: white on the accent colour when active, else grey. A scene with a colour
    /// is filled with it when active and wears it on a light tint of it when not.
    private var foreground: AnyShapeStyle {
        if let color = scene.color { return AnyShapeStyle(isActive ? color.onFill : color.color) }
        return isActive ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary)
    }

    private var fill: AnyShapeStyle {
        if let color = scene.color {
            return AnyShapeStyle(isActive ? color.color : color.color.opacity(hovering ? 0.28 : 0.16))
        }
        return isActive ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.primary.opacity(hovering ? 0.14 : 0.07))
    }

    /// The right-click Delete <scene>… item; `delete` asks before deleting.
    private var deletion: DeleteScene.MenuItem { DeleteScene.menuItem(for: scene) }

    private var icon: some View {
        SceneGlyph(scene: scene)
            .overlay(alignment: .topTrailing) {
                // A sleeping scene: its apps are quit until it's restored.
                if scene.sleep != nil {
                    Image(systemName: "moon.fill")
                        .font(.system(size: 7, weight: .bold))
                        .offset(x: 6, y: -5)
                }
            }
    }
}

/// One of the active scene's open apps: click to bring it forward, right-click
/// to take it out of the scene.
private struct AppTile: View, Identifiable {
    let id: String          // bundle ID
    let url: URL
    /// The app's Dock badge as the bar shows it ("3", "99+"), if it has one.
    let badge: String?
    /// The right-click Remove from Scene item, and what it does.
    let removal: RemoveApp.BarMenuItem
    let remove: () -> Void
    @State private var hovering = false

    init?(_ bundleID: String, badge: String?, removal: RemoveApp.BarMenuItem, remove: @escaping () -> Void) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        else { return nil }   // not installed on this Mac
        id = bundleID
        self.url = url
        self.badge = badge
        self.removal = removal
        self.remove = remove
    }

    var body: some View {
        Button(action: activateOrOpen) {
            VStack(spacing: 3) {
                Image(nsImage: AppIcons.icon(for: url))
                    .resizable()
                    .frame(width: 44, height: 44)
                    // The Dock's red count, at the icon's top right as the Dock draws it.
                    .overlay(alignment: .topTrailing) {
                        if let badge { BadgeView(text: badge).offset(x: 6, y: -3) }
                    }
                    .scaleEffect(hovering ? 1.08 : 1)
                // The bar shows only running apps, so every tile gets the dot.
                Circle()
                    .fill(.primary.opacity(0.55))
                    .frame(width: 4, height: 4)
            }
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.snappy(duration: 0.15), value: hovering)
        .help(badge.map { "\(name) (\($0))" } ?? name)
        .contextMenu {
            Button(removal.title, role: .destructive, action: remove)
                .disabled(!removal.isEnabled)
            if let note = removal.note { Text(note) }
        }
    }

    var name: String { url.deletingPathExtension().lastPathComponent }

    /// Bring the app forward if it's running, else open it.
    func activateOrOpen() {
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first {
            app.activate()
        } else {
            let url = url
            Task { _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: .init()) }
        }
    }
}

/// A site or folder pinned to the scene: click to open it (a site in the default
/// browser, a folder in Finder), right-click to take it out of the scene. A folder
/// that's no longer where it was shows dimmed; clicking it asks where it went.
private struct PinTile: View, Identifiable {
    let url: URL
    let sceneName: String
    let missing: Bool
    let open: () -> Void
    let remove: () -> Void
    @State private var hovering = false

    nonisolated var id: String { "pin:" + ScenePins.key(url) }
    var name: String { ScenePins.name(url) }
    private var isFolder: Bool { url.isFileURL }

    var body: some View {
        Button(action: open) {
            VStack(spacing: 3) {
                icon
                    .frame(width: 44, height: 44)
                    .opacity(missing ? 0.4 : 1)
                    .overlay(alignment: .bottomTrailing) {
                        if missing {
                            Image(systemName: "questionmark.circle.fill")
                                .font(.system(size: 14))
                                .foregroundStyle(.white, .orange)
                                .offset(x: 3, y: 3)
                        }
                    }
                    .scaleEffect(hovering ? 1.08 : 1)
                // A dot when the folder is open in Finder, as of the last time Finder's
                // windows were read (a switch, or opening a pin); never polled
                // (`OpenFinderFolders`). The clear space keeps pins lined up with the app icons.
                Circle()
                    .fill(isFolder && !missing && OpenFinderFolders.shared.isOpen(url) ? Color.primary.opacity(0.55) : .clear)
                    .frame(width: 4, height: 4)
            }
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.snappy(duration: 0.15), value: hovering)
        .help(ScenePins.help(url, missing: missing))
        .contextMenu {
            Button("Remove from \(sceneName)", role: .destructive, action: remove)
        }
        .accessibilityLabel(missing ? "\(name), missing" : name)
    }

    @ViewBuilder private var icon: some View {
        if isFolder {
            Image(nsImage: Self.folderIcon(url, missing: missing)).resizable()
        } else {
            SiteIcon(url: url)
        }
    }

    /// The folder's own Finder icon; a generic folder once it's gone. Both are the
    /// same image on every render (see `AppIcons`), so hovering doesn't blink them.
    static func folderIcon(_ url: URL, missing: Bool) -> NSImage {
        missing ? genericFolderIcon
            : AppIcons.icon(for: URL(fileURLWithPath: ScenePins.path(of: url)))
    }
    @MainActor private static let genericFolderIcon = NSWorkspace.shared.icon(for: .folder)

    /// A small icon for menus: the folder's icon, or the default browser's for a site.
    var menuIcon: NSImage {
        let image = (isFolder ? Self.folderIcon(url, missing: missing) : SiteIcon.browserIcon()).copy() as! NSImage
        image.size = NSSize(width: 16, height: 16)
        return image
    }
}

/// A site's icon, drawn here with nothing fetched: no favicon is downloaded, since
/// that would contact the site from your Mac. A rounded tile in a colour of the
/// site's own (the same every launch) with its domain's initial, and the default
/// browser's icon in the corner, since that's where it opens.
private struct SiteIcon: View {
    let url: URL

    var body: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color(hue: ScenePins.hue(url), saturation: 0.55, brightness: 0.8).gradient)
            .padding(3)
            .overlay {
                Text(ScenePins.initial(url))
                    .font(.system(size: 20, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .offset(x: -3, y: -3)
            }
            .overlay(alignment: .bottomTrailing) {
                Image(nsImage: Self.browserIcon())
                    .resizable()
                    .frame(width: 20, height: 20)
                    .shadow(radius: 1)
            }
    }

    /// The default browser's icon (from Launch Services, on this Mac), else a globe.
    /// Looked up once: a new default browser shows after Setpiece restarts.
    @MainActor static func browserIcon() -> NSImage { cachedBrowserIcon }
    @MainActor private static let cachedBrowserIcon: NSImage = lookUpBrowserIcon()

    @MainActor private static func lookUpBrowserIcon() -> NSImage {
        if let probe = URL(string: "https://example.com"),
           let app = NSWorkspace.shared.urlForApplication(toOpen: probe) {
            return NSWorkspace.shared.icon(forFile: app.path)
        }
        return NSImage(systemSymbolName: "globe", accessibilityDescription: "Website") ?? NSImage()
    }
}

/// A red Dock-style badge: a circle for one character, a capsule for more.
private struct BadgeView: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(.white)
            .lineLimit(1)
            .padding(.horizontal, 5)
            .frame(minWidth: 18, minHeight: 18)
            .background(Capsule().fill(.red))
            .fixedSize()
            .accessibilityLabel("\(text) notifications")
    }
}

/// A round "+N" button listing the open apps past the cap and the scene's quit apps.
private struct MoreApps: View {
    /// Open apps past the icons.
    let more: [AppTile]
    /// The scene's apps that aren't running.
    let quit: [AppTile]
    /// Sites and folders past their cap.
    var pins: [PinTile] = []
    let sceneName: String
    /// The scene's quit apps that aren't installed any more, and how to remove one.
    var missing: [SceneBarApps.MissingEntry] = []
    var removeMissing: (String) -> Void = { _ in }
    @State private var hovering = false

    private var count: Int { more.count + quit.count + missing.count + pins.count }

    var body: some View {
        Menu {
            ForEach(more) { app in item(app) }
            if !quit.isEmpty || !missing.isEmpty {
                Section("Not Running") {
                    // Clicking opens the app, as clicking a dock icon would.
                    ForEach(quit) { app in item(app) }
                    // Nothing to open: the app's own item offers to remove it.
                    ForEach(missing) { app in
                        Menu {
                            Button("Remove from \(sceneName)", role: .destructive) { removeMissing(app.bundleID) }
                            Text(app.note)
                        } label: {
                            Label { Text(app.title) } icon: { Image(nsImage: Self.genericAppIcon) }
                        }
                    }
                }
            }
            if !pins.isEmpty {
                Section("Sites and Folders") {
                    ForEach(pins) { pin in
                        Button(action: pin.open) {
                            Label { Text(pin.missing ? "\(pin.name) (missing)" : pin.name) }
                                icon: { Image(nsImage: pin.menuIcon) }
                        }
                    }
                }
            }
            // These have no icon to right-click, so their Remove from Scene is here.
            Divider()
            Menu("Remove from \(sceneName)") {
                ForEach(more + quit) { app in
                    Button(app.name, action: app.remove).disabled(!app.removal.isEnabled)
                }
                ForEach(missing) { app in Button(app.title) { removeMissing(app.bundleID) } }
                if !(more + quit).isEmpty || !missing.isEmpty, !pins.isEmpty { Divider() }
                ForEach(pins) { pin in Button(pin.name, action: pin.remove) }
            }
        } label: {
            Text("+\(count)")
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundStyle(.secondary)
                .frame(width: 44, height: 44)
                .background(Circle().fill(.primary.opacity(hovering ? 0.14 : 0.07)))
                // An app in here has a badge: a dot says there's something to look at.
                .overlay(alignment: .topTrailing) {
                    if more.contains(where: { $0.badge != nil }) {
                        Circle().fill(.red).frame(width: 10, height: 10)
                            .overlay(Circle().strokeBorder(.white.opacity(0.9), lineWidth: 1.5))
                            .offset(x: 1, y: 1)
                    }
                }
                .contentShape(Circle())
        }
        // .button + .plain keeps our label as drawn; .borderlessButton drops its background.
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .padding(.bottom, 7)   // line up with the icons, which sit above a running dot
        .onHover { hovering = $0 }
        .help(SceneBarApps.moreHelp(more: more.count, quit: quit.count + missing.count, pins: pins.count))
    }

    private func item(_ app: AppTile) -> some View {
        Button(action: app.activateOrOpen) {
            // Menus can't draw a red badge, so the count follows the name: "Mail  3".
            Label { Text(app.badge.map { "\(app.name)  \($0)" } ?? app.name) }
                icon: { Image(nsImage: Self.menuIcon(app.url)) }
        }
    }

    /// Menus show images at their own size, so shrink the app icon to menu size.
    private static func menuIcon(_ url: URL) -> NSImage {
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icon.size = NSSize(width: 16, height: 16)
        return icon
    }

    /// For an app that isn't installed: the generic app icon at menu size.
    @MainActor private static let genericAppIcon: NSImage = SceneBarAddMenuPopup.icon(nil)
}

/// How the scene bar animates apps joining and leaving its row, and where its window goes.
enum SceneBarMotion {
    // Timings measured from a screen recording of the macOS Dock as an app quit: its
    // icons close the gap on an ease-in-out curve (barely moving in the first 100 ms,
    // easing into place) with no overshoot, settled after about 450 ms; the leaving
    // icon shrinks in place to a sliver as it fades, and is gone after about 330 ms,
    // before the gap has closed. The Dock's edges move with the icons and never jump.

    /// How long icons take to slide, and the bar's edges with them.
    static let duration = 0.45
    /// How long a leaving icon takes to shrink and fade: it's gone before the gap closes.
    static let leaveDuration = 0.33
    /// How small an icon gets as it leaves (and starts as it joins).
    static let smallScale = 0.1
    /// How long the window is held at its larger size: until the slide has finished.
    static let settleTime = Duration.milliseconds(Int((duration * 1000).rounded(.up)) + 50)

    /// The slide: the Dock's ease-in-out with no overshoot. With Reduce Motion
    /// nothing slides or scales: the row just changes.
    static func animation(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .easeInOut(duration: duration)
    }

    /// The leaving icon's own, quicker shrink and fade.
    static var leaveAnimation: Animation { .easeInOut(duration: leaveDuration) }

    /// An app tile, or the +N button, grows in from a sliver as it fades in, over the
    /// slide; one that leaves shrinks in place and fades on its quicker curve. With
    /// Reduce Motion none: a transition that carries its own animation would play anyway.
    static func tileTransition(reduceMotion: Bool) -> AnyTransition {
        guard !reduceMotion else { return .identity }
        let shrink = AnyTransition.scale(scale: smallScale).combined(with: .opacity)
        return .asymmetric(insertion: shrink, removal: shrink.animation(leaveAnimation))
    }

    /// The bar's window: centred on the screen, just above a Dock that's showing,
    /// else near the bottom edge.
    static func barFrame(size: CGSize, screen: CGRect, visible: CGRect) -> CGRect {
        // A bottom Dock that's showing shrinks the visible frame from below.
        let dockShowing = visible.minY - screen.minY > 4
        let y = dockShowing ? visible.minY + 6 : screen.minY + 8
        return CGRect(x: (screen.midX - size.width / 2).rounded(), y: y.rounded(),
                      width: size.width, height: size.height)
    }

    /// Whether a change in the bar's size plays out as an animation: not when the bar
    /// is just appearing, when the scene was switched (the row swaps), or with Reduce Motion.
    static func animatesResize(wasShowing: Bool, sceneChanged: Bool, reduceMotion: Bool) -> Bool {
        wasShowing && !sceneChanged && !reduceMotion
    }

    /// The window while the bar animates from `current` to `target`: wide and tall
    /// enough for both, centred where the target is and on the same bottom edge, so
    /// the bar is never clipped mid-animation. If the bar moved (another screen, the
    /// Dock showing or hiding), there's nothing to hold: go straight to the target.
    static func heldFrame(current: CGRect, target: CGRect) -> CGRect {
        guard abs(current.midX - target.midX) <= 1, current.minY == target.minY else { return target }
        let width = max(current.width, target.width)
        return CGRect(x: (target.midX - width / 2).rounded(), y: target.minY,
                      width: width, height: max(current.height, target.height))
    }
}

/// The icons offered in each scene's Icon menu: a name and its SF Symbol.
enum SceneIcons {
    static let all: [(name: String, symbol: String)] = [
        ("Coding", "chevron.left.forwardslash.chevron.right"),
        ("Terminal", "terminal"),
        ("Writing", "pencil"),
        ("Reading", "book"),
        ("Research", "magnifyingglass"),
        ("Design", "paintbrush"),
        ("Photos", "photo"),
        ("Inbox", "tray"),
        ("Mail", "envelope"),
        ("Chat", "bubble.left.and.bubble.right"),
        ("Meeting", "video"),
        ("Presenting", "play.rectangle"),
        ("Calendar", "calendar"),
        ("Browsing", "globe"),
        ("Focus", "target"),
        ("Work", "briefcase"),
        ("Home", "house"),
        ("Music", "music.note"),
        ("Games", "gamecontroller"),
        ("Star", "star"),
    ]
}
