import AppKit
import Darwin
import OSLog
import SwiftUI

private let sleepLog = Logger(subsystem: "dev.layoutkeeper.LayoutKeeper", category: "sleep")

/// What a sleeping scene had open when it was put to sleep. Restoring the
/// scene (waking it) relaunches these apps and puts back these windows, tabs
/// and documents, then clears this.
struct SleepState: Codable, Equatable, Sendable {
    var since: Date
    /// Apps that were running when the scene went to sleep, windows or not.
    var runningBundleIDs: [String]
    /// `DisplaySetup.key` of the display setup `layout` was taken on.
    var displayKey: String
    /// The scene's windows right before its apps quit.
    var layout: Layout
    /// Apps that were asked to quit but were still open afterwards (an unsaved document, say).
    var stillOpen: [String] = []
    /// Approximate memory the quit apps and their child processes were using.
    var freedBytes: UInt64 = 0
}

/// Which apps a sleep quits and what a wake restores. Pure, so tests cover the rules.
enum SleepPolicy {
    /// The scene's running regular apps, minus Setpiece itself, minus apps the
    /// active scene also uses when sleeping a different scene (they're in use there),
    static func appsToQuit(scene: [String], running: [HidePolicy.RunningApp],
                           activeSceneApps: Set<String>, sleepingActiveScene: Bool,
                           own: String?) -> [String] {
        let sceneApps = Set(scene)
        var seen = Set<String>()
        return running.compactMap { app in
            guard app.isRegular, sceneApps.contains(app.bundleID), app.bundleID != own,
                  seen.insert(app.bundleID).inserted else { return nil }
            if !sleepingActiveScene, activeSceneApps.contains(app.bundleID) { return nil }
            return app.bundleID
        }
    }

    /// The layout a restore should use. Awake, or asleep since a different display
    /// setup: the saved layout. Asleep on this setup: the windows open at sleep, plus
    /// saved windows of apps that had none visible then (a hidden app's windows can't
    /// be read), so a wake never brings back less than a plain restore would.
    static func layoutToRestore(_ scene: SavedScene, displayKey: String) -> Layout? {
        let saved = scene.layouts[displayKey]
        guard let sleep = scene.sleep, sleep.displayKey == displayKey, !sleep.layout.windows.isEmpty else {
            return saved
        }
        let appsAtSleep = Set(sleep.layout.windows.map(\.bundleID))
        var layout = sleep.layout
        layout.windows += (saved?.windows ?? []).filter { !appsAtSleep.contains($0.bundleID) }
        layout.frontmostBundleID = sleep.layout.frontmostBundleID ?? saved?.frontmostBundleID
        return layout
    }

    /// Apps a wake relaunches even with no saved window (a chat app with its window closed).
    static func appsToRelaunch(_ scene: SavedScene, windows: [WindowSnapshot]) -> [String] {
        guard let sleep = scene.sleep else { return [] }
        let withWindows = Set(windows.map(\.bundleID))
        return sleep.runningBundleIDs.filter { !withWindows.contains($0) }
    }

    /// Sum of `footprint` over `root` and every process descending from it.
    /// `parents` maps a pid to its parent pid.
    static func treeFootprint(root: pid_t, parents: [pid_t: pid_t], footprint: [pid_t: UInt64]) -> UInt64 {
        var children: [pid_t: [pid_t]] = [:]
        for (pid, parent) in parents where pid != parent { children[parent, default: []].append(pid) }
        var total: UInt64 = 0, stack = [root], seen = Set<pid_t>()
        while let pid = stack.popLast() {
            guard seen.insert(pid).inserted else { continue }
            total += footprint[pid] ?? 0
            stack += children[pid] ?? []
        }
        return total
    }
}

/// A countdown that runs once a second; `tick` returns true when it reaches zero.
struct SleepCountdown: Equatable, Sendable {
    static let seconds = 5
    private(set) var remaining = SleepCountdown.seconds

    mutating func tick() -> Bool {
        remaining = max(remaining - 1, 0)
        return remaining == 0
    }
}

/// Reading other processes' memory. Same-user processes only, which covers apps the user runs.
enum ProcessMemory {
    static func footprint(of pid: pid_t) -> UInt64 {
        var info = rusage_info_v2()
        let ok = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
            }
        }
        return ok == 0 ? info.ri_phys_footprint : 0
    }

    /// Footprint of each app and its child processes (Chrome's helpers, say), added up.
    static func total(of pids: [pid_t]) -> UInt64 {
        var all = [pid_t](repeating: 0, count: 8192)
        let count = Int(proc_listallpids(&all, Int32(all.count * MemoryLayout<pid_t>.size)))
        var parents: [pid_t: pid_t] = [:]
        var footprints: [pid_t: UInt64] = [:]
        for pid in all.prefix(max(count, 0)) where pid > 0 {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            if proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size {
                parents[pid] = pid_t(info.pbi_ppid)
            }
        }
        // Only measure processes under the apps being quit.
        for root in pids {
            var stack = [root]
            while let pid = stack.popLast() {
                guard footprints[pid] == nil else { continue }
                footprints[pid] = footprint(of: pid)
                stack += parents.filter { $0.value == pid && $0.key != pid }.map(\.key)
            }
        }
        return pids.reduce(0) { $0 + SleepPolicy.treeFootprint(root: $1, parents: parents, footprint: footprints) }
    }
}

/// Asks apps to quit the way the Quit menu item does, never forcibly: an app with
/// unsaved changes asks, and stays open if told to. Sleep and the Quit exit policy share it.
@MainActor
enum GracefulQuit {
    struct Outcome: Equatable, Sendable {
        var quit: [String] = []
        var stillOpen: [String] = []
        /// Approximate memory the quit apps and their child processes were using.
        var freedBytes: UInt64 = 0
    }

    /// Waits up to `wait` for the apps to finish quitting.
    static func run(_ apps: [String], wait: Duration = .seconds(10)) async -> Outcome {
        // Bundle IDs are read now: a terminated app's bundleIdentifier comes back nil.
        let running = apps.flatMap { id in NSRunningApplication.runningApplications(withBundleIdentifier: id).map { (id, $0) } }
        let memory = running.map { ProcessMemory.total(of: [$0.1.processIdentifier]) }
        // terminate(), never forceTerminate().
        running.forEach { $0.1.terminate() }
        let deadline = ContinuousClock.now + wait
        while running.contains(where: { !$0.1.isTerminated }), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(200))
        }
        let quitIndices = running.indices.filter { running[$0].1.isTerminated }
        return Outcome(
            quit: Array(Set(quitIndices.map { running[$0].0 })).sorted(),
            stillOpen: Array(Set(running.filter { !$0.1.isTerminated }.map(\.0))).sorted(),
            freedBytes: quitIndices.reduce(0) { $0 + memory[$1] })
    }
}

/// The countdown panel: "Sleeping RunCheck in 5", the apps that will quit, and
/// Cancel. Esc cancels too. Nothing quits until the count reaches zero.
@MainActor
@Observable
final class SleepCountdownController {
    private(set) var sceneName = ""
    /// The panel's headline: "Sleeping RunCheck", or "Switching to Writing" for an exit quit.
    private(set) var title = ""
    private(set) var apps: [String] = []
    private(set) var countdown: SleepCountdown?
    var isRunning: Bool { countdown != nil }

    @ObservationIgnored private var panel: NSPanel?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var escapeMonitor: Any?
    @ObservationIgnored private var onFinish: (() -> Void)?
    /// Called with `byUser`: true for Cancel, Esc and setpiece://cancel, false
    /// when a restore took over.
    @ObservationIgnored private var onCancel: ((Bool) -> Void)?

    func start(sceneName: String, title: String? = nil, apps: [String],
               onFinish: @escaping () -> Void, onCancel: @escaping (_ byUser: Bool) -> Void) {
        cancel(log: false)
        self.sceneName = sceneName
        self.title = title ?? "Sleeping \(sceneName)"
        self.apps = apps
        self.onFinish = onFinish
        self.onCancel = onCancel
        countdown = SleepCountdown()
        sleepLog.notice("countdown started for \(sceneName, privacy: .public): \(apps, privacy: .public)")
        show()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        escapeMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return }   // kVK_Escape
            MainActor.assumeIsolated { self?.cancel() }
        }
    }

    private func tick() {
        guard countdown?.tick() == true else { return }
        let finish = onFinish
        close()
        finish?()
    }

    /// Returns whether a countdown was running.
    @discardableResult
    func cancel(log: Bool = true, byUser: Bool = true) -> Bool {
        guard isRunning else { return false }
        if log { sleepLog.notice("countdown for \(self.sceneName, privacy: .public) cancelled") }
        let cancelled = onCancel
        close()
        if log { cancelled?(byUser) }
        return true
    }

    private func close() {
        countdown = nil
        onFinish = nil
        onCancel = nil
        timer?.invalidate()
        timer = nil
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        escapeMonitor = nil
        panel?.orderOut(nil)
    }

    private func show() {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        guard let host = panel.contentView else { return }
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens[0]
        let area = screen.visibleFrame
        panel.setFrame(NSRect(x: (area.midX - size.width / 2).rounded(), y: (area.midY - size.height / 2).rounded(),
                              width: size.width, height: size.height), display: true)
        panel.orderFrontRegardless()
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        panel.hidesOnDeactivate = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        let host = NSHostingView(rootView: SleepCountdownView(controller: self))
        host.sizingOptions = [.intrinsicContentSize]
        panel.contentView = host
        PanelStyle.adopt(panel)
        return panel
    }
}

struct SleepCountdownView: View {
    let controller: SleepCountdownController

    private var appNames: String {
        controller.apps.map { id in
            NSRunningApplication.runningApplications(withBundleIdentifier: id).first?.localizedName ?? id
        }.joined(separator: ", ")
    }

    var body: some View {
        HStack(spacing: 16) {
            Text("\(controller.countdown?.remaining ?? 0)")
                .font(.system(size: 34, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .frame(width: 48)
            VStack(alignment: .leading, spacing: 4) {
                Text(controller.title)
                    .font(.system(size: 15, weight: .semibold))
                Text("Quits \(appNames)")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .frame(maxWidth: 320, alignment: .leading)
            }
            Button("Cancel") { controller.cancel() }
                .keyboardShortcut(.cancelAction)
                .controlSize(.large)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(.white.opacity(0.18)))
        .fixedSize()
    }
}
