import AppKit
import ApplicationServices

/// Watches every regular app for window lifecycle events with one AXObserver per
/// process.
@MainActor
final class WindowObserver {
    struct Event: Sendable {
        var pid: pid_t
        var notification: String
    }

    static let notifications = [
        kAXWindowCreatedNotification,
        kAXWindowMiniaturizedNotification,
        kAXWindowDeminiaturizedNotification,
        kAXFocusedWindowChangedNotification,
    ]

    /// Moves and resizes, watched only while learning layouts is on. They go to
    /// `onMove`, never to `onEvent` or `nextEvent`, so restore and tidying see the
    /// same events as without them.
    static let moveNotifications = [
        kAXWindowMovedNotification,
        kAXWindowResizedNotification,
    ]

    var onEvent: ((Event) -> Void)?
    var onMove: ((pid_t) -> Void)?
    /// Whether every observed app also reports window moves and resizes.
    var watchesMoves = false {
        didSet {
            guard watchesMoves != oldValue else { return }
            for (pid, observer) in observers { setMoves(watchesMoves, on: observer, pid: pid) }
        }
    }

    private var observers: [pid_t: AXObserver] = [:]
    private var waiters: [UUID: (pid: pid_t, continuation: CheckedContinuation<Void, Never>)] = [:]
    private var workspaceTokens: [NSObjectProtocol] = []

    func start() {
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            observe(app.processIdentifier)
        }
        let center = NSWorkspace.shared.notificationCenter
        workspaceTokens = [
            center.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      app.activationPolicy == .regular else { return }
                let pid = app.processIdentifier
                MainActor.assumeIsolated { self?.observe(pid) }
            },
            center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                let pid = app.processIdentifier
                MainActor.assumeIsolated { self?.stopObserving(pid) }
            },
        ]
    }

    func observe(_ pid: pid_t) {
        guard observers[pid] == nil, pid != ProcessInfo.processInfo.processIdentifier else { return }
        var observer: AXObserver?
        guard AXObserverCreate(pid, windowObserverCallback, &observer) == .success, let observer else { return }
        let app = AX.application(pid)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        for name in Self.notifications {
            // Fails harmlessly for apps that don't post a given notification.
            AXObserverAddNotification(observer, app, name as CFString, refcon)
        }
        if watchesMoves { setMoves(true, on: observer, pid: pid) }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        observers[pid] = observer
    }

    private func setMoves(_ on: Bool, on observer: AXObserver, pid: pid_t) {
        let app = AX.application(pid)
        for name in Self.moveNotifications {
            if on {
                AXObserverAddNotification(observer, app, name as CFString, Unmanaged.passUnretained(self).toOpaque())
            } else {
                AXObserverRemoveNotification(observer, app, name as CFString)
            }
        }
    }

    func stopObserving(_ pid: pid_t) {
        guard let observer = observers.removeValue(forKey: pid) else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        resumeWaiters(for: pid)
    }

    /// Suspends until the app posts any watched event, or `timeout` passes.
    func nextEvent(from pid: pid_t, timeout: Duration) async {
        let id = UUID()
        await withCheckedContinuation { continuation in
            waiters[id] = (pid, continuation)
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: timeout)
                self?.waiters.removeValue(forKey: id)?.continuation.resume()
            }
        }
    }

    fileprivate func handle(pid: pid_t, notification: String) {
        if Self.moveNotifications.contains(notification) {
            onMove?(pid)
            return
        }
        onEvent?(Event(pid: pid, notification: notification))
        resumeWaiters(for: pid)
    }

    private func resumeWaiters(for pid: pid_t) {
        for (id, waiter) in waiters where waiter.pid == pid {
            waiters.removeValue(forKey: id)
            waiter.continuation.resume()
        }
    }
}

/// AX delivers on the run loop the source was added to: the main one.
private func windowObserverCallback(_ observer: AXObserver, _ element: AXUIElement,
                                    _ notification: CFString, _ refcon: UnsafeMutableRawPointer?) {
    guard let refcon else { return }
    // Pass only Sendable values into the main-actor closure.
    let name = notification as String
    let address = UInt(bitPattern: refcon)
    var pid: pid_t = 0
    AXUIElementGetPid(element, &pid)
    MainActor.assumeIsolated {
        guard let pointer = UnsafeMutableRawPointer(bitPattern: address) else { return }
        Unmanaged<WindowObserver>.fromOpaque(pointer).takeUnretainedValue()
            .handle(pid: pid, notification: name)
    }
}
