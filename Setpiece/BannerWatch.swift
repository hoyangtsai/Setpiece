import AppKit
import ApplicationServices
import OSLog
import SwiftUI

private let bannerLog = Logger(subsystem: "dev.layoutkeeper.LayoutKeeper", category: "notifications")

// MARK: What a banner says

/// A notification Setpiece took off the screen to show when you switch to its scene.
struct HeldNotification: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var bundleID: String
    var appName: String
    var title: String
    var body: String
    var receivedAt: Date

    /// "Slack: Ana — lunch?", for last-run.json.
    var summary: String {
        "\(appName): " + [title, body].filter { !$0.isEmpty }.joined(separator: " — ")
    }
}

/// What one banner in Notification Center's Accessibility tree says.
struct BannerContent: Equatable, Sendable {
    var bundleID: String
    var appName: String
    var title: String
    var body: String
}

/// Reads Notification Center's banners. Pure, so the shape macOS uses can be tested
/// without a banner on screen.
enum BannerParser {
    /// Single banners and alerts. Stacks are looked inside but never closed: closing a
    /// stack would clear notifications from apps that aren't held.
    static let bannerSubroles: Set<String> = ["AXNotificationCenterBanner", "AXNotificationCenterAlert"]
    static let stackSubroles: Set<String> = ["AXNotificationCenterBannerStack", "AXNotificationCenterAlertStack"]

    /// The action that dismisses a banner: the custom action described as "Close"
    /// (its name reads "Name:Close\nTarget:…"). Never AXPress, which opens the
    /// notification's app. nil when there's no such action: the banner then isn't held.
    static func closeAction(names: [String], descriptions: [String?]) -> String? {
        for (i, name) in names.enumerated() where name != kAXPressAction {
            let description = i < descriptions.count ? descriptions[i] : nil
            if description?.caseInsensitiveCompare("Close") == .orderedSame { return name }
        }
        return names.first { $0.hasPrefix("Name:Close\n") || $0 == "Name:Close" }
    }

    /// Which scene app a banner is from, and its text.
    /// - Parameters:
    ///   - description: the banner's AXDescription, which starts with the app's name
    ///     ("Messages, Ana, lunch?").
    ///   - texts: its static texts, with their AXIdentifier ("title", "subtitle", "body") when set.
    ///   - apps: candidate apps, bundle ID → display names. Only these can be recognized.
    /// - Returns: nil when the banner isn't from one of `apps`.
    static func content(description: String?, texts: [(identifier: String?, value: String)],
                        apps: [String: [String]]) -> BannerContent? {
        let description = description?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let values = texts.map { $0.value.trimmingCharacters(in: .whitespacesAndNewlines) }
        // Longest name first: "Microsoft Teams" before "Teams".
        var candidates: [(bundleID: String, name: String)] = []
        for (id, names) in apps {
            for name in names where !name.isEmpty { candidates.append((id, name)) }
        }
        candidates.sort { a, b in a.name.count != b.name.count ? a.name.count > b.name.count : a.bundleID < b.bundleID }
        func startsDescription(_ name: String) -> Bool {
            description == name || description.hasPrefix(name + ",") || description.hasPrefix(name + "\n")
        }
        guard let match = candidates.first(where: { startsDescription($0.name) })
                ?? candidates.first(where: { values.contains($0.name) }) else { return nil }
        let bundleID = match.bundleID, appName = match.name

        let byID = Dictionary(texts.compactMap { t in t.identifier.map { ($0, t.value) } }, uniquingKeysWith: { a, _ in a })
        if byID["title"] != nil || byID["body"] != nil {
            let body = [byID["subtitle"], byID["body"]].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
            return BannerContent(bundleID: bundleID, appName: appName, title: byID["title"] ?? "", body: body)
        }
        let rest = values.filter { !$0.isEmpty && $0 != appName }
        if !rest.isEmpty {
            return BannerContent(bundleID: bundleID, appName: appName, title: rest[0],
                                 body: rest.dropFirst().joined(separator: "\n"))
        }
        // Only the description: "App, Title, Body…".
        var remainder = Substring(description.dropFirst(appName.count))
        while remainder.first == "," || remainder.first == " " || remainder.first == "\n" { remainder = remainder.dropFirst() }
        let parts = remainder.split(separator: ",", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        return BannerContent(bundleID: bundleID, appName: appName, title: parts.first ?? "",
                             body: parts.count > 1 ? parts[1] : "")
    }
}

// MARK: Which banners to hold

enum HoldPolicy {
    /// Kept per scene; the oldest go first.
    static let perSceneCap = 30
    /// A held notification older than this isn't shown.
    static let maxAge: TimeInterval = 7 * 24 * 3600
    /// More new banners than this in one look means Notification Center's list is
    /// open, not banners arriving: nothing is held then.
    static let maxNewBannersPerScan = 3

    /// Every app a scene counts as its own: the ones it lists and the ones with saved windows.
    static func apps(of scene: SavedScene) -> Set<String> {
        Set(scene.bundleIDs).union(scene.appsWithSavedWindows)
    }

    /// The scenes to hold a banner from `bundleID` for: every scene the app is in,
    /// unless it's also in the active one. Empty means let it through: apps in no
    /// scene, Setpiece itself, and everything while no scene is active.
    static func scenesToHold(for bundleID: String, active: UUID?, scenes: [SavedScene], own: String?) -> [UUID] {
        guard bundleID != own, let active, scenes.contains(where: { $0.id == active }) else { return [] }
        let owners = scenes.filter { apps(of: $0).contains(bundleID) }
        guard !owners.contains(where: { $0.id == active }) else { return [] }
        return owners.map(\.id)
    }

    /// Whether a look at Notification Center can be trusted to be banners arriving.
    /// When Notification Center is open (it's frontmost, or showing widgets) its
    /// list uses the same roles as banners and must never be touched.
    static func canHold(newBanners: Int, centerFrontmost: Bool, showsWidgets: Bool) -> Bool {
        !centerFrontmost && !showsWidgets && newBanners <= maxNewBannersPerScan
    }
}

/// The held notifications, by the scene they wait for. One from an app in two scenes
/// waits in both and shows in whichever you switch to first.
struct HeldNotifications: Codable, Equatable, Sendable {
    var byScene: [UUID: [HeldNotification]] = [:]

    var isEmpty: Bool { byScene.values.allSatisfy(\.isEmpty) }
    var count: Int { Set(byScene.values.flatMap { $0.map(\.id) }).count }

    /// Returns how many older ones the cap pushed out.
    @discardableResult
    mutating func hold(_ note: HeldNotification, for scenes: [UUID], cap: Int = HoldPolicy.perSceneCap) -> Int {
        var dropped = 0
        for scene in scenes {
            var list = byScene[scene, default: []]
            list.append(note)
            if list.count > cap {
                dropped += list.count - cap
                list.removeFirst(list.count - cap)
            }
            byScene[scene] = list
        }
        return dropped
    }

    /// What to show on switching into `scene`, oldest first. They're removed from
    /// every scene, and scenes that no longer exist lose theirs. Ones older than
    /// `HoldPolicy.maxAge` are dropped without showing.
    mutating func take(for scene: UUID, existing: Set<UUID>, now: Date = .now) -> [HeldNotification] {
        byScene = byScene.filter { existing.contains($0.key) }
        let taken = byScene.removeValue(forKey: scene) ?? []
        let ids = Set(taken.map(\.id))
        for key in byScene.keys { byScene[key]?.removeAll { ids.contains($0.id) } }
        byScene = byScene.filter { !$0.value.isEmpty }
        return taken.filter { now.timeIntervalSince($0.receivedAt) <= HoldPolicy.maxAge }
    }

    /// Held counts by scene name, for last-run.json.
    func counts(names: [UUID: String]) -> [String: Int] {
        Dictionary(byScene.compactMap { id, list in names[id].map { ($0, list.count) } }, uniquingKeysWith: +)
    }
}

/// How holding went, for last-run.json.
struct NotificationHoldReport: Codable, Equatable, Sendable {
    var enabled: Bool
    /// Attached to Notification Center's Accessibility tree.
    var watching: Bool
    /// restore: what was held for this scene and shown on switching in.
    var shown: [String] = []
    /// Held now, by scene name.
    var held: [String: Int] = [:]
    /// Since Setpiece started: banners taken off screen, and held ones the cap pushed out.
    var heldSinceLaunch = 0
    var droppedSinceLaunch = 0
}

// MARK: Watching Notification Center

/// Watches Notification Center's Accessibility tree for banners and closes the ones
/// `shouldHold` claims. It only reads, except for the Close action on a single banner
/// that's being held. Whenever it can't tell what it's looking at, it lets banners through.
@MainActor
final class BannerWatch {
    nonisolated static let bundleID = "com.apple.notificationcenterui"

    /// Asked for each new banner. Returns the scenes to hold it for; empty lets it through.
    var shouldHold: ((BannerContent) -> [UUID])?
    /// Called once a held banner is closed.
    var didHold: ((BannerContent, [UUID]) -> Void)?
    /// Candidate apps: bundle ID → display names.
    var apps: (() -> [String: [String]])?

    private(set) var isWatching = false
    private var pid: pid_t = 0
    private var observer: AXObserver?
    private var appElement: AXUIElement?
    /// Banners already decided on, so each is looked at once.
    private var seen: [AXUIElement] = []
    private var poll: Task<Void, Never>?
    private var pendingScan: Task<Void, Never>?
    private var launchToken: NSObjectProtocol?

    static let notifications = [kAXWindowCreatedNotification, kAXCreatedNotification, kAXLayoutChangedNotification]

    func start() {
        guard !isWatching else { return }
        isWatching = true
        attach()
        // Notification Center relaunches now and then; follow it.
        launchToken = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier == BannerWatch.bundleID else { return }
            MainActor.assumeIsolated { self?.attach() }
        }
        // A backstop in case Notification Center doesn't post an event for a banner.
        poll = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                self?.scan()
            }
        }
    }

    func stop() {
        isWatching = false
        poll?.cancel()
        pendingScan?.cancel()
        if let launchToken { NSWorkspace.shared.notificationCenter.removeObserver(launchToken) }
        launchToken = nil
        detach()
    }

    private func attach() {
        detach()
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).first else {
            bannerLog.notice("Notification Center isn't running")
            return
        }
        pid = app.processIdentifier
        let element = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(element, 0.5)
        appElement = element
        var observer: AXObserver?
        if AXObserverCreate(pid, bannerObserverCallback, &observer) == .success, let observer {
            let refcon = Unmanaged.passUnretained(self).toOpaque()
            for name in Self.notifications { AXObserverAddNotification(observer, element, name as CFString, refcon) }
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
            self.observer = observer
        }
        // Banners already up when watching starts are left alone.
        seen = banners().map(\.element)
        bannerLog.notice("watching Notification Center pid \(self.pid); \(self.seen.count) banners already up")
    }

    private func detach() {
        if let observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode) }
        observer = nil
        appElement = nil
        seen = []
    }

    /// Events come in bursts while a banner animates in; look once they settle.
    fileprivate func eventArrived() {
        guard pendingScan == nil else { return }
        pendingScan = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            self?.pendingScan = nil
            self?.scan()
        }
    }

    private func scan() {
        guard isWatching, let appElement else { return }
        let found = banners()
        let new = found.filter { b in !seen.contains { CFEqual($0, b.element) } }
        seen = found.map(\.element)
        guard !new.isEmpty else { return }
        let frontmost = appElement.value("AXFrontmost") as? Bool ?? false
            || NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Self.bundleID
        let widgets = new.contains { $0.windowShowsWidgets }
        guard HoldPolicy.canHold(newBanners: new.count, centerFrontmost: frontmost, showsWidgets: widgets) else {
            bannerLog.notice("\(new.count) new items while Notification Center may be open; holding none")
            return
        }
        let apps = self.apps?() ?? [:]
        for banner in new {
            guard let close = banner.closeAction,
                  let content = BannerParser.content(description: banner.description, texts: banner.texts, apps: apps),
                  let scenes = shouldHold?(content), !scenes.isEmpty else { continue }
            let result = AXUIElementPerformAction(banner.element, close as CFString)
            guard result == .success else {
                bannerLog.error("couldn't close a \(content.appName, privacy: .public) banner: \(result.rawValue)")
                continue
            }
            bannerLog.notice("held a \(content.appName, privacy: .public) banner for \(scenes.count) scenes")
            didHold?(content, scenes)
        }
    }

    private struct Found {
        var element: AXUIElement
        var description: String?
        var texts: [(identifier: String?, value: String)]
        var closeAction: String?
        var windowShowsWidgets: Bool
    }

    /// Single banners and alerts in Notification Center's windows, stacks included.
    private func banners() -> [Found] {
        guard let appElement else { return [] }
        var result: [Found] = []
        for window in appElement.value(kAXWindowsAttribute) as? [AXUIElement] ?? [] {
            var elements: [AXUIElement] = []
            var widgets = false
            collect(window, depth: 0, into: &elements, widgets: &widgets)
            for element in elements {
                var names: CFArray?
                AXUIElementCopyActionNames(element, &names)
                let actions = names as? [String] ?? []
                let descriptions = actions.map { name -> String? in
                    var d: CFString?
                    return AXUIElementCopyActionDescription(element, name as CFString, &d) == .success ? d as String? : nil
                }
                var texts: [(identifier: String?, value: String)] = []
                staticTexts(element, depth: 0, into: &texts)
                result.append(Found(element: element, description: element.value(kAXDescriptionAttribute) as? String,
                                    texts: texts, closeAction: BannerParser.closeAction(names: actions, descriptions: descriptions),
                                    windowShowsWidgets: widgets))
            }
        }
        return result
    }

    private func collect(_ element: AXUIElement, depth: Int, into out: inout [AXUIElement], widgets: inout Bool) {
        guard depth < 10 else { return }
        if let subrole = element.subrole, BannerParser.bannerSubroles.contains(subrole) {
            out.append(element)
            return
        }
        if (element.value(kAXIdentifierAttribute) as? String)?.hasPrefix("widget") == true
            || element.value(kAXRoleDescriptionAttribute) as? String == "widget" {
            widgets = true
            return
        }
        for child in element.value(kAXChildrenAttribute) as? [AXUIElement] ?? [] {
            collect(child, depth: depth + 1, into: &out, widgets: &widgets)
        }
    }

    private func staticTexts(_ element: AXUIElement, depth: Int, into out: inout [(identifier: String?, value: String)]) {
        guard depth < 5 else { return }
        for child in element.value(kAXChildrenAttribute) as? [AXUIElement] ?? [] {
            if child.role == kAXStaticTextRole, let value = child.value(kAXValueAttribute) as? String {
                out.append((child.value(kAXIdentifierAttribute) as? String, value))
            } else {
                staticTexts(child, depth: depth + 1, into: &out)
            }
        }
    }

    /// Display names for bundle IDs: the running app's name and the app bundle's.
    static func displayNames(for bundleIDs: Set<String>) -> [String: [String]] {
        var names: [String: [String]] = [:]
        for id in bundleIDs {
            var list: [String] = []
            if let running = NSRunningApplication.runningApplications(withBundleIdentifier: id).first?.localizedName {
                list.append(running)
            }
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                let name = FileManager.default.displayName(atPath: url.path)
                list.append(name.hasSuffix(".app") ? String(name.dropLast(4)) : name)
                if let bundle = Bundle(url: url) {
                    for key in ["CFBundleDisplayName", "CFBundleName"] {
                        if let n = bundle.localizedInfoDictionary?[key] as? String ?? bundle.infoDictionary?[key] as? String {
                            list.append(n)
                        }
                    }
                }
            }
            names[id] = Array(Set(list)).sorted()
        }
        return names
    }
}

private func bannerObserverCallback(_ observer: AXObserver, _ element: AXUIElement,
                                    _ notification: CFString, _ refcon: UnsafeMutableRawPointer?) {
    guard let refcon else { return }
    let address = UInt(bitPattern: refcon)
    MainActor.assumeIsolated {
        guard let pointer = UnsafeMutableRawPointer(bitPattern: address) else { return }
        Unmanaged<BannerWatch>.fromOpaque(pointer).takeUnretainedValue().eventArrived()
    }
}

// MARK: The card shown on switching in

/// Lists what was held for a scene, under the note card when that's up. Clicking a
/// row opens its app. It closes by itself after a minute; shown notifications are
/// gone either way, as they would be from Notification Center.
@MainActor
@Observable
final class HeldCardController {
    private(set) var sceneName = ""
    private(set) var items: [HeldNotification] = []
    @ObservationIgnored private var panel: NSPanel?
    @ObservationIgnored private var autoClose: Task<Void, Never>?
    /// Hides or brings back the card when a full-screen app comes or goes.
    @ObservationIgnored private var spaceWatch: SpaceChangeWatcher?
    static let visibleFor: Duration = .seconds(60)
    /// Rows shown; the rest are counted.
    static let maxRows = 8

    func show(_ items: [HeldNotification], sceneName: String, below other: NSRect?) {
        guard !items.isEmpty else { return }
        self.items = items
        self.sceneName = sceneName
        let panel = self.panel ?? makePanel()
        self.panel = panel
        place(panel, below: other)
        // Out of the way of a full-screen app on its display, and back once it's left.
        FullScreenWindows.show(panel)
        if spaceWatch == nil {
            spaceWatch = SpaceChangeWatcher { [weak self] in
                guard let self, !self.items.isEmpty, let panel = self.panel else { return }
                FullScreenWindows.show(panel)
            }
        }
        autoClose?.cancel()
        autoClose = Task { [weak self] in
            try? await Task.sleep(for: Self.visibleFor)
            guard !Task.isCancelled else { return }
            self?.close()
        }
    }

    func open(_ item: HeldNotification) {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: item.bundleID) {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
        items.removeAll { $0.id == item.id }
        if items.isEmpty { close() } else if let panel { place(panel, below: nil, keepTop: true) }
    }

    func close() {
        autoClose?.cancel()
        autoClose = nil
        items = []
        panel?.orderOut(nil)
    }

    private func place(_ panel: NSPanel, below other: NSRect?, keepTop: Bool = false) {
        guard let host = panel.contentView else { return }
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        if keepTop {
            let top = panel.frame.maxY
            panel.setFrame(NSRect(x: panel.frame.maxX - size.width, y: top - size.height,
                                  width: size.width, height: size.height), display: true)
            return
        }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens[0]
        let area = screen.visibleFrame
        let top = other.map { $0.minY - 10 } ?? area.maxY - 12
        panel.setFrame(NSRect(x: area.maxX - size.width - 16, y: max(area.minY, top - size.height),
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
        let host = NSHostingView(rootView: HeldCard(controller: self))
        host.sizingOptions = [.intrinsicContentSize]
        panel.contentView = host
        return panel
    }
}

struct HeldCard: View {
    let controller: HeldCardController

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "bell.badge")
                Text("Held for \(controller.sceneName)").font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 12)
                Text("\(controller.items.count)").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            ForEach(controller.items.prefix(HeldCardController.maxRows)) { item in
                Button { controller.open(item) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(item.appName).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                            Spacer()
                            Text(item.receivedAt.formatted(date: .omitted, time: .shortened))
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                        if !item.title.isEmpty { Text(item.title).font(.system(size: 13, weight: .medium)).lineLimit(1) }
                        if !item.body.isEmpty { Text(item.body).font(.system(size: 12)).lineLimit(2) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Open \(item.appName)")
            }
            if controller.items.count > HeldCardController.maxRows {
                Text("and \(controller.items.count - HeldCardController.maxRows) more")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Done") { controller.close() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(14)
        .frame(width: 320)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.18)))
    }
}
