import AppKit
import OSLog
import SwiftUI

private let noteLog = Logger(subsystem: "dev.layoutkeeper.LayoutKeeper", category: "notes")

/// A note left on a scene for when you come back to it.
struct SceneNote: Codable, Equatable, Sendable {
    var text: String
    var createdAt: Date

    /// Trims the text; blank text means no note.
    init?(text: String, createdAt: Date = .now) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        self.text = trimmed
        self.createdAt = createdAt
    }
}

enum NotePolicy {
    /// A note shows when you come back to its scene: switching in from another
    /// scene (or from none), or waking it. Re-tidying the scene you're already in
    /// doesn't bring the note up again.
    static func shouldShow(note: SceneNote?, scene: UUID, activeBefore: UUID?, woke: Bool) -> Bool {
        guard note != nil else { return false }
        return ComingBack.isComingBack(scene: scene, activeBefore: activeBefore, woke: woke)
    }

    /// "left 5 minutes ago", for the card.
    static func age(of note: SceneNote, now: Date = .now) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return "Left " + formatter.localizedString(for: note.createdAt, relativeTo: now)
    }
}

// MARK: The card shown on coming back

/// A card at the top right of the screen with the note, and Done (the note won't
/// come back) or Keep (it shows again next time). Clicking it doesn't take focus
/// from the app you're in. It goes away by itself after a minute, keeping the note.
@MainActor
@Observable
final class NoteCardController {
    private(set) var sceneName = ""
    private(set) var note: SceneNote?
    @ObservationIgnored private var panel: NSPanel?
    @ObservationIgnored private var onDone: (() -> Void)?
    @ObservationIgnored private var autoClose: Task<Void, Never>?
    /// Hides or brings back the card when a full-screen app comes or goes.
    @ObservationIgnored private var spaceWatch: SpaceChangeWatcher?
    static let visibleFor: Duration = .seconds(60)

    var isShowing: Bool { note != nil }
    /// Where the card is while it's up, so the held-notifications card can sit below it.
    var frame: NSRect? { isShowing ? panel?.frame : nil }

    func show(_ note: SceneNote, sceneName: String, onDone: @escaping () -> Void) {
        self.note = note
        self.sceneName = sceneName
        self.onDone = onDone
        noteLog.notice("showing note for \(sceneName, privacy: .public)")
        let panel = self.panel ?? makePanel()
        self.panel = panel
        place(panel)
        // Out of the way of a full-screen app on its display, and back once it's left.
        FullScreenWindows.show(panel)
        if spaceWatch == nil {
            spaceWatch = SpaceChangeWatcher { [weak self] in
                guard let self, self.isShowing, let panel = self.panel else { return }
                FullScreenWindows.show(panel)
            }
        }
        autoClose?.cancel()
        autoClose = Task { [weak self] in
            try? await Task.sleep(for: Self.visibleFor)
            guard !Task.isCancelled else { return }
            self?.keep()
        }
    }

    /// Clears the note.
    func done() {
        noteLog.notice("note for \(self.sceneName, privacy: .public) done")
        let finish = onDone
        close()
        finish?()
    }

    /// Closes the card; the note stays for next time.
    func keep() { close() }

    private func close() {
        autoClose?.cancel()
        autoClose = nil
        note = nil
        onDone = nil
        panel?.orderOut(nil)
    }

    private func place(_ panel: NSPanel) {
        guard let host = panel.contentView else { return }
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens[0]
        let area = screen.visibleFrame
        panel.setFrame(NSRect(x: area.maxX - size.width - 16, y: area.maxY - size.height - 12,
                              width: size.width, height: size.height), display: true)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        let host = NSHostingView(rootView: NoteCard(controller: self))
        host.sizingOptions = [.intrinsicContentSize]
        panel.contentView = host
        PanelStyle.adopt(panel)
        return panel
    }
}

struct NoteCard: View {
    let controller: NoteCardController

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "note.text")
                Text("Note for \(controller.sceneName)").font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 12)
                if let note = controller.note {
                    Text(NotePolicy.age(of: note)).font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            Text(controller.note?.text ?? "")
                .font(.system(size: 13))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            HStack {
                Spacer()
                Button("Keep") { controller.keep() }
                    .help("Close; the note shows again next time")
                Button("Done") { controller.done() }
                    .keyboardShortcut(.defaultAction)
                    .help("Done with this note: it won't come back")
            }
        }
        .padding(14)
        .frame(width: 320)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.18)))
    }
}

// MARK: The editor for leaving a note

/// A small window for writing a note. It takes keyboard focus, so Setpiece
/// comes forward while it's open. `actionTitle` is "Save Note", or "Sleep" when
/// the note goes with putting the scene to sleep.
@MainActor
final class NoteEditorController {
    private var window: NSPanel?

    func open(sceneName: String, text: String, actionTitle: String,
              onSave: @escaping (String) -> Void) {
        close()
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 380, height: 200),
                            styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        panel.title = "Note for \(sceneName)"
        panel.titlebarAppearsTransparent = true
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.contentView = NSHostingView(rootView: NoteEditor(
            sceneName: sceneName, text: text, actionTitle: actionTitle,
            save: { [weak self] value in
                self?.close()
                onSave(value)
            },
            cancel: { [weak self] in self?.close() }))
        panel.center()
        PanelStyle.adopt(panel)
        window = panel
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.close()
        window = nil
    }
}

struct NoteEditor: View {
    let sceneName: String
    @State var text: String
    let actionTitle: String
    let save: (String) -> Void
    let cancel: () -> Void
    @FocusState private var focused: Bool

    init(sceneName: String, text: String, actionTitle: String,
         save: @escaping (String) -> Void, cancel: @escaping () -> Void) {
        self.sceneName = sceneName
        _text = State(initialValue: text)
        self.actionTitle = actionTitle
        self.save = save
        self.cancel = cancel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Done for now? Leave yourself a note for when you come back to \(sceneName).")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $text)
                .font(.system(size: 13))
                .focused($focused)
                .frame(minHeight: 80)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 6).fill(.background.opacity(0.6)))
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button(actionTitle) { save(text) }.keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 30)
        .padding(.bottom, 14)
        .frame(width: 380)
        .onAppear { focused = true }
    }
}
