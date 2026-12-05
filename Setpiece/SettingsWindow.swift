import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The Settings window's tabs, in order. A new tab is a case here plus its view
/// in `SettingsView.content(for:)`; the switch there won't compile without one.
enum SettingsTab: String, CaseIterable, Identifiable {
    case general
    case neverHidden
    case shortcuts

    var id: Self { self }

    var title: String {
        switch self {
        case .general: "General"
        case .neverHidden: "Never Hidden"
        case .shortcuts: "Shortcuts"
        }
    }

    var systemImage: String {
        switch self {
        case .general: "gearshape"
        case .neverHidden: "eye"
        case .shortcuts: "keyboard"
        }
    }
}

/// Owns the Settings window. Setpiece is a menu bar app with no Dock icon and
/// no app menu, so the window is made here and the app activated before it's
/// shown, or it would open behind the app in front.
@MainActor
@Observable
final class SettingsWindowController {
    static let shared = SettingsWindowController()
    /// Fits the tallest tab; longer lists scroll.
    static let size = NSSize(width: 560, height: 520)

    var tab: SettingsTab = .general
    @ObservationIgnored private var window: NSWindow?

    func show(_ tab: SettingsTab? = nil) {
        if let tab { self.tab = tab }
        let window = self.window ?? makeWindow()
        self.window = window
        NSApp.activate()
        if !window.isVisible { window.center() }
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    private func makeWindow() -> NSWindow {
        // A fixed size, like the tour: sizing the window from the SwiftUI content
        // resizes it inside AppKit's constraint pass when the tab changes height, and
        // AppKit throws. Taller tabs scroll inside their Form.
        let window = SettingsWindow(contentRect: NSRect(origin: .zero, size: Self.size),
                                    styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: SettingsView(controller: self))
        host.sizingOptions = []
        window.contentView = host
        window.title = "Setpiece Settings"
        window.isReleasedWhenClosed = false
        // Opens on the Space the user is on, not the one it was last shown on.
        window.collectionBehavior = [.moveToActiveSpace]
        return window
    }
}

/// A menu bar app has no main menu, so nothing gives ⌘W its usual meaning.
final class SettingsWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "w" {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

struct SettingsView: View {
    @Bindable var controller: SettingsWindowController

    var body: some View {
        TabView(selection: $controller.tab) {
            ForEach(SettingsTab.allCases) { tab in
                content(for: tab)
                    .tabItem { Label(tab.title, systemImage: tab.systemImage) }
                    .tag(tab)
            }
        }
        .frame(width: SettingsWindowController.size.width, height: SettingsWindowController.size.height)
    }

    @ViewBuilder
    private func content(for tab: SettingsTab) -> some View {
        switch tab {
        case .general: GeneralSettings(settings: .shared)
        case .neverHidden: NeverHiddenSettings(settings: .shared)
        case .shortcuts: ShortcutsSettings(settings: .shared, model: .shared)
        }
    }
}

// MARK: General

struct GeneralSettings: View {
    @Bindable var settings: AppSettings
    @State private var loginItem = LoginItem()

    var body: some View {
        Form {
            Section("Startup") {
                Toggle("Launch at login", isOn: Binding(get: { loginItem.isOn }, set: { loginItem.set($0) }))
                if let note = loginItem.note {
                    Text(note).font(.callout).foregroundStyle(.secondary)
                }
                if LoginItemPolicy.needsApproval(loginItem.status) {
                    Button("Open Login Items Settings…") { loginItem.openSystemSettings() }
                }
            }
            Section {
                Picker("Other apps", selection: $settings.exitPolicy) {
                    ForEach(ExitPolicy.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            } header: {
                Text("Switching Scenes")
            } footer: {
                Text(Self.exitFooter(settings.exitPolicy))
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section {
                Toggle("Let links quit apps", isOn: $settings.linksMayQuitApps)
            } header: {
                Text("Links")
            } footer: {
                Text("Off, setpiece:// links from other apps and scripts can sleep or switch scenes but leave apps running.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section {
                Toggle("Learn layouts as I move windows", isOn: $settings.learnLayouts)
                Toggle("Show a card when a layout is updated", isOn: $settings.showsLayoutUpdatedCard)
            } header: {
                Text("Layouts")
            } footer: {
                Text("Moving or resizing a window of the active scene's apps saves it into that scene's layout for these displays. The card offers Keep the Layout from Before for a few seconds; the scene's menu offers it too.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section {
                // AppDelegate re-applies it to open panels when defaults change.
                Picker("Appearance", selection: $settings.panelAppearance) {
                    ForEach(PanelAppearance.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            } header: {
                Text("Appearance")
            } footer: {
                Text("For the scene bar, the switcher and note cards.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            SceneBarSettingsSection(settings: settings)
            Section("Help") {
                LabeledContent("A short walkthrough of scenes, access and switching") {
                    Button("Show Tour…") { OnboardingWindowController.shared.show() }
                }
            }
        }
        .formStyle(.grouped)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // The user may have approved or removed the login item in System Settings.
            loginItem.refresh()
        }
        .onAppear { loginItem.refresh() }
    }

    static func exitFooter(_ policy: ExitPolicy) -> String {
        let base: String = switch policy {
        case .hide:
            "Switching to a scene brings it forward and hides every other app, except the ones in Never Hidden."
        case .quit:
            "Switching to a scene brings it forward, hides apps that are in no scene, and after a 5-second countdown you can cancel (Esc) asks other scenes' apps to quit. Those scenes are marked asleep and wake with their windows when you switch back. Apps with unsaved changes, Finder, Setpiece and Never Hidden apps are never forced to quit."
        case .leave:
            "Switching to a scene only puts its windows back. Other apps are left as they are."
        }
        return base + " Each scene can choose its own in its menu."
    }
}

// MARK: Never hidden

/// Name and icon of an app by bundle ID, for the list.
@MainActor
enum AppInfo {
    static func url(_ bundleID: String) -> URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
    }

    static func name(_ bundleID: String) -> String {
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first,
           let name = app.localizedName { return name }
        if let url = url(bundleID) { return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "") }
        return bundleID
    }

    static func icon(_ bundleID: String) -> NSImage {
        if let url = url(bundleID) { return NSWorkspace.shared.icon(forFile: url.path) }
        return NSWorkspace.shared.icon(for: .application)
    }
}

struct NeverHiddenSettings: View {
    let settings: AppSettings
    @State private var selection = Set<String>()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Restoring a scene never hides or quits these apps, even when they aren't in it.")
                .foregroundStyle(.secondary)
            if settings.exitPolicy == .leave {
                Text("Other apps are left alone by default (General), so only scenes set to Hide or Quit use this list.")
                    .font(.callout).foregroundStyle(.orange)
            }
            List(selection: $selection) {
                ForEach(settings.neverHiddenApps, id: \.self) { id in
                    HStack(spacing: 8) {
                        Image(nsImage: AppInfo.icon(id)).resizable().frame(width: 20, height: 20)
                        Text(AppInfo.name(id))
                        Spacer()
                        Text(id).font(.caption).foregroundStyle(.secondary)
                    }
                    .tag(id)
                }
            }
            .frame(height: 220)
            .overlay {
                if settings.neverHiddenApps.isEmpty {
                    Text("No apps").foregroundStyle(.secondary)
                }
            }
            .onDeleteCommand { remove() }
            HStack(spacing: 6) {
                Menu {
                    let running = addableRunningApps()
                    Section("Running Apps") {
                        ForEach(running, id: \.bundleID) { app in
                            Button(app.name) { settings.addNeverHidden([app.bundleID]) }
                        }
                    }
                    Divider()
                    Button("Choose from Applications…") { chooseApps() }
                } label: {
                    Image(systemName: "plus")
                }
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Add an app")
                Button { remove() } label: { Image(systemName: "minus") }
                    .disabled(selection.isEmpty)
                    .help("Remove the selected apps")
                Spacer()
            }
        }
        .padding(20)
    }

    private func remove() {
        settings.removeNeverHidden(selection)
        selection = []
    }

    private func addableRunningApps() -> [NeverHiddenPolicy.Candidate] {
        let running = NSWorkspace.shared.runningApplications.compactMap { app -> NeverHiddenPolicy.Candidate? in
            guard let id = app.bundleIdentifier else { return nil }
            return .init(bundleID: id, name: app.localizedName ?? id, isRegular: app.activationPolicy == .regular)
        }
        return NeverHiddenPolicy.addable(running: running, listed: settings.neverHiddenApps,
                                         own: Bundle.main.bundleIdentifier)
    }

    private func chooseApps() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "Add"
        panel.message = "Choose apps that restoring a scene never hides."
        guard panel.runModal() == .OK else { return }
        let own = Bundle.main.bundleIdentifier
        let ids = panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier }.filter { $0 != own }
        settings.addNeverHidden(ids)
    }
}
