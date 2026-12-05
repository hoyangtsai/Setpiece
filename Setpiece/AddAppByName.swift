import AppKit
import SwiftUI

/// Add App by Name…, from the scene bar's +: a search over running and installed apps,
/// since an `NSMenu` can't hold a text field reliably. Pure parts for tests.
enum AddAppByName {
    static let menuTitle = "Add App by Name…"

    /// What the list shows: the running apps that could join with nothing typed, the
    /// matches (running or not, best first) with a name typed.
    static func shown(query: String, candidates: [AppSearch.App]) -> [AppSearch.App] {
        PickApps.visible(query: query, candidates: candidates, checked: [])
    }

    /// The highlighted row after an arrow key: within the list, nil when it's empty.
    static func moved(_ selection: Int, by step: Int, count: Int) -> Int? {
        guard count > 0 else { return nil }
        return min(max(selection + step, 0), count - 1)
    }
}

@MainActor
@Observable
final class AddAppByNameState {
    var query = "" {
        didSet { if query != oldValue { selection = 0 } }
    }
    var selection = 0
}

/// The search panel: in front of everything and taking the keyboard at once, built
/// like `TextPromptController` for the same reason (a non-activating panel becomes the
/// key window without activating Setpiece, so the app you're in stays active).
/// Typing filters, ↑ and ↓ move the highlight, Return or a click adds that app, Esc or
/// clicking elsewhere cancels.
@MainActor
final class AddAppByNameController {
    private var panel: NSPanel?
    private var keyMonitor: Any?
    private var resignObserver: NSObjectProtocol?
    private var state = AddAppByNameState()
    private var candidates: () -> [AppSearch.App] = { [] }
    private var answer: ((String?) -> Void)?

    var isShowing: Bool { panel?.isVisible ?? false }

    /// Calls `done` once: with the picked app's bundle ID, or nil when cancelled.
    /// `excluding` are the scene's apps, never offered.
    func ask(sceneName: String, running: [AddApp.Running], installed: InstalledAppsIndex,
             excluding: Set<String>, own: String?, done: @escaping (String?) -> Void) {
        finish(nil)
        state = AddAppByNameState()
        candidates = { AppSearch.candidates(running: running, installed: installed.apps, excluding: excluding, own: own) }
        answer = done
        let view = AddAppByNameView(state: state, sceneName: sceneName, installed: installed,
                                    candidates: { [weak self] in self?.candidates() ?? [] },
                                    pick: { [weak self] id in self?.finish(id) },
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
        if let field = Self.textField(in: host) { panel.makeFirstResponder(field) }

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.panel else { return event }
            // Keys while an input method is composing belong to the input method.
            if let editor = self.panel?.firstResponder as? NSTextView, editor.hasMarkedText() { return event }
            switch event.keyCode {
            case 125, 126:   // ↓, ↑
                let count = AddAppByName.shown(query: self.state.query, candidates: self.candidates()).count
                if let moved = AddAppByName.moved(self.state.selection, by: event.keyCode == 125 ? 1 : -1, count: count) {
                    self.state.selection = moved
                }
                return nil
            default:
                guard let action = ConfirmKey.action(keyCode: event.keyCode) else { return event }
                if action == .confirm { self.submit() } else { self.finish(nil) }
                return nil
            }
        }
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: panel, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.finish(nil) }
        }
    }

    private func submit() {
        let shown = AddAppByName.shown(query: state.query, candidates: candidates())
        guard shown.indices.contains(state.selection) else {
            NSSound.beep()
            return
        }
        finish(shown[state.selection].bundleID)
    }

    private func finish(_ bundleID: String?) {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        panel?.orderOut(nil)
        panel = nil
        candidates = { [] }
        let answer = self.answer
        self.answer = nil
        answer?(bundleID)
    }

    private static func textField(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.isEditable { return field }
        for sub in view.subviews { if let field = textField(in: sub) { return field } }
        return nil
    }
}

private struct AddAppByNameView: View {
    @Bindable var state: AddAppByNameState
    let sceneName: String
    /// Read so the list updates when the installed apps' scan finishes.
    let installed: InstalledAppsIndex
    let candidates: () -> [AppSearch.App]
    let pick: (String) -> Void
    let cancel: () -> Void
    private static let rowHeight: CGFloat = 26
    private static let rows: CGFloat = 8

    var body: some View {
        let _ = installed.apps.count
        let shown = AddAppByName.shown(query: state.query, candidates: candidates())
        VStack(spacing: 12) {
            Text("Add an App to \(sceneName)")
                .font(.headline)
                .multilineTextAlignment(.center)
            Text("Running or not. One that isn't running joins with no windows and opens when you switch to \(sceneName).")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            TextField(PickApps.searchPlaceholder, text: $state.query)
                .textFieldStyle(.roundedBorder)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(shown.enumerated()), id: \.element.id) { index, app in
                            row(app, selected: index == state.selection)
                                .id(app.id)
                                .contentShape(Rectangle())
                                .onTapGesture { pick(app.bundleID) }
                        }
                    }
                    .padding(4)
                }
                .onChange(of: state.selection) {
                    if shown.indices.contains(state.selection) { proxy.scrollTo(shown[state.selection].id) }
                }
            }
            .frame(height: Self.rows * Self.rowHeight + 8)
            .overlay {
                if shown.isEmpty {
                    Text(AppSearch.fold(state.query).isEmpty
                         ? "Every running app is in \(sceneName). Type an app's name to find it."
                         : AppSearch.noMatch(state.query))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12)
                }
            }
            .background(.background.opacity(0.4), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            HStack(spacing: 8) {
                Button(action: cancel) { Text("Cancel").frame(maxWidth: .infinity) }
                    .controlSize(.large)
                Button {
                    if shown.indices.contains(state.selection) { pick(shown[state.selection].bundleID) }
                } label: { Text("Add").frame(maxWidth: .infinity) }
                    .controlSize(.large)
                    .buttonStyle(.borderedProminent)
                    .disabled(shown.isEmpty)
            }
            .padding(.top, 4)
            Text("↑↓ to choose · Return to add · Esc to cancel")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(20)
        .frame(width: 340)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.18)))
    }

    private func row(_ app: AppSearch.App, selected: Bool) -> some View {
        HStack(spacing: 6) {
            if let icon = icon(for: app.bundleID) {
                Image(nsImage: icon).resizable().frame(width: 18, height: 18)
            } else {
                Image(systemName: "app").frame(width: 18, height: 18)
            }
            Text(app.name).lineLimit(1)
            Spacer(minLength: 4)
            if !app.isRunning {
                Text("Not running")
                    .font(.caption)
                    .foregroundStyle(selected ? AnyShapeStyle(.white.opacity(0.85)) : AnyShapeStyle(.secondary))
            }
        }
        .foregroundStyle(selected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity, minHeight: Self.rowHeight, alignment: .leading)
        .background(selected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.clear),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private func icon(for bundleID: String) -> NSImage? {
        (installed.apps.first { $0.bundleID == bundleID }?.url
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)).map(AppIcons.icon(for:))
    }
}
