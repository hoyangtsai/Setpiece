import AppKit
import SwiftUI

/// Records one shortcut at a time for Settings › Shortcuts. While recording,
/// Setpiece's own hot keys are unregistered (Carbon would take the keys before
/// the window sees them) and a local event monitor reads the keys. Clicking away,
/// closing the window or switching apps ends recording without a change.
@MainActor
@Observable
final class ShortcutRecorder {
    private(set) var recording: ShortcutTarget?
    /// Modifiers held so far, shown while waiting for the key.
    private(set) var held: KeyCombo.Modifiers = []
    /// Why the last key pressed can't be used.
    private(set) var rejection: String?

    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var resignToken: NSObjectProtocol?
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let model: AppModel

    init(settings: AppSettings, model: AppModel) {
        self.settings = settings
        self.model = model
    }

    func toggle(_ target: ShortcutTarget) {
        if recording == target { stop() } else { start(target) }
    }

    func start(_ target: ShortcutTarget) {
        stop()
        recording = target
        held = []
        rejection = nil
        model.hotKeys.suspend()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self, self.recording != nil else { return event }
            let modifiers = KeyCombo.Modifiers(event.modifierFlags)
            if event.type == .flagsChanged {
                self.held = modifiers
                return event
            }
            self.handle(RecorderInput.interpret(keyCode: UInt32(event.keyCode), modifiers: modifiers,
                                                forSwitcher: target == .switcher))
            return nil   // the key was for the recorder: don't beep or pass it on
        }
        resignToken = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
    }

    private func handle(_ input: RecorderInput) {
        guard let target = recording else { return }
        switch input {
        case .cancel:
            stop()
        case .clear:
            settings.setShortcut(nil, for: target)
            stop()
        case .record(let combo):
            settings.setShortcut(combo, for: target)
            stop()
        case .rejected(let reason):
            rejection = reason
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if let resignToken { NotificationCenter.default.removeObserver(resignToken) }
        resignToken = nil
        let wasRecording = recording != nil
        recording = nil
        held = []
        rejection = nil
        if wasRecording {
            model.hotKeys.resume()
            model.syncHotKeys()
        }
    }
}

struct ShortcutsSettings: View {
    @Bindable var settings: AppSettings
    let model: AppModel
    @State private var recorder: ShortcutRecorder

    init(settings: AppSettings, model: AppModel) {
        self.settings = settings
        self.model = model
        _recorder = State(initialValue: ShortcutRecorder(settings: settings, model: model))
    }

    private var sceneIDs: [UUID] { model.store.scenes.map(\.id) }

    var body: some View {
        let resolved = settings.shortcuts(sceneIDs: sceneIDs)
        let conflicts = ShortcutMap.conflicts(resolved)
        Form {
            Section {
                row("Scene Switcher", .switcher, resolved, conflicts,
                    detail: resolved[.switcher].map { "\($0.withShift) goes back" })
                row("Previous Scene", .previousScene, resolved, conflicts)
            } header: {
                Text("Switching")
            } footer: {
                Text("Hold the switcher's modifiers and press its key to step through scenes (add ⇧ to go back); let go to switch. Esc cancels.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section {
                if model.store.scenes.isEmpty {
                    Text("No scenes yet").foregroundStyle(.secondary)
                }
                ForEach(model.store.scenes) { scene in
                    row(scene.name, .scene(scene.id), resolved, conflicts)
                }
            } header: {
                Text("Scenes")
            } footer: {
                Text("Click a shortcut, then press the new keys. Esc cancels, Delete removes it. A shortcut you set stays with its scene; scenes you haven't set use ⌃⌥1 … ⌃⌥9 in menu order.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section {
                Toggle("Use Caps Lock as Hyper (⌃⌥⇧⌘)", isOn: Binding(
                    get: { settings.capsLockHyper },
                    set: { model.hyperKey.setEnabled($0) }
                ))
                Text("Hold Caps Lock for ⌃⌥⇧⌘ at once, here and in other apps, while Setpiece runs; it's Caps Lock again when Setpiece quits. Your Modifier Keys settings are left as they are.")
                    .font(.callout).foregroundStyle(.secondary)
                if case .blocked(let reason) = model.hyperKey.state {
                    Label(reason, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout).foregroundStyle(.orange)
                }
            } header: {
                Text("Hyper Key")
            }
            HStack {
                Spacer()
                Button("Restore Defaults") {
                    recorder.stop()
                    settings.resetShortcuts()
                }
                .disabled(settings.shortcutOverrides.isEmpty)
            }
        }
        .formStyle(.grouped)
        // The window fits its content; with many scenes the form scrolls instead.
        .frame(minHeight: 320, idealHeight: 480, maxHeight: 640)
        .onDisappear { recorder.stop() }
    }

    private func name(of target: ShortcutTarget) -> String {
        switch target {
        case .switcher: "Scene Switcher"
        case .previousScene: "Previous Scene"
        case .scene(let id): model.store.scenes.first { $0.id == id }?.name ?? "a deleted scene"
        }
    }

    @ViewBuilder
    private func row(_ title: String, _ target: ShortcutTarget, _ resolved: [ShortcutTarget: KeyCombo],
                     _ conflicts: [ShortcutTarget: [ShortcutTarget]], detail: String? = nil) -> some View {
        let isRecording = recorder.recording == target
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent(title) {
                HStack(spacing: 6) {
                    if let detail, !isRecording {
                        Text(detail).font(.callout).foregroundStyle(.secondary)
                    }
                    Button { recorder.toggle(target) } label: {
                        Text(label(for: target, resolved, recording: isRecording))
                            .monospacedDigit()
                            .frame(minWidth: 110)
                            .foregroundStyle(resolved[target] == nil && !isRecording ? .secondary : .primary)
                    }
                    .buttonStyle(.bordered)
                    .tint(isRecording ? .accentColor : nil)
                    .help(isRecording ? "Press the new shortcut. Esc cancels, Delete removes it." : "Click to record a shortcut")
                    Button {
                        recorder.stop()
                        settings.setShortcut(nil, for: target)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .opacity(resolved[target] == nil ? 0 : 1)
                    .disabled(resolved[target] == nil)
                    .help("Remove this shortcut")
                }
            }
            if isRecording, let rejection = recorder.rejection {
                Text(rejection).font(.callout).foregroundStyle(.orange)
            } else if let others = conflicts[target], !others.isEmpty {
                let names = ShortcutMap.targets(sceneIDs: sceneIDs).filter(others.contains).map(name(of:))
                Label("Also used by \(names.joined(separator: ", ")). Only one of them will work.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.orange)
            } else if model.hotKeyFailures.contains(target), let combo = resolved[target] {
                Label("macOS or another app already uses \(combo.description).", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.orange)
            }
        }
    }

    private func label(for target: ShortcutTarget, _ resolved: [ShortcutTarget: KeyCombo], recording: Bool) -> String {
        if recording {
            // Caps Lock as Hyper is held: the keys pressed with it get ⌃⌥⇧⌘.
            let held = model.hyperKey.isHeld ? recorder.held.union(.all) : recorder.held
            return held.isEmpty ? "Type Shortcut…" : held.symbols + "…"
        }
        return resolved[target]?.description ?? "None"
    }
}
