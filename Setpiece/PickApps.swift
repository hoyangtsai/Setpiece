import AppKit
import SwiftUI

/// New Scene with Apps…: pick a new scene's apps. A list of the running apps to check,
/// a search field that finds installed apps too, and a name. The scene is made with
/// the checked apps and either a starting desk (`startingDesk`) or their windows now
/// (`creating`), for the current display setup. Kept pure for tests; the panel is
/// `PickAppsController`.
enum PickApps {
    /// The list: regular running apps, Setpiece excluded, once each, sorted by name.
    static func choices(running: [AddApp.Running], own: String?) -> [AddApp.Choice] {
        AddApp.choices(running: running, scene: [], own: own)
    }

    /// The scene's name: what was typed, trimmed, or "Scene N" when left blank.
    static func name(_ typed: String, existing: [SavedScene]) -> String {
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? NewScene.name(existing: existing) : trimmed
    }

    /// Why the pick can't be made yet, shown under the list; nil when it can. Links
    /// find scenes by name, so a name another scene has is refused.
    static func error(name typed: String, checked: Int, existing: [SavedScene]) -> String? {
        let name = name(typed, existing: existing)
        if existing.contains(where: { $0.name == name }) { return "You already have a scene called \(name)" }
        if checked == 0 { return "Check at least one app (New Scene makes an empty one)" }
        return nil
    }

    /// The checked apps in the list's order.
    static func picked(_ checked: Set<String>, in choices: [AddApp.Choice]) -> [String] {
        choices.map(\.bundleID).filter(checked.contains)
    }

    /// The same order for the searchable list.
    static func picked(_ checked: Set<String>, in apps: [AppSearch.App]) -> [String] {
        apps.map(\.bundleID).filter(checked.contains)
    }

    /// Every app the pick can offer: running regular apps and installed ones, Setpiece
    /// excluded, sorted by name (`AppSearch.candidates`).
    static func candidates(running: [AddApp.Running], installed: [InstalledApp], own: String?) -> [AppSearch.App] {
        AppSearch.candidates(running: running, installed: installed, excluding: [], own: own)
    }

    /// What the list shows. With nothing typed: the running apps, plus apps checked
    /// after a search so they stay in view. With a name typed: the apps it matches,
    /// running or not, best first. Empty with a name typed means "No app called …".
    static func visible(query: String, candidates: [AppSearch.App], checked: Set<String>) -> [AppSearch.App] {
        if AppSearch.fold(query).isEmpty {
            return candidates.filter { $0.isRunning || checked.contains($0.bundleID) }
        }
        return AppSearch.matches(query, in: candidates)
    }

    /// The search field's prompt.
    static let searchPlaceholder = "Add apps, like Figma or Xcode"

    /// The most apps a starting desk lays out; the rest join with no window and wait
    /// in the scene bar. The caption says "The first four open; the rest wait in the
    /// scene bar." once more than four are picked.
    static let maxOnDesk = 4

    /// The caption under Lay Out a Starting Desk, worded for the number of apps
    /// checked.
    static func deskCaption(checked: Int) -> String {
        guard checked > maxOnDesk else {
            return "Setpiece lays out a starting desk when you switch to it, opening any app that isn't running. Move things and it remembers."
        }
        let formatter = NumberFormatter()
        formatter.numberStyle = .spellOut
        formatter.locale = Locale(identifier: "en_US")
        let first = formatter.string(from: maxOnDesk as NSNumber) ?? "\(maxOnDesk)"
        return "The first \(first) open; the rest wait in the scene bar. Move things and Setpiece remembers."
    }

    /// How a starting desk is tiled: an automatic arrangement, chosen by the
    /// number of windows and the shape of the display. Landscape:
    /// one fills the display, two sit side by side, three are main and stack (thirds
    /// on an ultra-wide display, 2.2:1 or wider), four or more a grid. Portrait (at
    /// least 1.2 times as tall as wide): two or three in rows, four or more a grid.
    enum DeskTiling: Equatable, Sendable {
        case fill, sideBySide, rows, mainAndStack, thirds, grid
    }

    static func deskTiling(count: Int, visible: CGRect) -> DeskTiling {
        let width = max(visible.width, 1), height = max(visible.height, 1)
        if count < 2 { return .fill }
        if height / width >= 1.2 { return count <= 3 ? .rows : .grid }
        switch count {
        case 2: return .sideBySide
        case 3: return width / height >= 2.2 ? .thirds : .mainAndStack
        default: return .grid
        }
    }

    /// The margin around a starting desk and gap between its tiles, in points.
    static let deskMargin = 10.0
    static let deskGap = 10.0

    /// A tiling's places as fractions of the tiled area (y down), in slot order.
    /// Side by side: equal columns. Rows: equal rows, top first. Main and stack: the
    /// first on the left two thirds, the rest down the right third. Thirds: three
    /// equal columns. Grid: ⌈√n⌉ columns filled row by row from the top, a short last
    /// row's places sharing its whole width.
    static func deskUnits(_ tiling: DeskTiling, count: Int) -> [CGRect] {
        let n = max(count, 1)
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        func split(_ r: CGRect, _ k: Int, across: Bool) -> [CGRect] {
            (0..<k).map { i in
                let f = CGFloat(i) / CGFloat(k)
                return across
                    ? CGRect(x: r.minX + r.width * f, y: r.minY, width: r.width / CGFloat(k), height: r.height)
                    : CGRect(x: r.minX, y: r.minY + r.height * f, width: r.width, height: r.height / CGFloat(k))
            }
        }
        switch tiling {
        case .fill:
            return Array(repeating: unit, count: n)
        case .sideBySide:
            return split(unit, n, across: true)
        case .rows:
            return split(unit, n, across: false)
        case .thirds:
            return split(unit, 3, across: true)
        case .mainAndStack:
            let main = CGRect(x: 0, y: 0, width: 2.0 / 3, height: 1)
            guard n > 1 else { return [main] }
            return [main] + split(CGRect(x: 2.0 / 3, y: 0, width: 1.0 / 3, height: 1), n - 1, across: false)
        case .grid:
            let columns = Int(Double(n).squareRoot().rounded(.up))
            let rows = Int((Double(n) / Double(columns)).rounded(.up))
            return (0..<n).map { i in
                let row = i / columns
                let inRow = row == rows - 1 ? n - (rows - 1) * columns : columns
                return CGRect(x: CGFloat(i - row * columns) / CGFloat(inRow), y: CGFloat(row) / CGFloat(rows),
                              width: 1 / CGFloat(inRow), height: 1 / CGFloat(rows))
            }
        }
    }

    /// What's taken off the bottom of the scene bar's display before laying out a
    /// desk, so no window starts under the bar: the bar's height and `barStripGap`, or
    /// `barStripFallback` while there's no bar to measure, never more than a third of
    /// the visible height.
    static let barStripGap = 6.0
    static let barStripFallback = 76.0

    static func barStrip(visibleHeight: CGFloat, barHeight: CGFloat?) -> CGFloat {
        let wanted = barHeight.map { $0 > 0 ? $0 + barStripGap : barStripFallback } ?? barStripFallback
        return max(0, min(visibleHeight / 3, wanted))
    }

    /// The strip to leave on `display`: `barStrip` when the scene bar is on it, 0 when
    /// it's on another display. A bar that follows the pointer can come to any display,
    /// so its strip is always left. `barScreenID` is the display the bar's setting
    /// picks now (`SceneBarScreen.current`); `barHeight` the bar's height if it's showing.
    static func deskBarStrip(display: Display, barDisplay: SceneBarDisplay, barScreenID: String?,
                             barHeight: CGFloat?) -> CGFloat {
        let shares = barDisplay == .pointer || barScreenID == display.id
        return shares ? barStrip(visibleHeight: display.visibleFrame.height, barHeight: barHeight) : 0
    }

    /// A starting desk's tiles for `count` apps (at most `maxOnDesk`), as fractions of
    /// the display's visible frame (y down), in the apps' order: the automatic
    /// arrangement (`deskTiling`, `deskUnits`) inside a `deskMargin` margin, with
    /// `deskGap` between neighbours (half taken from each side of a shared edge).
    /// `barStrip` points at the bottom are left free for the scene bar (`deskBarStrip`);
    /// the arrangement is still picked from the whole visible frame.
    static func deskTiles(count: Int, visible: CGRect, barStrip: CGFloat = 0) -> [CGRect] {
        let count = min(count, maxOnDesk)
        guard count > 0, visible.width > 0, visible.height > 0 else { return [] }
        var free = visible
        free.size.height -= min(max(barStrip, 0), visible.height / 3)
        var area = free.insetBy(dx: deskMargin, dy: deskMargin)
        if area.isNull || area.width < 1 || area.height < 1 { area = free }
        let half = deskGap / 2
        return deskUnits(deskTiling(count: count, visible: visible), count: count).map { u in
            let left = u.minX > 0.001 ? half : 0, right = u.maxX < 0.999 ? half : 0
            let top = u.minY > 0.001 ? half : 0, bottom = u.maxY < 0.999 ? half : 0
            let frame = CGRect(x: area.minX + u.minX * area.width + left,
                               y: area.minY + u.minY * area.height + top,
                               width: max(1, u.width * area.width - left - right),
                               height: max(1, u.height * area.height - top - bottom))
            return frame.normalized(in: visible)
        }
    }

    /// The new scene with a starting desk laid out for
    /// its apps. `picked` are its apps, in that order; the first `maxOnDesk` each get
    /// one window slot on `display` (the main display) in the layout for `setupKey`,
    /// tiled by `deskTiles`. Each slot has no title or document, so restore launches the
    /// app if it isn't running and puts its front window there; nothing moves until you
    /// switch to the scene. The first app is the one brought forward. Moving windows
    /// afterwards is learned or saved as usual. No display: no layout, just the apps.
    /// `barStrip`: the scene bar's strip to leave free at the bottom (`deskBarStrip`).
    static func startingDesk(name: String, picked: [String], display: Display?, barStrip: CGFloat = 0,
                             setupKey: String, now: Date) -> SavedScene {
        var seen = Set<String>()
        let apps = picked.filter { seen.insert($0).inserted }
        var scene = SavedScene(name: name, bundleIDs: apps)
        guard let display, !apps.isEmpty else { return scene }
        let tiles = deskTiles(count: apps.count, visible: display.visibleFrame, barStrip: barStrip)
        let windows = zip(apps, tiles).map { app, tile in
            WindowSnapshot(bundleID: app, title: "", documentURL: nil, displayID: display.id,
                           normalizedFrame: tile, appIndex: 0, windowNumber: nil, startingDesk: true)
        }
        scene.layouts[setupKey] = Layout(windows: windows, capturedAt: now, frontmostBundleID: apps.first)
        return scene
    }

    /// The lowest a starting-desk window may reach on a display with this strip: the
    /// strip and `deskMargin` above the visible frame's bottom (y down).
    static func deskLimit(visible: CGRect, barStrip: CGFloat) -> CGFloat {
        visible.maxY - min(max(barStrip, 0), visible.height / 3) - deskMargin
    }

    /// A starting-desk slot's frame when its scene is restored, against the scene bar as
    /// it is then (`barStrip` from `deskBarStrip`): the strip was left when the desk was
    /// laid out, but the bar may have changed display, height or place since (or the Dock
    /// moved), so a slot reaching into it now ends `deskMargin` above it instead, keeping
    /// its top. Slots clear of the strip are unchanged.
    static func deskFit(_ target: CGRect, visible: CGRect, barStrip: CGFloat) -> CGRect {
        let limit = deskLimit(visible: visible, barStrip: barStrip)
        guard target.maxY > limit + 0.5 else { return target }
        var fitted = target
        fitted.size.height = max(1, limit - target.minY)
        return fitted
    }

    /// Where to move a starting-desk window that ended up reaching into the bar's strip
    /// even so, because the app wouldn't shrink it (a fixed or minimum size, like
    /// Calculator's): up by the overflow, but never above the visible frame's top. nil
    /// when it's clear of the strip.
    static func deskNudge(_ actual: CGRect, visible: CGRect, barStrip: CGFloat) -> CGPoint? {
        let limit = deskLimit(visible: visible, barStrip: barStrip)
        guard actual.maxY > limit + 0.5 else { return nil }
        let y = max(visible.minY, limit - actual.height)
        guard y < actual.minY - 0.5 else { return nil }
        return CGPoint(x: actual.minX, y: y)
    }

    /// The new scene: `picked` as its apps, in that order, each added as Add App adds
    /// one (`AddApp.adding`), so their windows in `windows` are saved for `setupKey`.
    /// An app with no window open is still among its apps. No front app is saved.
    static func creating(name: String, picked: [String], windows: [WindowSnapshot],
                         setupKey: String, now: Date) -> SavedScene {
        picked.reduce(SavedScene(name: name, bundleIDs: [])) { scene, bundleID in
            AddApp.adding(bundleID, windows: windows, setupKey: setupKey, to: scene, now: now)
        }
    }
}

/// The pick's name field, checked apps and error, shared by the panel and its view.
@MainActor
@Observable
final class PickAppsState {
    var name = ""
    var checked: Set<String> = []
    var error: String?
    /// The search field: a name to find among running and installed apps.
    var query = ""
    /// On: the scene gets a starting desk (`PickApps.startingDesk`). Off: the checked
    /// apps' windows are saved as they are now (`PickApps.creating`).
    var layOutDesk = true
}

/// What New Scene with Apps… was answered with.
struct PickAppsAnswer: Equatable, Sendable {
    var name: String
    var picked: [String]
    var layOutDesk: Bool
}

/// Shows the pick in front of everything, taking the keyboard at once. Built like
/// `TextPromptController` and `ConfirmPanelController`, for the same reason: a window
/// of a menu bar app needs Setpiece activated to come forward, and activation is
/// cooperative since macOS 14, so it could open behind the app you're in. A
/// non-activating panel becomes the key window without activating Setpiece, so
/// the name field takes typing and Return and Esc work while your app stays active.
@MainActor
final class PickAppsController {
    private var panel: NSPanel?
    private var keyMonitor: Any?
    private var resignObserver: NSObjectProtocol?
    private var state = PickAppsState()
    private var candidates: () -> [AppSearch.App] = { [] }
    private var validate: ((String, Int) -> String?)?
    private var answer: ((PickAppsAnswer?) -> Void)?

    var isShowing: Bool { panel?.isVisible ?? false }

    /// Shows the list and calls `done` once: with the typed name, the checked apps
    /// (in list order) and the starting-desk choice on Return or Create when `validate`
    /// finds nothing wrong (an error shows and the panel stays), or with nil on Cancel,
    /// Esc or clicking elsewhere. The list is `running` and, as soon as `installed` has
    /// scanned, the installed apps that aren't running, found by typing in the search field.
    func ask(running: [AddApp.Running], installed: InstalledAppsIndex, own: String?, defaultName: String,
             validate: @escaping (_ name: String, _ checked: Int) -> String?,
             done: @escaping (PickAppsAnswer?) -> Void) {
        finish(nil)
        state = PickAppsState()
        state.name = defaultName
        candidates = { PickApps.candidates(running: running, installed: installed.apps, own: own) }
        self.validate = validate
        answer = done
        let view = PickAppsView(state: state, installed: installed, running: running, own: own,
                                confirm: { [weak self] in self?.submit() },
                                cancel: { [weak self] in self?.finish(nil) })
        let panel = KeyablePanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        panel.hidesOnDeactivate = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        let host = NSHostingView(rootView: view)
        host.sizingOptions = [.intrinsicContentSize]
        panel.contentView = host
        PanelStyle.adopt(panel)
        host.layoutSubtreeIfNeeded()
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let screen {
            panel.setFrame(ConfirmPlacement.frame(size: host.fittingSize, screen: screen.visibleFrame), display: true)
        }
        self.panel = panel
        // Key without activating Setpiece: the app you're in stays active.
        panel.makeKeyAndOrderFront(nil)
        // The caret in the name field now, its default name selected so typing replaces it.
        if let field = Self.textField(in: host) {
            panel.makeFirstResponder(field)
            field.currentEditor()?.selectAll(nil)
        }

        let searchField = Self.textFields(in: host).first { $0.placeholderString == PickApps.searchPlaceholder }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.panel,
                  let action = ConfirmKey.action(keyCode: event.keyCode) else { return event }
            // Return or Esc while an input method is composing belongs to the input method.
            let editor = self.panel?.firstResponder as? NSTextView
            if let editor, editor.hasMarkedText() { return event }
            // Return in the search field with a name typed checks the best match;
            // Esc there clears the search first.
            if let editor, let searchField, (editor.delegate as AnyObject?) === searchField,
               !AppSearch.fold(self.state.query).isEmpty {
                if action == .confirm { self.checkBestMatch() } else { self.state.query = "" }
                return nil
            }
            if action == .confirm { self.submit() } else { self.finish(nil) }
            return nil
        }
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: panel, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.finish(nil) }
        }
    }

    private func submit() {
        if let error = validate?(state.name, state.checked.count) {
            state.error = error
            NSSound.beep()
            return
        }
        finish(PickAppsAnswer(name: state.name, picked: PickApps.picked(state.checked, in: candidates()),
                              layOutDesk: state.layOutDesk))
    }

    /// Checks the first app the search finds and clears the search; beeps when it finds none.
    private func checkBestMatch() {
        let found = PickApps.visible(query: state.query, candidates: candidates(), checked: state.checked)
        guard let best = found.first(where: { !state.checked.contains($0.bundleID) }) ?? found.first else {
            NSSound.beep()
            return
        }
        state.checked.insert(best.bundleID)
        state.query = ""
        state.error = nil
    }

    private func finish(_ result: PickAppsAnswer?) {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        panel?.orderOut(nil)
        panel = nil
        let answer = self.answer
        self.answer = nil
        validate = nil
        candidates = { [] }
        answer?(result)
    }

    private static func textField(in view: NSView) -> NSTextField? {
        textFields(in: view).first
    }

    /// The editable text fields under `view`, in view order: the name, then the search.
    private static func textFields(in view: NSView) -> [NSTextField] {
        if let field = view as? NSTextField, field.isEditable { return [field] }
        return view.subviews.flatMap(textFields(in:))
    }
}

private struct PickAppsView: View {
    @Bindable var state: PickAppsState
    let installed: InstalledAppsIndex
    let running: [AddApp.Running]
    let own: String?
    let confirm: () -> Void
    let cancel: () -> Void
    private static let rowHeight: CGFloat = 26
    private static let rows: CGFloat = 9

    private var candidates: [AppSearch.App] {
        PickApps.candidates(running: running, installed: installed.apps, own: own)
    }

    var body: some View {
        let shown = PickApps.visible(query: state.query, candidates: candidates, checked: state.checked)
        VStack(spacing: 12) {
            Text("New Scene with Apps")
                .font(.headline)
            Text("Pick the apps you use for one kind of work, running or not.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Scene name", text: $state.name)
                .textFieldStyle(.roundedBorder)
                .onChange(of: state.name) { state.error = nil }
            VStack(spacing: 6) {
                TextField(PickApps.searchPlaceholder, text: $state.query)
                    .textFieldStyle(.roundedBorder)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(shown) { app in
                            Toggle(isOn: binding(for: app.bundleID)) {
                                HStack(spacing: 6) {
                                    if let icon = icon(for: app.bundleID) {
                                        Image(nsImage: icon).resizable().frame(width: 18, height: 18)
                                    } else {
                                        Image(systemName: "app").frame(width: 18, height: 18)
                                    }
                                    Text(app.name).lineLimit(1)
                                    if !app.isRunning {
                                        Spacer(minLength: 4)
                                        Text("Not running")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .toggleStyle(.checkbox)
                            .frame(maxWidth: .infinity, minHeight: Self.rowHeight, alignment: .leading)
                        }
                    }
                    .padding(.horizontal, 8)
                }
                .frame(height: Self.rows * Self.rowHeight + 8)
                .overlay {
                    if shown.isEmpty {
                        Text(AppSearch.fold(state.query).isEmpty
                             ? "No other apps are running. Type an app's name to add it."
                             : AppSearch.noMatch(state.query))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 12)
                    }
                }
                .background(.background.opacity(0.4), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            VStack(alignment: .leading, spacing: 2) {
                Toggle("Lay out a starting desk", isOn: $state.layOutDesk)
                    .toggleStyle(.checkbox)
                Text(state.layOutDesk
                     ? PickApps.deskCaption(checked: state.checked.count)
                     : "Their open windows are saved where they are now.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let error = state.error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Button(action: cancel) { Text("Cancel").frame(maxWidth: .infinity) }
                    .controlSize(.large)
                Button(action: confirm) { Text(createTitle).frame(maxWidth: .infinity) }
                    .controlSize(.large)
                    .buttonStyle(.borderedProminent)
                    .disabled(state.checked.isEmpty)
            }
            .padding(.top, 4)
            Text(AppSearch.fold(state.query).isEmpty ? "Return to create · Esc to cancel"
                 : shown.first.map { "Return to check \($0.name) · Esc to clear" } ?? "Esc to clear")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(20)
        .frame(width: 360)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.18)))
    }

    private var createTitle: String {
        state.checked.isEmpty ? "Create" : "Create with \(state.checked.count) App\(state.checked.count == 1 ? "" : "s")"
    }

    private func icon(for bundleID: String) -> NSImage? {
        (installed.apps.first { $0.bundleID == bundleID }?.url
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)).map(AppIcons.icon(for:))
    }

    private func binding(for bundleID: String) -> Binding<Bool> {
        Binding(
            get: { state.checked.contains(bundleID) },
            set: { on in
                if on { state.checked.insert(bundleID) } else { state.checked.remove(bundleID) }
                state.error = nil
            })
    }
}
