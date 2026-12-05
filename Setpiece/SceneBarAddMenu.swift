import AppKit
import SwiftUI

/// What the scene bar's + offers: Add App, Site or Folder to the active scene,
/// with a few suggested apps first. New Scene and New
/// Scene with Apps… sit at the bottom, so making a scene is still one click from the bar.
enum SceneBarAddMenu {
    /// The most apps in the Suggested section.
    static let maxSuggested = 5

    /// Where the first section's apps came from.
    enum Source: Equatable, Sendable {
        /// Apps noted for this scene while watching activity (`SuggestionMemory.sceneApps`).
        case suggestions
        /// None of those: running apps with windows on screen, front to back.
        case recent

        var title: String {
            switch self {
            case .suggestions: "Suggested"
            case .recent: "Recently Used"
            }
        }
    }

    struct Sections: Equatable, Sendable {
        /// Up to `maxSuggested` apps; empty when there's nothing to suggest.
        var suggested: [AddApp.Choice]
        var source: Source?
        /// Every other running app that could join, sorted by name.
        var running: [AddApp.Choice]
    }

    /// The menu's app sections for `scene`. `suggested` is the suggestion data's apps
    /// for this scene, best first; `recent` is running apps' bundle IDs front to back.
    /// No app shows twice, none already in the scene (its app list or saved windows),
    /// and never Setpiece. Suggested apps need to be installed but not running
    /// (adding a quit one saves no windows); system apps suggestions leave out (Finder,
    /// the Dock) aren't suggested but stay under Running Apps. Only if no suggestion is
    /// left does the section fall back to `recent`, which must be running regular apps.
    static func sections(for scene: SavedScene, suggested: [String], recent: [String],
                         running: [AddApp.Running], own: String?,
                         isInstalled: (String) -> Bool, name: (String) -> String?,
                         cap: Int = maxSuggested) -> Sections {
        let inScene = Set(scene.bundleIDs + scene.appsWithSavedWindows)
        let choices = AddApp.choices(running: running, scene: inScene, own: own)
        let byID = Dictionary(choices.map { ($0.bundleID, $0) }, uniquingKeysWith: { a, _ in a })
        func pick(_ ids: [String], allowed: (String) -> Bool) -> [String] {
            var seen = Set<String>()
            return Array(ids.filter {
                $0 != own && !inScene.contains($0) && !ActivityPolicy.excludedApps.contains($0)
                    && allowed($0) && seen.insert($0).inserted
            }.prefix(max(cap, 0)))
        }
        var source: Source? = .suggestions
        var ids = pick(suggested, allowed: isInstalled)
        if ids.isEmpty {
            source = .recent
            ids = pick(recent) { byID[$0] != nil }
        }
        if ids.isEmpty { source = nil }
        let shown = ids.map { id in
            byID[id] ?? AddApp.Choice(bundleID: id, name: name(id).flatMap { $0.isEmpty ? nil : $0 } ?? id)
        }
        let taken = Set(ids)
        return Sections(suggested: shown, source: source, running: choices.filter { !taken.contains($0.bundleID) })
    }

    /// The ways to make a scene, at the bottom of the + menu: an empty one, or one
    /// with apps picked from a list.
    enum NewSceneItem: String, CaseIterable, Sendable {
        case empty = "New Scene"
        case withApps = "New Scene with Apps…"
    }

    /// The +'s tooltip.
    static func help(sceneName: String?) -> String {
        sceneName.map { "Add an app, site or folder to \($0)" } ?? "New Scene"
    }
}

/// The + menu itself: an AppKit menu popped up from the button. The bar is a
/// non-activating panel that never becomes key, and `NSMenu.popUp` runs its own
/// tracking loop without needing a key window or an active app, as a status item's
/// menu does; a SwiftUI `Menu` relies on its hosting window, which is the doubt here.
@MainActor
enum SceneBarAddMenuPopup {
    static func show(from view: NSView, model: AppModel, scene: SavedScene?) {
        // Installed apps scan in the background now, ready for Add App by Name….
        model.installedApps.refresh()
        let menu = NSMenu()
        menu.autoenablesItems = false
        if let scene { addItems(to: menu, model: model, scene: scene) }
        for item in SceneBarAddMenu.NewSceneItem.allCases {
            menu.addItem(ActionItem(item.rawValue) {
                switch item {
                case .empty: model.newScene()
                case .withApps: model.newSceneWithApps()
                }
            })
        }
        // Above the button, since the bar sits at the bottom of the screen.
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.bounds.maxY + 6), in: view)
    }

    private static func addItems(to menu: NSMenu, model: AppModel, scene: SavedScene) {
        let sections = SceneBarAddMenu.sections(
            for: scene,
            suggested: model.activityWatcher?.suggestedApps(for: scene.id) ?? [],
            recent: WindowServer.frontToBackBundleIDs(),
            running: model.runningApps, own: Bundle.main.bundleIdentifier,
            isInstalled: { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil },
            name: model.appName(for:))
        let header = NSMenuItem(title: "Add to \(scene.name)", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        if let source = sections.source {
            menu.addItem(.sectionHeader(title: source.title))
            for app in sections.suggested { menu.addItem(appItem(app, model: model, scene: scene)) }
        }
        menu.addItem(.sectionHeader(title: "Running Apps"))
        if sections.running.isEmpty {
            let none = NSMenuItem(title: sections.suggested.isEmpty ? "Everything open is in \(scene.name)"
                                  : "No other running apps", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }
        for app in sections.running { menu.addItem(appItem(app, model: model, scene: scene)) }
        // Any app, running or not, found by typing: a search panel, since a menu
        // can't hold a text field reliably.
        menu.addItem(ActionItem(AddAppByName.menuTitle) { model.askForAppByName(for: scene) })

        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: "Sites and Folders"))
        menu.addItem(ActionItem("Add Site…") { model.askForSite(for: scene) })
        menu.addItem(ActionItem("Add Folder…") { model.chooseFolder(for: scene) })
        let tab = ActionItem("Add Front Browser Tab") { model.addFrontBrowserTab(to: scene) }
        tab.isEnabled = model.anyBrowserRunning
        if !model.anyBrowserRunning { tab.toolTip = "No Safari, Chrome, Brave, Edge or Arc window to read" }
        menu.addItem(tab)
        menu.addItem(ActionItem("Add Front Finder Folder") { model.addFrontFinderFolder(to: scene) })
        menu.addItem(.separator())
    }

    private static func appItem(_ app: AddApp.Choice, model: AppModel, scene: SavedScene) -> NSMenuItem {
        let item = ActionItem(app.name) { model.addApp(app.bundleID, to: scene.id) }
        item.image = icon(app.bundleID)
        return item
    }

    /// The app's icon at menu size, or the generic app icon when it isn't installed
    /// (nil gives the generic one too).
    static func icon(_ bundleID: String?) -> NSImage {
        let image = bundleID.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
            .map { NSWorkspace.shared.icon(forFile: $0.path) }
            ?? NSWorkspace.shared.icon(for: .application)
        let copy = image.copy() as! NSImage
        copy.size = NSSize(width: 16, height: 16)
        return copy
    }
}

/// A menu item that runs a closure.
private final class ActionItem: NSMenuItem {
    private let run: @MainActor @Sendable () -> Void

    init(_ title: String, run: @escaping @MainActor @Sendable () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func fire() {
        let run = run
        MainActor.assumeIsolated { run() }
    }
}

/// The AppKit view behind a SwiftUI control, for popping a menu up from it: put
/// `MenuAnchor(box:)` in the control's background and read `box.view` on click.
@MainActor
final class MenuAnchorBox {
    weak var view: NSView?
}

struct MenuAnchor: NSViewRepresentable {
    let box: MenuAnchorBox

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        box.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) { box.view = view }
}
