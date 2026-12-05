import AppKit
import SwiftUI

/// What the prompt's text field holds, and why it was refused, shared by the panel
/// (which reads it on Return) and its view.
@MainActor
@Observable
final class PromptState {
    var text = ""
    var error: String?
}

/// Asks for one line of text (a site's address) in front of everything, taking the
/// keyboard at once. Built like `ConfirmPanelController`, for the same reason: an
/// NSAlert from a menu bar app needs Setpiece activated to come forward, and
/// since macOS 14 activation is cooperative, so it could open behind the app you're
/// in and not get your typing. A non-activating panel becomes the key window without
/// activating Setpiece, so the text field takes the keys while your app stays active.
@MainActor
final class TextPromptController {
    private var panel: NSPanel?
    private var keyMonitor: Any?
    private var resignObserver: NSObjectProtocol?
    private var state = PromptState()
    private var validate: ((String) -> String?)?
    private var answer: ((String?) -> Void)?

    var isShowing: Bool { panel?.isVisible ?? false }

    /// Shows the prompt and calls `done` once: with the text when Return or the confirm
    /// button is pressed and `validate` returns no error (an error shows under the field
    /// and the prompt stays), or with nil on Cancel, Esc, or clicking elsewhere.
    func ask(title: String, message: String, placeholder: String, confirmTitle: String,
             validate: @escaping (String) -> String?, done: @escaping (String?) -> Void) {
        finish(nil)
        state = PromptState()
        self.validate = validate
        answer = done
        let view = PromptView(state: state, title: title, message: message, placeholder: placeholder,
                              confirmTitle: confirmTitle,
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
        // Put the caret in the field now, rather than waiting for SwiftUI's focus to settle.
        if let field = Self.textField(in: host) { panel.makeFirstResponder(field) }

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.panel,
                  let action = ConfirmKey.action(keyCode: event.keyCode) else { return event }
            // Return or Esc while an input method is composing belongs to the input method.
            if let editor = self.panel?.firstResponder as? NSTextView, editor.hasMarkedText() { return event }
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
        if let error = validate?(state.text) {
            state.error = error
            NSSound.beep()
            return
        }
        finish(state.text)
    }

    private func finish(_ text: String?) {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        panel?.orderOut(nil)
        panel = nil
        let answer = self.answer
        self.answer = nil
        validate = nil
        answer?(text)
    }

    private static func textField(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.isEditable { return field }
        for sub in view.subviews { if let field = textField(in: sub) { return field } }
        return nil
    }
}

private struct PromptView: View {
    @Bindable var state: PromptState
    let title: String
    let message: String
    let placeholder: String
    let confirmTitle: String
    let confirm: () -> Void
    let cancel: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 48, height: 48)
            Text(title)
                .font(.headline)
                .multilineTextAlignment(.center)
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            TextField(placeholder, text: $state.text)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onChange(of: state.text) { state.error = nil }
            if let error = state.error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Button(action: cancel) { Text("Cancel").frame(maxWidth: .infinity) }
                    .controlSize(.large)
                Button(action: confirm) { Text(confirmTitle).frame(maxWidth: .infinity) }
                    .controlSize(.large)
                    .buttonStyle(.borderedProminent)
            }
            .padding(.top, 4)
            Text("Return to \(confirmTitle.lowercased()) · Esc to cancel")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(20)
        .frame(width: 320)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.18)))
        .onAppear { focused = true }
    }
}

/// Bringing an Open panel forward from a menu bar app. An NSOpenPanel can't be made
/// non-activating like the prompt (it runs out of process and needs its app active
/// to take the keyboard), so this asks for activation and, in case the app you're
/// in keeps it (activation is cooperative since macOS 14), lifts the panel above
/// normal windows and orders it front anyway: it's visible on top, and one click on
/// it activates Setpiece.
///
/// It runs modeless (`begin`), not `runModal`: a modal loop started from a Swift
/// task or a main-queue block would stall the main queue (and the scene bar) until
/// the panel closes.
@MainActor
enum FrontOpenPanel {
    static func show(_ panel: NSOpenPanel, done: @escaping @MainActor ([URL]) -> Void) {
        NSApp.activate()
        panel.level = .modalPanel
        panel.begin { response in
            MainActor.assumeIsolated { done(response == .OK ? panel.urls : []) }
        }
        panel.level = .modalPanel
        panel.orderFrontRegardless()
        panel.makeKey()
    }
}
