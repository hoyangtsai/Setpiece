import AppKit
import SwiftUI

/// Which display the scene bar shows on (Settings › General › Scene Bar).
enum SceneBarDisplay: Hashable, Sendable {
    /// The display with the Dock at its bottom edge, else the menu bar display:
    /// where the bar has always gone.
    case main
    /// The display with the pointer, following it from display to display.
    case pointer
    /// One display, by its UUID (`DisplaySetup.uuid`), which stays the same across
    /// reconnects. While it's unplugged the bar goes to the main display.
    case display(String)

    static let `default` = SceneBarDisplay.main

    /// What `defaults` keeps: "main", "pointer" or "display:<UUID>".
    var rawValue: String {
        switch self {
        case .main: "main"
        case .pointer: "pointer"
        case .display(let id): "display:" + id
        }
    }

    init?(rawValue: String) {
        switch rawValue {
        case "main": self = .main
        case "pointer": self = .pointer
        default:
            guard rawValue.hasPrefix("display:"), case let id = String(rawValue.dropFirst(8)), !id.isEmpty
            else { return nil }
            self = .display(id)
        }
    }
}

/// Picks the scene bar's screen. Pure, so tests can hand it made-up displays.
enum SceneBarScreen {
    /// A display as AppKit sees it (bottom-left origin), first one the menu bar display.
    struct Candidate: Equatable, Sendable {
        var id: String
        var frame: CGRect
        var visibleFrame: CGRect
    }

    /// The display for `choice`, given the displays in `NSScreen.screens` order and
    /// the pointer (`NSEvent.mouseLocation`). A chosen display that isn't attached,
    /// or a pointer outside every display, gives the main display. nil: no displays.
    static func choose(_ choice: SceneBarDisplay, from displays: [Candidate], pointer: CGPoint) -> Candidate? {
        switch choice {
        case .main:
            return main(displays)
        case .pointer:
            // The pointer can sit on a display's top edge, which `contains` leaves out.
            return displays.first { $0.frame.contains(pointer) }
                ?? displays.first { $0.frame.insetBy(dx: -1, dy: -1).contains(pointer) }
                ?? main(displays)
        case .display(let id):
            return displays.first { $0.id == id } ?? main(displays)
        }
    }

    /// The display whose bottom edge holds the Dock, else the menu bar display.
    static func main(_ displays: [Candidate]) -> Candidate? {
        displays.first { $0.visibleFrame.minY > $0.frame.minY + 1 } ?? displays.first
    }

    @MainActor
    static func candidates(_ screens: [NSScreen] = NSScreen.screens) -> [(Candidate, NSScreen)] {
        screens.enumerated().map { index, screen in
            // A display without a UUID still gets a key, just not one that's saved.
            (Candidate(id: DisplaySetup.uuid(of: screen) ?? "index:\(index)",
                       frame: screen.frame, visibleFrame: screen.visibleFrame), screen)
        }
    }

    /// The screen for the current setting and pointer.
    @MainActor
    static func current(_ choice: SceneBarDisplay) -> (id: String, screen: NSScreen)? {
        let all = candidates()
        guard let picked = choose(choice, from: all.map(\.0), pointer: NSEvent.mouseLocation),
              let screen = all.first(where: { $0.0.id == picked.id })?.1 else { return nil }
        return (picked.id, screen)
    }
}

// MARK: Full-screen apps

/// Whether an app is showing full screen on a display, so the bar can step aside as the
/// Dock does. Setting the panel's collection behavior isn't enough: macOS still shows a
/// background app's `.canJoinAllSpaces` panel above the Dock on a full-screen Space.
enum FullScreenWindows {
    /// Whether a window (window-server coordinates, top-left origin) is shaped like a
    /// full-screen window on `display`: edge to edge across it and down to its bottom.
    /// The top is left free, since the menu bar strip may or may not be included.
    /// A window filled to the screen with the Dock hidden looks the same, which is why
    /// `cover` also asks Accessibility. Pure.
    static func spans(_ window: CGRect, display: CGRect, tolerance t: CGFloat = 2) -> Bool {
        abs(window.minX - display.minX) <= t && abs(window.width - display.width) <= t
            && abs(window.maxY - display.maxY) <= t && window.minY < display.midY
    }

    /// Whether a full-screen window is showing on `screen` right now: an on-screen window
    /// spans the display, and its app reports a full-screen window with that same frame
    /// (Accessibility only lists the windows on the current Space). Needs the
    /// Accessibility grant; without it, false.
    @MainActor
    static func cover(_ screen: NSScreen) -> Bool {
        guard AX.isTrusted,
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        else { return false }
        let display = CGDisplayBounds(CGDirectDisplayID(number.uint32Value))
        let spanning = WindowServer.onScreenWindowsByOwner().filter { spans($0.window.bounds, display: display) }
        let byOwner = Dictionary(grouping: spanning, by: \.pid)
        for (pid, rows) in byOwner where pid != getpid() {
            let full = AX.application(pid).windows.filter(\.isFullScreen).compactMap(\.frame)
            if full.contains(where: { f in rows.contains { WindowServer.close($0.window.bounds, f) } }) {
                return true
            }
        }
        return false
    }

    /// Brings `panel` forward, unless a full-screen app covers the display it's on: then
    /// hides it. Panels that should step aside for full-screen apps show through this.
    @MainActor
    static func show(_ panel: NSWindow) {
        let frame = panel.frame
        func overlap(_ screen: NSScreen) -> CGFloat {
            let r = screen.frame.intersection(frame)
            return r.isNull ? 0 : r.width * r.height
        }
        if let screen = NSScreen.screens.max(by: { overlap($0) < overlap($1) }), overlap(screen) > 0,
           cover(screen) {
            panel.orderOut(nil)
        } else {
            panel.orderFrontRegardless()
        }
    }
}

/// Calls `action` whenever the active Space changes, as it does on entering or leaving
/// a full-screen app, and once more after the switch has settled, in case its windows
/// were still moving. Keep it as long as the action should run.
@MainActor
final class SpaceChangeWatcher {
    static let settleTime: Duration = .milliseconds(600)
    private var recheck: Task<Void, Never>?

    init(_ action: @escaping @MainActor () -> Void) {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                action()
                self.recheck?.cancel()
                self.recheck = Task { @MainActor in
                    try? await Task.sleep(for: Self.settleTime)
                    guard !Task.isCancelled else { return }
                    action()
                }
            }
        }
    }
}

// MARK: Dock auto-hide

/// The macOS Dock's position and auto-hide, as `defaults read com.apple.dock` shows them.
struct DockState: Equatable, Sendable {
    /// "bottom", "left" or "right"; an absent key means bottom.
    var orientation: String
    var autohide: Bool

    init(orientation: String?, autohide: Bool?) {
        self.orientation = orientation ?? "bottom"
        self.autohide = autohide ?? false
    }
}

/// When the scene bar offers to turn on the Dock's auto-hide. Pure.
enum DockOffer {
    /// Offer when the Dock sits at the bottom, always showing, on the very display
    /// the bar is on (its visible frame stops short of the bottom edge), and the
    /// offer hasn't been declined for good or already shown since launch.
    static func shouldOffer(dock: DockState, barScreen: CGRect, barVisible: CGRect,
                            declined: Bool, shownThisLaunch: Bool) -> Bool {
        guard !declined, !shownThisLaunch, dock.orientation == "bottom", !dock.autohide else { return false }
        return barVisible.minY - barScreen.minY > 4
    }

    static let title = "Hide the Dock automatically?"
    static let message = """
        The scene bar sits at the bottom of the screen, as the Dock does, so with the \
        Dock always showing they stack. Setpiece can turn on "Automatically hide and \
        show the Dock": it slides out when you move the pointer to the bottom edge. You \
        can change it back in System Settings › Desktop & Dock.
        """

    /// Why turning auto-hide on or off didn't work, and what to do instead.
    static func failureMessage(_ failure: Browsers.Failure) -> String {
        let fallback = "Or turn \"Automatically hide and show the Dock\" on or off yourself in System Settings › Desktop & Dock."
        if failure.number == -1743 {
            return "Setpiece isn't allowed to control System Events. Allow it in System Settings › Privacy & Security › Automation, then try again. " + fallback
        }
        return "System Events said: \(failure.description). " + fallback
    }
}

/// Reads and changes the Dock's auto-hide.
///
/// Changing it goes through System Events (`set autohide of dock preferences`), not
/// `defaults write com.apple.dock autohide` and `killall Dock`: System Events applies
/// it at once, with the Dock's own slide, and the Dock keeps running. Restarting the
/// Dock redraws it from scratch, flashes minimized windows and can lose the Space a
/// full-screen app was on, and a `defaults write` to another app's domain can be
/// undone by the Dock writing its cached copy back. The cost is a one-time Automation
/// prompt for System Events; a refusal comes back as an error that's shown.
@MainActor
enum DockSettings {
    private static let domain = "com.apple.dock" as CFString

    static func read() -> DockState {
        CFPreferencesAppSynchronize(domain)
        let orientation = CFPreferencesCopyAppValue("orientation" as CFString, domain) as? String
        let autohide = (CFPreferencesCopyAppValue("autohide" as CFString, domain) as? NSNumber)?.boolValue
        return DockState(orientation: orientation, autohide: autohide)
    }

    /// Only ever called from a click: the offer's button or the Settings toggle.
    static func setAutohide(_ on: Bool) -> Result<Void, Browsers.Failure> {
        Browsers.run("tell application \"System Events\" to set autohide of dock preferences to \(on)")
            .map { _ in () }
    }
}

/// The one-time offer: a small card just above the scene bar, with buttons. It
/// never takes the keyboard (like the bar, it can't become key), so nothing typed
/// can answer it: only a click changes the Dock.
@MainActor
final class DockOfferController {
    private var panel: NSPanel?
    /// Shown since launch: "Not Now" asks again only next launch.
    private var shownThisLaunch = false
    private let notice = ConfirmPanelController()
    private let settings: AppSettings
    private let enabled: Bool

    init(settings: AppSettings = .shared) {
        self.settings = settings
        // Never while hosting unit tests.
        enabled = !OnboardingPolicy.isTestHost(ProcessInfo.processInfo.environment)
    }

    /// The bar was placed at `barFrame` on `screen`: show, move or close the card.
    func barPlaced(on screen: NSScreen, barFrame: CGRect) {
        if let panel {
            // The Dock was hidden some other way, or the bar moved off its display.
            guard screen.visibleFrame.minY - screen.frame.minY > 4 else { return close() }
            panel.setFrame(Self.cardFrame(size: panel.frame.size, above: barFrame), display: true)
            // Back with the bar, if it stepped aside for a full-screen app.
            panel.orderFrontRegardless()
            return
        }
        guard enabled, !shownThisLaunch, !settings.dockOfferDeclined,
              DockOffer.shouldOffer(dock: DockSettings.read(), barScreen: screen.frame,
                                    barVisible: screen.visibleFrame, declined: settings.dockOfferDeclined,
                                    shownThisLaunch: shownThisLaunch)
        else { return }
        shownThisLaunch = true
        show(above: barFrame)
    }

    /// The bar went away (say, for a full-screen app): the card hides with it, and comes
    /// back with it in `barPlaced`, since it's only offered once per launch.
    func barHidden() {
        panel?.orderOut(nil)
    }

    private func show(above barFrame: CGRect) {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        let host = NSHostingView(rootView: DockOfferCard(
            hide: { [weak self] in self?.hideDock() },
            notNow: { [weak self] in self?.close() },
            never: { [weak self] in
                self?.settings.dockOfferDeclined = true
                self?.close()
            }))
        host.sizingOptions = [.intrinsicContentSize]
        panel.contentView = host
        PanelStyle.adopt(panel)
        host.layoutSubtreeIfNeeded()
        panel.setFrame(Self.cardFrame(size: host.fittingSize, above: barFrame), display: true)
        panel.orderFrontRegardless()
        self.panel = panel
    }

    private func close() {
        panel?.orderOut(nil)
        panel = nil
    }

    private func hideDock() {
        close()
        if case .failure(let failure) = DockSettings.setAutohide(true) {
            notice.ask(title: "Couldn't hide the Dock", message: DockOffer.failureMessage(failure),
                       confirmTitle: "OK", destructive: false, showsCancel: false) { _ in }
        }
    }

    /// Centred over the bar, a little above it.
    static func cardFrame(size: CGSize, above bar: CGRect) -> CGRect {
        CGRect(x: (bar.midX - size.width / 2).rounded(), y: (bar.maxY + 8).rounded(),
               width: size.width, height: size.height)
    }
}

private struct DockOfferCard: View {
    let hide: () -> Void
    let notNow: () -> Void
    let never: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "dock.rectangle")
                    .font(.system(size: 16))
                    .foregroundStyle(.secondary)
                Text(DockOffer.title).font(.headline)
            }
            Text(DockOffer.message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("Don't Ask Again", action: never)
                Spacer()
                Button("Not Now", action: notNow)
                Button("Hide the Dock", action: hide)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(16)
        .frame(width: 360)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.18)))
    }
}

// MARK: Settings

/// Settings › General › Scene Bar: which display it's on, and the Dock's auto-hide.
struct SceneBarSettingsSection: View {
    @Bindable var settings: AppSettings
    /// Read from the Dock's preferences when shown and when Setpiece comes forward.
    @State private var dockHides = DockSettings.read().autohide
    @State private var dockError: String?
    /// Bumped when displays come and go, so the list redraws.
    @State private var screensChanged = 0

    var body: some View {
        Section {
            Picker("Show on", selection: Binding(get: { settings.sceneBarDisplay }, set: choose)) {
                Text("Main Display").tag(SceneBarDisplay.main)
                Text("Display with the Pointer").tag(SceneBarDisplay.pointer)
                Divider()
                ForEach(displays, id: \.id) { display in
                    Text(display.name).tag(SceneBarDisplay.display(display.id))
                }
                if case .display(let id) = settings.sceneBarDisplay, !displays.contains(where: { $0.id == id }) {
                    Text("\(settings.sceneBarDisplayName ?? "Display") (not connected)")
                        .tag(settings.sceneBarDisplay)
                }
            }
            .id(screensChanged)
            Toggle("Hide the Dock automatically", isOn: Binding(get: { dockHides }, set: setDock))
            if let dockError {
                Text(dockError).font(.callout).foregroundStyle(.orange)
            }
        } header: {
            Text("Scene Bar")
        } footer: {
            Text("""
                Main Display is the one with the Dock at its bottom edge, else the one with the menu \
                bar. A chosen display that's unplugged hands the bar to the main display until it's \
                back. With the Dock always showing, the bar sits just above it; hiding the Dock \
                gives the bar the bottom edge (System Settings › Desktop & Dock changes it back).
                """)
                .font(.callout).foregroundStyle(.secondary)
        }
        .onAppear { dockHides = DockSettings.read().autohide }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            dockHides = DockSettings.read().autohide
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            screensChanged += 1
        }
    }

    private var displays: [(id: String, name: String)] {
        _ = screensChanged
        return SceneBarScreen.candidates().map { ($0.0.id, $0.1.localizedName) }
    }

    private func choose(_ choice: SceneBarDisplay) {
        if case .display(let id) = choice, let name = displays.first(where: { $0.id == id })?.name {
            settings.sceneBarDisplayName = name
        }
        settings.sceneBarDisplay = choice
    }

    /// Only from a click on the toggle.
    private func setDock(_ on: Bool) {
        dockError = nil
        switch DockSettings.setAutohide(on) {
        case .success: dockHides = on
        case .failure(let failure):
            dockError = "Couldn't \(on ? "turn on" : "turn off") Dock hiding. " + DockOffer.failureMessage(failure)
            dockHides = DockSettings.read().autohide
        }
    }
}
