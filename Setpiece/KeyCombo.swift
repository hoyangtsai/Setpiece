import AppKit
import Carbon.HIToolbox

/// A key plus modifiers, as Carbon's RegisterEventHotKey takes them. Pure value
/// type: encoding, display and validation are all testable without AppKit state.
struct KeyCombo: Hashable, Sendable, CustomStringConvertible {
    /// Carbon modifier bits (`controlKey`, `optionKey`, `shiftKey`, `cmdKey`), so
    /// `rawValue` goes straight to RegisterEventHotKey.
    struct Modifiers: OptionSet, Hashable, Sendable {
        let rawValue: UInt32
        init(rawValue: UInt32) { self.rawValue = rawValue & Self.all.rawValue }

        static let control = Modifiers(rawValue: UInt32(controlKey))
        static let option = Modifiers(rawValue: UInt32(optionKey))
        static let shift = Modifiers(rawValue: UInt32(shiftKey))
        static let command = Modifiers(rawValue: UInt32(cmdKey))
        static let all = Modifiers(unchecked: UInt32(controlKey | optionKey | shiftKey | cmdKey))

        private init(unchecked: UInt32) { rawValue = unchecked }

        /// Display order, as in macOS menus: ⌃⌥⇧⌘.
        static let ordered: [(Modifiers, symbol: String, name: String)] = [
            (.control, "⌃", "ctrl"), (.option, "⌥", "opt"), (.shift, "⇧", "shift"), (.command, "⌘", "cmd"),
        ]

        var symbols: String {
            Self.ordered.filter { contains($0.0) }.map(\.symbol).joined()
        }

        init(_ flags: NSEvent.ModifierFlags) {
            var m: Modifiers = []
            if flags.contains(.control) { m.insert(.control) }
            if flags.contains(.option) { m.insert(.option) }
            if flags.contains(.shift) { m.insert(.shift) }
            if flags.contains(.command) { m.insert(.command) }
            self = m
        }

        init(_ flags: CGEventFlags) {
            var m: Modifiers = []
            if flags.contains(.maskControl) { m.insert(.control) }
            if flags.contains(.maskAlternate) { m.insert(.option) }
            if flags.contains(.maskShift) { m.insert(.shift) }
            if flags.contains(.maskCommand) { m.insert(.command) }
            self = m
        }
    }

    var keyCode: UInt32
    var modifiers: Modifiers

    init(keyCode: UInt32, modifiers: Modifiers) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    /// "⌃⌥1", "⌃⇧Tab", "⌘F5".
    var description: String { modifiers.symbols + KeyNames.name(for: keyCode) }

    /// The same key with ⇧ added (the switcher's step-back key).
    var withShift: KeyCombo { KeyCombo(keyCode: keyCode, modifiers: modifiers.union(.shift)) }

    // MARK: Encoding

    /// What's kept in defaults: modifier names then the virtual key code,
    /// "ctrl+opt+18" for ⌃⌥1. Readable and writable with `defaults`.
    var encoded: String {
        (Modifiers.ordered.filter { modifiers.contains($0.0) }.map(\.name) + [String(keyCode)])
            .joined(separator: "+")
    }

    /// Parses `encoded`. Modifier names in any order and case; nil for anything else.
    init?(encoded: String) {
        let parts = encoded.lowercased().split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        guard let last = parts.last, let code = UInt32(last), code < 0x80 else { return nil }
        var mods: Modifiers = []
        for part in parts.dropLast() {
            guard let m = Modifiers.ordered.first(where: { $0.name == part })?.0, !mods.contains(m) else { return nil }
            mods.insert(m)
        }
        self.init(keyCode: code, modifiers: mods)
    }

    // MARK: Validation

    /// Keys that make a shortcut on their own (no modifier needed).
    static let functionKeyCodes: Set<UInt32> = Set(KeyNames.functionKeys.keys)

    /// Why this combo can't be a global shortcut, or nil if it can. A plain letter
    /// or ⇧+letter would take that key from every app, so ⌃, ⌥ or ⌘ is needed,
    /// except on F-keys.
    var problem: String? {
        if KeyNames.isModifierKey(keyCode) { return "Press a key along with the modifiers." }
        if modifiers.isDisjoint(with: [.control, .option, .command]) && !Self.functionKeyCodes.contains(keyCode) {
            return "Use ⌃, ⌥ or ⌘ with the key."
        }
        return nil
    }

    /// The switcher is held open by its modifiers and steps back with ⇧ added, so
    /// it needs ⌃, ⌥ or ⌘, and ⇧ can't be one of them.
    var switcherProblem: String? {
        if let problem { return problem }
        if modifiers == .all { return "Hyper (⌃⌥⇧⌘) includes ⇧, which steps backwards in the switcher; give it to a scene instead." }
        if modifiers.contains(.shift) { return "⇧ steps backwards in the switcher, so leave it out." }
        if modifiers.isDisjoint(with: [.control, .option, .command]) { return "The switcher needs ⌃, ⌥ or ⌘ to hold." }
        return nil
    }
}

/// Names for virtual key codes, US ANSI positions (Carbon hot keys are by
/// position, so on other layouts a letter's label can differ from its keycap).
enum KeyNames {
    static let functionKeys: [UInt32: String] = [
        UInt32(kVK_F1): "F1", UInt32(kVK_F2): "F2", UInt32(kVK_F3): "F3", UInt32(kVK_F4): "F4",
        UInt32(kVK_F5): "F5", UInt32(kVK_F6): "F6", UInt32(kVK_F7): "F7", UInt32(kVK_F8): "F8",
        UInt32(kVK_F9): "F9", UInt32(kVK_F10): "F10", UInt32(kVK_F11): "F11", UInt32(kVK_F12): "F12",
        UInt32(kVK_F13): "F13", UInt32(kVK_F14): "F14", UInt32(kVK_F15): "F15", UInt32(kVK_F16): "F16",
        UInt32(kVK_F17): "F17", UInt32(kVK_F18): "F18", UInt32(kVK_F19): "F19", UInt32(kVK_F20): "F20",
    ]

    static let names: [UInt32: String] = functionKeys.merging([
        UInt32(kVK_ANSI_A): "A", UInt32(kVK_ANSI_B): "B", UInt32(kVK_ANSI_C): "C", UInt32(kVK_ANSI_D): "D",
        UInt32(kVK_ANSI_E): "E", UInt32(kVK_ANSI_F): "F", UInt32(kVK_ANSI_G): "G", UInt32(kVK_ANSI_H): "H",
        UInt32(kVK_ANSI_I): "I", UInt32(kVK_ANSI_J): "J", UInt32(kVK_ANSI_K): "K", UInt32(kVK_ANSI_L): "L",
        UInt32(kVK_ANSI_M): "M", UInt32(kVK_ANSI_N): "N", UInt32(kVK_ANSI_O): "O", UInt32(kVK_ANSI_P): "P",
        UInt32(kVK_ANSI_Q): "Q", UInt32(kVK_ANSI_R): "R", UInt32(kVK_ANSI_S): "S", UInt32(kVK_ANSI_T): "T",
        UInt32(kVK_ANSI_U): "U", UInt32(kVK_ANSI_V): "V", UInt32(kVK_ANSI_W): "W", UInt32(kVK_ANSI_X): "X",
        UInt32(kVK_ANSI_Y): "Y", UInt32(kVK_ANSI_Z): "Z",
        UInt32(kVK_ANSI_0): "0", UInt32(kVK_ANSI_1): "1", UInt32(kVK_ANSI_2): "2", UInt32(kVK_ANSI_3): "3",
        UInt32(kVK_ANSI_4): "4", UInt32(kVK_ANSI_5): "5", UInt32(kVK_ANSI_6): "6", UInt32(kVK_ANSI_7): "7",
        UInt32(kVK_ANSI_8): "8", UInt32(kVK_ANSI_9): "9",
        UInt32(kVK_ANSI_Minus): "-", UInt32(kVK_ANSI_Equal): "=", UInt32(kVK_ANSI_LeftBracket): "[",
        UInt32(kVK_ANSI_RightBracket): "]", UInt32(kVK_ANSI_Backslash): "\\", UInt32(kVK_ANSI_Semicolon): ";",
        UInt32(kVK_ANSI_Quote): "'", UInt32(kVK_ANSI_Comma): ",", UInt32(kVK_ANSI_Period): ".",
        UInt32(kVK_ANSI_Slash): "/", UInt32(kVK_ANSI_Grave): "`",
        UInt32(kVK_ANSI_Keypad0): "Num0", UInt32(kVK_ANSI_Keypad1): "Num1", UInt32(kVK_ANSI_Keypad2): "Num2",
        UInt32(kVK_ANSI_Keypad3): "Num3", UInt32(kVK_ANSI_Keypad4): "Num4", UInt32(kVK_ANSI_Keypad5): "Num5",
        UInt32(kVK_ANSI_Keypad6): "Num6", UInt32(kVK_ANSI_Keypad7): "Num7", UInt32(kVK_ANSI_Keypad8): "Num8",
        UInt32(kVK_ANSI_Keypad9): "Num9", UInt32(kVK_ANSI_KeypadDecimal): "Num.",
        UInt32(kVK_ANSI_KeypadMultiply): "Num*", UInt32(kVK_ANSI_KeypadPlus): "Num+",
        UInt32(kVK_ANSI_KeypadMinus): "Num-", UInt32(kVK_ANSI_KeypadDivide): "Num/",
        UInt32(kVK_ANSI_KeypadEquals): "Num=", UInt32(kVK_ANSI_KeypadClear): "⌧", UInt32(kVK_ANSI_KeypadEnter): "⌤",
        UInt32(kVK_Tab): "Tab", UInt32(kVK_Space): "Space", UInt32(kVK_Return): "↩", UInt32(kVK_Escape): "⎋",
        UInt32(kVK_Delete): "⌫", UInt32(kVK_ForwardDelete): "⌦", UInt32(kVK_Home): "↖", UInt32(kVK_End): "↘",
        UInt32(kVK_PageUp): "⇞", UInt32(kVK_PageDown): "⇟", UInt32(kVK_LeftArrow): "←",
        UInt32(kVK_RightArrow): "→", UInt32(kVK_UpArrow): "↑", UInt32(kVK_DownArrow): "↓",
        UInt32(kVK_Help): "Help", UInt32(kVK_ISO_Section): "§",
    ]) { a, _ in a }

    static func name(for keyCode: UInt32) -> String {
        names[keyCode] ?? "Key \(keyCode)"
    }

    static let modifierKeyCodes: Set<UInt32> = [
        UInt32(kVK_Command), UInt32(kVK_RightCommand), UInt32(kVK_Shift), UInt32(kVK_RightShift),
        UInt32(kVK_Option), UInt32(kVK_RightOption), UInt32(kVK_Control), UInt32(kVK_RightControl),
        UInt32(kVK_CapsLock), UInt32(kVK_Function),
    ]

    static func isModifierKey(_ keyCode: UInt32) -> Bool { modifierKeyCodes.contains(keyCode) }
}

// MARK: - What a shortcut is for

/// Something a user can give a shortcut to. `storageKey` is its key in the
/// `shortcuts` defaults dictionary, so never change one.
enum ShortcutTarget: Hashable, Sendable {
    case switcher
    case previousScene
    case scene(UUID)

    var storageKey: String {
        switch self {
        case .switcher: "switcher"
        case .previousScene: "previousScene"
        case .scene(let id): "scene." + id.uuidString
        }
    }

    init?(storageKey: String) {
        switch storageKey {
        case "switcher": self = .switcher
        case "previousScene": self = .previousScene
        default:
            guard storageKey.hasPrefix("scene."), let id = UUID(uuidString: String(storageKey.dropFirst(6)))
            else { return nil }
            self = .scene(id)
        }
    }
}

/// How the saved choices and the defaults combine into the keys that are live.
///
/// - Defaults are today's keys: ⌃Tab (⌃⇧Tab back) for the switcher, ⌃⌥Z for the
///   previous scene, and ⌃⌥1 … ⌃⌥9 for the first nine scenes *in menu order*.
/// - A key recorded (or cleared) for a scene is kept by the scene's id, so it stays
///   with that scene when others are added, deleted or moved. Scenes never given
///   a key keep the positional default.
/// - A default gives way to a recorded choice: if you record ⌃⌥1 for the third
///   scene, the first scene loses its default ⌃⌥1 instead of the two clashing.
/// - Two recorded choices can still clash; `conflicts` finds them for the warning,
///   and `bindings` registers only the first (switcher, previous scene, then scenes
///   in menu order).
enum ShortcutMap {
    static let sceneDefaultModifiers: KeyCombo.Modifiers = [.control, .option]
    /// Virtual key codes of the number row, which aren't in numeric order.
    static let digitKeyCodes: [UInt32] = [
        UInt32(kVK_ANSI_1), UInt32(kVK_ANSI_2), UInt32(kVK_ANSI_3),
        UInt32(kVK_ANSI_4), UInt32(kVK_ANSI_5), UInt32(kVK_ANSI_6),
        UInt32(kVK_ANSI_7), UInt32(kVK_ANSI_8), UInt32(kVK_ANSI_9),
    ]
    static let defaultSwitcher = KeyCombo(keyCode: UInt32(kVK_Tab), modifiers: .control)
    static let defaultPreviousScene = KeyCombo(keyCode: UInt32(kVK_ANSI_Z), modifiers: [.control, .option])

    /// What a stored override says: `.some(nil)` is "deliberately no shortcut".
    typealias Overrides = [ShortcutTarget: KeyCombo?]

    /// Decodes the defaults dictionary: "" means none, unreadable entries are ignored
    /// (so they fall back to the default), and a switcher combo it can't use too.
    static func overrides(from stored: [String: String]) -> Overrides {
        var result: Overrides = [:]
        for (key, value) in stored {
            guard let target = ShortcutTarget(storageKey: key) else { continue }
            if value.isEmpty { result[target] = .some(nil); continue }
            guard let combo = KeyCombo(encoded: value) else { continue }
            let problem = target == .switcher ? combo.switcherProblem : combo.problem
            if problem == nil { result[target] = .some(combo) }
        }
        return result
    }

    static func encode(_ overrides: Overrides) -> [String: String] {
        Dictionary(uniqueKeysWithValues: overrides.map { ($0.key.storageKey, $0.value?.encoded ?? "") })
    }

    /// Every target, in registration order: switcher, previous scene, then scenes.
    static func targets(sceneIDs: [UUID]) -> [ShortcutTarget] {
        [.switcher, .previousScene] + sceneIDs.map(ShortcutTarget.scene)
    }

    static func defaultCombo(for target: ShortcutTarget, sceneIDs: [UUID]) -> KeyCombo? {
        switch target {
        case .switcher: return defaultSwitcher
        case .previousScene: return defaultPreviousScene
        case .scene(let id):
            guard let i = sceneIDs.firstIndex(of: id), i < digitKeyCodes.count else { return nil }
            return KeyCombo(keyCode: digitKeyCodes[i], modifiers: sceneDefaultModifiers)
        }
    }

    /// Every key combination a target takes: the switcher takes its combo and the
    /// same with ⇧ (step back).
    static func occupied(by target: ShortcutTarget, combo: KeyCombo) -> [KeyCombo] {
        target == .switcher ? [combo, combo.withShift] : [combo]
    }

    /// The live combo for each target that has one. Overrides for scenes that no
    /// longer exist are ignored.
    static func resolve(_ overrides: Overrides, sceneIDs: [UUID]) -> [ShortcutTarget: KeyCombo] {
        let targets = targets(sceneIDs: sceneIDs)
        var result: [ShortcutTarget: KeyCombo] = [:]
        var claimed = Set<KeyCombo>()
        for target in targets {
            if let chosen = overrides[target], let combo = chosen {
                result[target] = combo
                claimed.formUnion(occupied(by: target, combo: combo))
            }
        }
        for target in targets where overrides[target] == nil {
            guard let combo = defaultCombo(for: target, sceneIDs: sceneIDs),
                  claimed.isDisjoint(with: occupied(by: target, combo: combo)) else { continue }
            result[target] = combo
        }
        return result
    }

    /// For each target whose keys are also another target's, those other targets.
    static func conflicts(_ resolved: [ShortcutTarget: KeyCombo]) -> [ShortcutTarget: [ShortcutTarget]] {
        var owners: [KeyCombo: [ShortcutTarget]] = [:]
        for (target, combo) in resolved {
            for c in occupied(by: target, combo: combo) { owners[c, default: []].append(target) }
        }
        var result: [ShortcutTarget: Set<ShortcutTarget>] = [:]
        for list in owners.values where list.count > 1 {
            for t in list { result[t, default: []].formUnion(list.filter { $0 != t }) }
        }
        return result.mapValues { Array($0) }
    }

    /// The other target already using a combo about to be given to `target`, if any.
    static func conflict(recording combo: KeyCombo, for target: ShortcutTarget,
                         in resolved: [ShortcutTarget: KeyCombo], sceneIDs: [UUID]) -> ShortcutTarget? {
        let wanted = Set(occupied(by: target, combo: combo))
        return targets(sceneIDs: sceneIDs).first { other in
            guard other != target, let theirs = resolved[other] else { return false }
            return !wanted.isDisjoint(with: occupied(by: other, combo: theirs))
        }
    }
}

// MARK: - Recording

/// What a key pressed in a recorder means. Esc and Delete alone cancel and clear;
/// anything else is a candidate shortcut.
enum RecorderInput: Equatable {
    case cancel
    case clear
    case record(KeyCombo)
    /// Not usable; the reason is shown and recording continues.
    case rejected(String)

    static func interpret(keyCode: UInt32, modifiers: KeyCombo.Modifiers, forSwitcher: Bool) -> RecorderInput {
        if modifiers.isEmpty {
            if keyCode == UInt32(kVK_Escape) { return .cancel }
            if keyCode == UInt32(kVK_Delete) || keyCode == UInt32(kVK_ForwardDelete) { return .clear }
        }
        let combo = KeyCombo(keyCode: keyCode, modifiers: modifiers)
        if let problem = forSwitcher ? combo.switcherProblem : combo.problem { return .rejected(problem) }
        return .record(combo)
    }
}

// MARK: - Hold to switch

/// The held-modifier switcher, as a state machine: it opens holding the
/// switcher's modifiers, and commits as soon as any of them is let go (once one
/// is up, the combo can't be pressed again anyway). Esc cancels. Works for any
/// modifiers, not just ⌃.
struct SwitcherHold: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        case idle
        case holding(KeyCombo.Modifiers)
    }
    enum Outcome: Equatable, Sendable { case commit, cancel }

    private(set) var phase: Phase = .idle

    /// Shift is ignored: it only picks the direction.
    static func isHeld(_ held: KeyCombo.Modifiers, required: KeyCombo.Modifiers) -> Bool {
        let required = required.subtracting(.shift)
        return !required.isEmpty && held.isSuperset(of: required)
    }

    mutating func open(holding modifiers: KeyCombo.Modifiers) {
        phase = .holding(modifiers.subtracting(.shift))
    }

    /// Feed the current modifier state; `.commit` when the hold has ended.
    mutating func update(held: KeyCombo.Modifiers) -> Outcome? {
        guard case .holding(let required) = phase, !Self.isHeld(held, required: required) else { return nil }
        phase = .idle
        return .commit
    }

    mutating func escape() -> Outcome? {
        guard case .holding = phase else { return nil }
        phase = .idle
        return .cancel
    }

    mutating func reset() { phase = .idle }
}
