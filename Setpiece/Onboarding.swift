import AppKit
import SwiftUI

// MARK: Pure model

/// The tour's pages, in order.
enum OnboardingPage: String, CaseIterable, Identifiable, Sendable {
    case welcome
    case accessibility
    case firstScene
    case switching
    case more

    var id: Self { self }

    var title: String {
        switch self {
        case .welcome: "Welcome to Setpiece"
        case .accessibility: "Allow Accessibility"
        case .firstScene: "Make Your First Scene"
        case .switching: "Switch Scenes"
        case .more: "There's More in Each Scene's Menu"
        }
    }

    var systemImage: String {
        switch self {
        case .welcome: "rectangle.3.group"
        case .accessibility: "lock.shield"
        case .firstScene: "plus.rectangle.on.rectangle"
        case .switching: "keyboard"
        case .more: "ellipsis.circle"
        }
    }
}

/// Where the tour is, and what Back / Next / Done do.
struct OnboardingFlow: Equatable, Sendable {
    private(set) var index = 0
    let pages = OnboardingPage.allCases

    var page: OnboardingPage { pages[index] }
    var canGoBack: Bool { index > 0 }
    var isLast: Bool { index == pages.count - 1 }
    /// "2 of 5".
    var progress: String { "\(index + 1) of \(pages.count)" }

    mutating func next() { index = min(index + 1, pages.count - 1) }
    mutating func back() { index = max(index - 1, 0) }
    mutating func restart() { index = 0 }
}

/// Whether the tour opens by itself at launch.
enum OnboardingPolicy {
    enum LaunchDecision: Equatable, Sendable {
        /// First run: show the tour.
        case show
        /// Done, skipped or closed before.
        case alreadyCompleted
        /// Someone who used Setpiece before the tour existed (they have scenes):
        /// don't force it on them, and mark it done so it stays away even if they
        /// later delete every scene. Show Tour… still replays it.
        case existingUser
    }

    static func launchDecision(completed: Bool, sceneCount: Int) -> LaunchDecision {
        if completed { return .alreadyCompleted }
        return sceneCount > 0 ? .existingUser : .show
    }

    /// The unit tests run inside the app (it's their host), so its launch code runs
    /// too; the tour stays out of that.
    static func isTestHost(_ environment: [String: String]) -> Bool {
        environment["XCTestConfigurationFilePath"] != nil
            || environment["XCTestBundlePath"] != nil
            || environment["XCTestSessionIdentifier"] != nil
    }
}

/// The Switch Scenes page's lines, from the shortcuts in use (Settings › Shortcuts
/// or `defaults`), so the tour never shows a key that doesn't work.
enum OnboardingText {
    static func switchingLines(shortcuts: [ShortcutTarget: KeyCombo], firstSceneID: UUID?) -> [String] {
        var lines: [String] = []
        if let combo = shortcuts[.switcher] {
            lines.append("\(combo) opens the switcher: keep holding \(combo.modifiers.symbols) and tap \(KeyNames.name(for: combo.keyCode)) "
                         + "to move to the next scene, let go to switch to it, Esc cancels.")
        } else {
            lines.append("The switcher has no shortcut now; give it one in Settings › Shortcuts.")
        }
        if let combo = shortcuts[.previousScene] {
            lines.append("\(combo) goes back to the scene you were in before; press it again to go forward again.")
        } else {
            lines.append("Previous Scene has no shortcut now; it's still in the menu.")
        }
        if let id = firstSceneID, let combo = shortcuts[.scene(id)] {
            lines.append("Each scene can have its own key: your first scene's is \(combo).")
        } else {
            lines.append("Each scene can have its own key: by default ⌃⌥1 … ⌃⌥9, in menu order.")
        }
        lines.append("Or pick a scene from the menu bar menu, the scene bar, Shortcuts or Siri.")
        return lines
    }
}

// MARK: Window

/// Owns the tour window. Like Settings, it's made here and the app activated before
/// it's shown, or a menu bar app's window opens behind the app in front.
@MainActor
@Observable
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    static let shared = OnboardingWindowController(settings: .shared)
    /// Fits the tallest page.
    static let size = NSSize(width: 520, height: 440)

    var flow = OnboardingFlow()
    @ObservationIgnored let settings: AppSettings
    @ObservationIgnored private var window: NSWindow?

    init(settings: AppSettings) {
        self.settings = settings
    }

    var isShown: Bool { window?.isVisible ?? false }

    /// Opens on the first page (or brings an open tour forward where it is).
    func show() {
        if !isShown { flow.restart() }
        let window = self.window ?? makeWindow()
        self.window = window
        NSApp.activate()
        if !window.isVisible { window.center() }
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    /// At launch: shows it on first run, and retires it for existing users.
    func showAtLaunchIfNeeded(sceneCount: Int) {
        switch OnboardingPolicy.launchDecision(completed: settings.onboardingCompleted, sceneCount: sceneCount) {
        case .show:
            // After launch finishes, or activating the app doesn't take.
            Task { @MainActor in self.show() }
        case .existingUser:
            settings.onboardingCompleted = true
        case .alreadyCompleted:
            break
        }
    }

    /// Done, Skip and the close button all count: it doesn't come back by itself.
    func finish() {
        settings.onboardingCompleted = true
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        settings.onboardingCompleted = true
    }

    private func makeWindow() -> NSWindow {
        // A fixed size: letting the SwiftUI content size the window (preferredContentSize
        // with fixedSize) resizes it from inside AppKit's constraint pass whenever the
        // page changes height, and AppKit throws (NSGenericException, the app quits).
        let window = SettingsWindow(contentRect: NSRect(origin: .zero, size: Self.size),
                                    styleMask: [.titled, .closable], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: OnboardingView(controller: self, model: .shared))
        host.sizingOptions = []
        window.contentView = host
        window.title = "Setpiece Tour"
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.moveToActiveSpace]
        window.delegate = self
        return window
    }
}

// MARK: Views

struct OnboardingView: View {
    @Bindable var controller: OnboardingWindowController
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: controller.flow.page.systemImage)
                    .font(.title)
                    .foregroundStyle(.tint)
                Text(controller.flow.page.title).font(.title2.bold())
            }
            .padding(.bottom, 14)
            page
                .frame(maxWidth: .infinity, minHeight: 220, alignment: .topLeading)
            Divider().padding(.vertical, 12)
            HStack {
                if !controller.flow.isLast {
                    Button("Skip Tour") { controller.finish() }
                }
                Spacer()
                Text(controller.flow.progress).font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Back") { controller.flow.back() }
                    .disabled(!controller.flow.canGoBack)
                if controller.flow.isLast {
                    Button("Done") { controller.finish() }
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("Next") { controller.flow.next() }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(24)
        .frame(width: OnboardingWindowController.size.width, height: OnboardingWindowController.size.height,
               alignment: .top)
    }

    @ViewBuilder
    private var page: some View {
        switch controller.flow.page {
        case .welcome: WelcomePage()
        case .accessibility: AccessibilityPage(model: model)
        case .firstScene: FirstScenePage(model: model, next: { controller.flow.next() })
        case .switching: SwitchingPage(model: model)
        case .more: MorePage()
        }
    }
}

private struct Paragraphs: View {
    let lines: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(lines, id: \.self) { Text($0).fixedSize(horizontal: false, vertical: true) }
        }
    }
}

private struct WelcomePage: View {
    var body: some View {
        Paragraphs(lines: [
            "A scene is a set of apps and where their windows go: “Coding” might be Xcode on the left, Terminal on the right and Safari on the other display.",
            "Switching to a scene puts its windows back where you saved them, brings its front app forward, and hides (or quits) the apps that aren't in it.",
            "A scene keeps a layout for each display setup, so the same scene works on your laptop alone and at your desk.",
            "Setpiece lives in the menu bar (the three-rectangle icon). This tour takes a minute.",
        ])
    }
}

private struct AccessibilityPage: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Paragraphs(lines: [
                "Setpiece moves and resizes other apps' windows with the Accessibility API, so macOS asks you to allow it once.",
                "Choose Allow Access, then turn Setpiece on in System Settings › Privacy & Security › Accessibility. This page updates when it's done.",
            ])
            if model.trusted {
                Label("Accessibility access is on.", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else {
                Label("Not allowed yet.", systemImage: "exclamationmark.circle")
                    .foregroundStyle(.orange)
                HStack {
                    Button("Allow Access…") { model.requestAccess() }
                    Button("Open Accessibility Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            }
        }
        // The grant can land at any time (from the prompt or from System Settings
        // directly); look again every second while this page is up.
        .task {
            while !Task.isCancelled && !model.refreshTrust() {
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}

private struct FirstScenePage: View {
    let model: AppModel
    let next: () -> Void
    @State private var saved: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Paragraphs(lines: [
                "Arrange the windows you want, the way you want them, across your displays.",
                "Then choose New Scene from Open Windows (here, or in the menu bar menu). It saves every open window's app, display and frame as a new scene you can rename later.",
                "To change a scene, arrange its windows again and choose Save Current Layout in its menu.",
            ])
            HStack {
                Button("New Scene from Open Windows") {
                    model.newSceneFromOpenWindows()
                    saved = model.status
                }
                .disabled(!model.trusted)
                if !model.trusted {
                    Text("Needs Accessibility access first.").font(.callout).foregroundStyle(.secondary)
                }
            }
            if let saved {
                Label(saved, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            }
            Text(sceneCountText).font(.callout).foregroundStyle(.secondary)
        }
    }

    private var sceneCountText: String {
        switch model.store.scenes.count {
        case 0: "You have no scenes yet."
        case 1: "You have 1 scene."
        case let n: "You have \(n) scenes."
        }
    }
}

private struct SwitchingPage: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // `shortcuts` reads AppSettings, so this redraws when the keys change.
            Paragraphs(lines: OnboardingText.switchingLines(shortcuts: model.shortcuts,
                                                            firstSceneID: model.store.scenes.first?.id))
            Button("Change the Keys…") { SettingsWindowController.shared.show(.shortcuts) }
        }
    }
}

private struct MorePage: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Each scene's submenu in the menu bar menu has:")
            VStack(alignment: .leading, spacing: 6) {
                Label("Sleep…: quit its apps after a countdown; switching back wakes them with their windows.", systemImage: "moon.zzz")
                Label("Leave a Note…: shown when you come back to the scene.", systemImage: "note.text")
                Label("Schedule: switch to it at set times.", systemImage: "calendar.badge.clock")
                Label("Start When: switch to it when a display connects or disconnects.", systemImage: "display.2")
                Label("Arrangement: tile its windows (columns, main and stack, quarters…) and keep them tidy.", systemImage: "rectangle.split.3x1")
                Label("Adjust Layout…: drag its saved windows on a map of your displays.", systemImage: "slider.horizontal.below.rectangle")
                Label("Other Apps, Open Items, On the Way In and Change Wallpaper.", systemImage: "ellipsis")
            }
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Text("Settings has launch at login, the default for other apps, Never Hidden apps and the keys.")
                    .fixedSize(horizontal: false, vertical: true)
                Button("Open Settings…") { SettingsWindowController.shared.show() }
            }
            Text("Replay this tour any time with Show Tour… in the menu bar menu or in Settings.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}
