import AppKit
import OSLog
import SwiftUI

private let switcherLog = Logger(subsystem: "dev.layoutkeeper.LayoutKeeper", category: "switcher")

/// Which scene the ⌃Tab switcher has selected. Opens on the scene after the
/// active one (before it for ⌃⇧Tab), so a quick ⌃Tab moves one tab along the
/// scene bar, and wraps at both ends.
struct SwitcherState: Equatable, Sendable {
    let count: Int
    private(set) var selection: Int

    /// nil when there are no scenes to switch between.
    init?(count: Int, activeIndex: Int?, backwards: Bool = false) {
        guard count > 0 else { return nil }
        self.count = count
        // With no active scene, forward starts at the first scene and backwards at the last.
        guard let activeIndex, (0..<count).contains(activeIndex) else {
            selection = backwards ? count - 1 : 0
            return
        }
        selection = activeIndex
        step(backwards: backwards)
    }

    mutating func step(backwards: Bool) {
        selection = (selection + (backwards ? count - 1 : 1)) % count
    }
}

extension SwitcherState {
    /// A switcher with `index` selected, as when a tile is clicked.
    init?(count: Int, selecting index: Int) {
        guard (0..<count).contains(index) else { return nil }
        self.init(count: count, activeIndex: (index + count - 1) % count)
    }
}

/// Keys the sticky switcher (opened from a Shortcut) answers to.
enum SwitcherKey: Equatable {
    case step(backwards: Bool)
    case commit
    case cancel

    static func action(keyCode: UInt16, shift: Bool) -> SwitcherKey? {
        switch keyCode {
        case 48: .step(backwards: shift)        // Tab, ⇧Tab
        case 124, 125: .step(backwards: false)  // → ↓
        case 123, 126: .step(backwards: true)   // ← ↑
        case 36, 76: .commit                    // Return, Enter
        case 53: .cancel                        // Esc
        default: nil
        }
    }
}

/// A borderless panel that can take the keyboard when asked (the sticky switcher).
final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// The active scene and the one before it, for ⌃⌥Z.
struct SceneHistory: Equatable, Sendable {
    var current: UUID?
    var previous: UUID?

    /// Restoring the scene that's already active leaves `previous` alone,
    /// so ⌃⌥Z still goes back after re-tidying the current scene.
    mutating func enter(_ id: UUID) {
        guard id != current else { return }
        previous = current
        current = id
    }

    /// The scene to go back to, if it still exists.
    func previousScene(among ids: [UUID]) -> UUID? {
        guard let previous, ids.contains(previous) else { return nil }
        return previous
    }
}

/// Hold the switcher's modifiers (⌃ by default), tap its key (Tab) to step through
/// scenes, with ⇧ to step back, let go to switch; Esc cancels. Carbon only reports
/// presses, so while the panel is up a timer feeds the modifier state to
/// `SwitcherHold`, which says when the hold has ended.
@MainActor
@Observable
final class SceneSwitcher {
    private(set) var state: SwitcherState?
    @ObservationIgnored private let model: AppModel
    @ObservationIgnored private var panel: NSPanel?
    @ObservationIgnored private var releaseTimer: Timer?
    @ObservationIgnored private var escapeMonitor: Any?
    /// Opened from a Shortcut, with no ⌃ held: the panel takes the keyboard and
    /// stays up until Return, a click or Esc.
    @ObservationIgnored private(set) var isSticky = false
    @ObservationIgnored private var keyMonitor: Any?
    @ObservationIgnored private var appBefore: NSRunningApplication?
    /// The modifiers of the switcher's shortcut, set when the shortcuts are registered.
    @ObservationIgnored var holdModifiers: KeyCombo.Modifiers = ShortcutMap.defaultSwitcher.modifiers
    @ObservationIgnored private var hold = SwitcherHold()

    init(model: AppModel) {
        self.model = model
    }

    /// The switcher's shortcut (⌃Tab), or it with ⇧: open the switcher, or move the selection if it's open.
    func step(backwards: Bool) {
        if state != nil {
            state?.step(backwards: backwards)
            switcherLog.notice("step → \(self.selectedName, privacy: .public)")
            return
        }
        let scenes = model.store.scenes
        let active = scenes.firstIndex { $0.id == model.activeSceneID }
        guard let opened = SwitcherState(count: scenes.count, activeIndex: active, backwards: backwards) else { return }
        state = opened
        hold.open(holding: holdModifiers)
        switcherLog.notice("open on \(self.selectedName, privacy: .public); active \(active.map { scenes[$0].name } ?? "none", privacy: .public)")
        show()
        // A quick ⌃Tab can end before the panel is up: check right away.
        checkRelease()
    }

    /// "Open Scene Switcher": the switcher without ⌃ held. Tab or → moves on,
    /// ⇧Tab or ← moves back, Return or a click switches, Esc cancels and goes back
    /// to the app that was in front. Returns false when there are no scenes.
    @discardableResult
    func openSticky() -> Bool {
        if state != nil { return true }
        let scenes = model.store.scenes
        let active = scenes.firstIndex { $0.id == model.activeSceneID }
        guard let opened = SwitcherState(count: scenes.count, activeIndex: active) else { return false }
        state = opened
        isSticky = true
        appBefore = NSWorkspace.shared.frontmostApplication
        switcherLog.notice("open (sticky) on \(self.selectedName, privacy: .public)")
        show()
        NSApp.activate()
        panel?.makeKey()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let action = SwitcherKey.action(keyCode: event.keyCode, shift: event.modifierFlags.contains(.shift))
            else { return event }
            switch action {
            case .step(let backwards): self.state?.step(backwards: backwards)
            case .commit: self.commit()
            case .cancel: self.cancel()
            }
            return nil   // handled: don't beep or pass it on
        }
        return true
    }

    /// A click on a tile switches to it.
    func choose(_ index: Int) {
        guard state != nil, index < model.store.scenes.count else { return }
        state = SwitcherState(count: model.store.scenes.count, selecting: index)
        commit()
    }

    private func checkRelease() {
        guard state != nil, !isSticky else { return }
        let held = KeyCombo.Modifiers(CGEventSource.flagsState(.combinedSessionState))
        if hold.update(held: held) == .commit { commit() }
    }

    private var selectedName: String {
        guard let i = state?.selection, i < model.store.scenes.count else { return "?" }
        return model.store.scenes[i].name
    }

    nonisolated static func isControlHeld(_ flags: CGEventFlags) -> Bool {
        SwitcherHold.isHeld(KeyCombo.Modifiers(flags), required: .control)
    }

    private func commit() {
        guard let state else { return }
        let scenes = model.store.scenes
        switcherLog.notice("switch to \(self.selectedName, privacy: .public)")
        close()
        guard state.selection < scenes.count else { return }
        model.restore(scenes[state.selection])
    }

    func cancel() {
        switcherLog.notice("cancelled")
        let back = isSticky ? appBefore : nil
        close()
        back?.activate()
    }

    private func show() {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        guard let host = panel.contentView else { return }
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        // The display with the pointer, like the system's ⌘Tab.
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens[0]
        let area = screen.visibleFrame
        panel.setFrame(NSRect(x: (area.midX - size.width / 2).rounded(), y: (area.midY - size.height / 2).rounded(),
                              width: size.width, height: size.height), display: true)
        panel.orderFrontRegardless()
        guard !isSticky else { return }

        releaseTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkRelease() }
        }
        // Global monitors see other apps' keys (Setpiece never becomes key here);
        // this needs the Accessibility access restore already relies on.
        escapeMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return }   // kVK_Escape
            MainActor.assumeIsolated { self?.cancel() }
        }
    }

    private func close() {
        state = nil
        hold.reset()
        releaseTimer?.invalidate()
        releaseTimer = nil
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        escapeMonitor = nil
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        isSticky = false
        appBefore = nil
        panel?.orderOut(nil)
    }

    private func makePanel() -> NSPanel {
        let panel = KeyablePanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        panel.hidesOnDeactivate = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        let host = NSHostingView(rootView: SwitcherView(model: model, switcher: self))
        host.sizingOptions = [.intrinsicContentSize]
        panel.contentView = host
        PanelStyle.adopt(panel)
        return panel
    }
}

struct SwitcherView: View {
    let model: AppModel
    let switcher: SceneSwitcher

    var body: some View {
        HStack(spacing: 8) {
            ForEach(Array(model.store.scenes.enumerated()), id: \.element.id) { index, scene in
                let selected = index == switcher.state?.selection
                VStack(spacing: 8) {
                    SceneGlyph(scene: scene, size: 30)
                        .frame(width: 72, height: 72)
                        .foregroundStyle(tileForeground(scene.color, selected: selected))
                        .background(RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(tileFill(scene.color, selected: selected)))
                    Text(scene.name)
                        .font(.system(size: 12, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? .primary : .secondary)
                        .lineLimit(1)
                        .frame(maxWidth: 88)
                }
                .padding(6)
                .contentShape(Rectangle())
                .onTapGesture { switcher.choose(index) }
            }
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(.white.opacity(0.18)))
        .fixedSize()
    }

    /// Untinted tiles as before; a scene's colour fills its tile when selected and
    /// tints its glyph on a light wash of it when not.
    private func tileForeground(_ color: SceneColor?, selected: Bool) -> AnyShapeStyle {
        if let color { return AnyShapeStyle(selected ? color.onFill : color.color) }
        return selected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary)
    }

    private func tileFill(_ color: SceneColor?, selected: Bool) -> AnyShapeStyle {
        if let color { return AnyShapeStyle(selected ? color.color : color.color.opacity(0.16)) }
        return selected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.primary.opacity(0.07))
    }
}

/// A scene's icon, or its initial when it has none. Shared by the scene bar and the switcher.
struct SceneGlyph: View {
    let scene: SavedScene
    var size: CGFloat = 14

    var body: some View {
        if let symbol = scene.symbol {
            Image(systemName: symbol).font(.system(size: size, weight: .medium))
        } else {
            Text(scene.name.prefix(1).uppercased())
                .font(.system(size: size + 1, weight: .semibold, design: .rounded))
        }
    }
}

/// The colours a scene can be tinted with, like macOS's accent and tag colours. Saved by
/// `rawValue` (a stable name, never RGB), and drawn with the system colours, which adapt
/// to light and dark mode.
enum SceneColor: String, CaseIterable, Sendable {
    case red, orange, yellow, green, mint, teal, blue, indigo, purple, pink, brown, gray

    /// The name in the Colour menu.
    var name: String { self == .gray ? "Grey" : rawValue.capitalized }

    var nsColor: NSColor {
        switch self {
        case .red: .systemRed
        case .orange: .systemOrange
        case .yellow: .systemYellow
        case .green: .systemGreen
        case .mint: .systemMint
        case .teal: .systemTeal
        case .blue: .systemBlue
        case .indigo: .systemIndigo
        case .purple: .systemPurple
        case .pink: .systemPink
        case .brown: .systemBrown
        case .gray: .systemGray
        }
    }

    var color: Color { Color(nsColor: nsColor) }

    /// The light colours, where white text on a solid fill is hard to read: they get dark text.
    var prefersDarkText: Bool { [.yellow, .orange, .green, .mint].contains(self) }

    /// Text and glyphs drawn on a solid fill of this colour (an active tab, a selected tile).
    var onFill: Color { prefersDarkText ? .black.opacity(0.85) : .white }

    /// A dot of the colour, for the Colour menu and an untinted icon's menu item.
    /// Not a template image, so the menu keeps its colour.
    var swatch: NSImage {
        let image = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            self.nsColor.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5)).fill()
            return true
        }
        image.isTemplate = false
        return image
    }

    /// The scene's icon tinted with the colour for its menu item, or a swatch when it has none.
    func menuIcon(symbol: String?) -> NSImage {
        guard let symbol,
              let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
                    .applying(NSImage.SymbolConfiguration(paletteColors: [nsColor])))
        else { return swatch }
        image.isTemplate = false
        return image
    }
}
