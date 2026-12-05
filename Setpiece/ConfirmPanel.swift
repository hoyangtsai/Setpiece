import AppKit
import SwiftUI

/// What a key does in a confirmation: Return or Enter confirms, Esc cancels.
enum ConfirmKey: Equatable, Sendable {
    case confirm, cancel

    static func action(keyCode: UInt16) -> ConfirmKey? {
        switch keyCode {
        case 36, 76: .confirm   // Return, Enter
        case 53: .cancel        // Esc
        default: nil
        }
    }
}

/// Where a confirmation sits: centred across the screen, a little above the middle,
/// as macOS places alerts.
enum ConfirmPlacement {
    static func frame(size: CGSize, screen: CGRect) -> CGRect {
        CGRect(x: (screen.midX - size.width / 2).rounded(),
               y: (screen.minY + screen.height * 0.6 - size.height / 2).rounded(),
               width: size.width, height: size.height)
    }
}

/// Asks "are you sure?" in front of everything and takes Return and Esc at once.
///
/// An NSAlert can't do that for Setpiece: it's a menu bar app, so it has to be
/// activated for its alert to come forward, and since macOS 14 activation is
/// cooperative. The app you're in can keep focus, leaving the alert behind its
/// windows and deaf to the keyboard. A non-activating panel becomes the key window
/// without Setpiece being activated (as the ⌃Tab switcher does), so it shows on
/// top and gets the keys while your app stays the active one.
@MainActor
final class ConfirmPanelController {
    private var panel: NSPanel?
    private var keyMonitor: Any?
    private var resignObserver: NSObjectProtocol?
    private var answer: ((Bool) -> Void)?

    var isShowing: Bool { panel?.isVisible ?? false }

    /// Shows the question and calls `done` once with true (confirmed) or false
    /// (cancelled, Esc, or clicking elsewhere). A question already showing is cancelled.
    /// With `showsCancel` false it's a notice: one button, which Return (or Esc) dismisses.
    func ask(title: String, message: String, confirmTitle: String, destructive: Bool,
             showsCancel: Bool = true, done: @escaping (Bool) -> Void) {
        finish(false)
        answer = done
        let view = ConfirmView(title: title, message: message, confirmTitle: confirmTitle,
                               destructive: destructive, showsCancel: showsCancel,
                               confirm: { [weak self] in self?.finish(true) },
                               cancel: { [weak self] in self?.finish(false) })
        let panel = KeyablePanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        // Above other apps' windows and the scene bar, as the switcher is.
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

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.panel,
                  let action = ConfirmKey.action(keyCode: event.keyCode) else { return event }
            self.finish(action == .confirm)
            return nil   // handled: no beep
        }
        // Clicking another window is a cancel: nothing is deleted without an answer,
        // and no question is left waiting behind you.
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: panel, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.finish(false) }
        }
    }

    private func finish(_ confirmed: Bool) {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        panel?.orderOut(nil)
        panel = nil
        let answer = self.answer
        self.answer = nil
        answer?(confirmed)
    }
}

/// An alert-like card: the app's icon, the question, its explanation, and
/// Cancel / the confirming button, which Return chooses.
private struct ConfirmView: View {
    let title: String
    let message: String
    let confirmTitle: String
    let destructive: Bool
    var showsCancel = true
    let confirm: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 56, height: 56)
            Text(title)
                .font(.headline)
                .multilineTextAlignment(.center)
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                if showsCancel {
                    Button(action: cancel) { Text("Cancel").frame(maxWidth: .infinity) }
                        .controlSize(.large)
                }
                Button(role: destructive ? .destructive : nil, action: confirm) {
                    Text(confirmTitle).frame(maxWidth: .infinity)
                }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                .tint(destructive ? .red : .accentColor)
            }
            .padding(.top, 4)
            Text(showsCancel ? "Return to \(confirmTitle.lowercased()) · Esc to cancel" : "Return or Esc to close")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(20)
        .frame(width: 280)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.18)))
    }
}
