import Carbon.HIToolbox
import OSLog

/// What a registered shortcut asks for.
enum HotKeyAction: Equatable, Sendable {
    /// Restore the scene at this index (0-based) in the list the keys were
    /// registered for. Keys are re-registered whenever the scene list changes.
    case scene(Int)
    /// The switcher combo (forward) or the same with ⇧ (backwards): open the switcher, or step through it.
    case switcher(backwards: Bool)
    /// Back to the scene before this one.
    case previousScene
}

/// System-wide shortcuts through Carbon's RegisterEventHotKey, which needs no
/// Accessibility or Input Monitoring permission. Which keys do what comes from
/// `ShortcutMap` (Settings › Shortcuts); this only registers them.
@MainActor
final class HotKeys {
    var onPress: ((HotKeyAction) -> Void)?

    /// The default scene modifiers, ⌃⌥.
    nonisolated static let modifiers = ShortcutMap.sceneDefaultModifiers.rawValue
    nonisolated static let digitKeyCodes = ShortcutMap.digitKeyCodes

    struct Binding: Equatable, Sendable {
        var id: UInt32
        var keyCode: UInt32
        var modifiers: UInt32
        var label: String
        var action: HotKeyAction
        var target: ShortcutTarget
    }

    /// Carbon's ID for an action: a scene's index, or a fixed number past any index.
    nonisolated static func id(for action: HotKeyAction) -> UInt32 {
        switch action {
        case .scene(let index): UInt32(index)
        case .switcher(let backwards): backwards ? 1_000_001 : 1_000_000
        case .previousScene: 1_000_002
        }
    }

    /// The bindings for these live shortcuts, in registration order (switcher,
    /// previous scene, scenes in menu order). A combo already taken by an earlier
    /// binding is left out and its target returned in `skipped`.
    nonisolated static func bindings(for resolved: [ShortcutTarget: KeyCombo], sceneIDs: [UUID])
        -> (bindings: [Binding], skipped: [ShortcutTarget]) {
        var result: [Binding] = []
        var skipped: [ShortcutTarget] = []
        var taken = Set<KeyCombo>()
        func add(_ combo: KeyCombo, _ action: HotKeyAction, _ target: ShortcutTarget) {
            taken.insert(combo)
            result.append(Binding(id: Self.id(for: action), keyCode: combo.keyCode, modifiers: combo.modifiers.rawValue,
                                  label: combo.description, action: action, target: target))
        }
        for target in ShortcutMap.targets(sceneIDs: sceneIDs) {
            guard let combo = resolved[target] else { continue }
            // The switcher takes both of its combos or neither.
            let combos = ShortcutMap.occupied(by: target, combo: combo)
            guard taken.isDisjoint(with: combos) else { skipped.append(target); continue }
            switch target {
            case .switcher:
                add(combo, .switcher(backwards: false), target)
                add(combo.withShift, .switcher(backwards: true), target)
            case .previousScene:
                add(combo, .previousScene, target)
            case .scene(let id):
                guard let index = sceneIDs.firstIndex(of: id) else { continue }
                add(combo, .scene(index), target)
            }
        }
        return (result, skipped)
    }

    /// The default keys, for nine scenes: ⌃Tab / ⌃⇧Tab, ⌃⌥Z and ⌃⌥1 … ⌃⌥9.
    nonisolated static var bindings: [Binding] {
        let ids = (0..<9).map { _ in UUID() }
        return bindings(for: ShortcutMap.resolve([:], sceneIDs: ids), sceneIDs: ids).bindings
    }

    nonisolated static func action(for id: UInt32, in bindings: [Binding] = HotKeys.bindings) -> HotKeyAction? {
        bindings.first { $0.id == id }?.action
    }

    private static let signature: OSType = 0x4C4B_7079 // 'LKpy'

    private var refs: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?
    /// The bindings registered now (empty while suspended).
    private(set) var current: [Binding] = []
    /// What `register` was last asked for, to come back to after `suspend`.
    private var wanted: [Binding] = []
    private var failedTargets: [ShortcutTarget] = []
    private(set) var isSuspended = false

    /// Registers these bindings in place of the current ones; a no-op when they're
    /// the same as last time. Returns the targets whose keys couldn't be
    /// registered, e.g. because macOS or another app already owns that combination.
    @discardableResult
    func register(_ bindings: [Binding]) -> [ShortcutTarget] {
        if bindings == wanted, handler != nil || isSuspended { return failedTargets }
        wanted = bindings
        guard !isSuspended else { return failedTargets }
        return install()
    }

    /// While a shortcut is being recorded: Carbon would otherwise take the keys
    /// before the recorder sees them.
    func suspend() {
        isSuspended = true
        unregister()
    }

    @discardableResult
    func resume() -> [ShortcutTarget] {
        guard isSuspended else { return failedTargets }
        isSuspended = false
        return install()
    }

    private func install() -> [ShortcutTarget] {
        unregister()
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let installed = InstallEventHandler(GetEventDispatcherTarget(), hotKeyHandler, 1, &spec,
                                            Unmanaged.passUnretained(self).toOpaque(), &handler)
        if installed != noErr {
            Logger(subsystem: "dev.layoutkeeper.LayoutKeeper", category: "hotkeys")
                .error("InstallEventHandler failed: \(installed)")
        }
        var failed: [ShortcutTarget] = []
        for binding in wanted {
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: Self.signature, id: binding.id)
            if RegisterEventHotKey(binding.keyCode, binding.modifiers, id, GetEventDispatcherTarget(), 0, &ref) == noErr,
               let ref {
                refs.append(ref)
                current.append(binding)
            } else if !failed.contains(binding.target) {
                failed.append(binding.target)
            }
        }
        failedTargets = failed
        return failed
    }

    func unregister() {
        refs.forEach { UnregisterEventHotKey($0) }
        refs.removeAll()
        current.removeAll()
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }

    /// The action registered for this key and Carbon modifiers, nil if none. Nothing
    /// while a shortcut is being recorded (suspended), so the recorder gets the keys.
    func action(keyCode: UInt32, modifiers: UInt32) -> HotKeyAction? {
        isSuspended ? nil : Self.action(keyCode: keyCode, modifiers: modifiers, in: current)
    }

    nonisolated static func action(keyCode: UInt32, modifiers: UInt32, in bindings: [Binding]) -> HotKeyAction? {
        bindings.first { $0.keyCode == keyCode && $0.modifiers == modifiers }?.action
    }

    fileprivate func pressed(_ id: EventHotKeyID) {
        guard id.signature == Self.signature, let action = Self.action(for: id.id, in: current) else { return }
        onPress?(action)
    }
}

/// Carbon delivers hot key events on the main thread.
private func hotKeyHandler(_ next: EventHandlerCallRef?, _ event: EventRef?,
                           _ userData: UnsafeMutableRawPointer?) -> OSStatus {
    guard let event, let userData else { return OSStatus(eventNotHandledErr) }
    var id = EventHotKeyID()
    let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                   nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
    guard status == noErr else { return status }
    let address = UInt(bitPattern: userData)
    let hotKeyID = id
    MainActor.assumeIsolated {
        guard let pointer = UnsafeMutableRawPointer(bitPattern: address) else { return }
        Unmanaged<HotKeys>.fromOpaque(pointer).takeUnretainedValue().pressed(hotKeyID)
    }
    return noErr
}
