import AppKit
import OSLog
import SwiftUI

private let watchLog = Logger(subsystem: "dev.layoutkeeper.LayoutKeeper", category: "activity")

/// What `setpiece://watch` and `setpiece://suggest` write to last-run.json.
struct WatchReport: Codable, Equatable {
    var on: Bool
    var sites: Bool
    /// "available", or why Apple Intelligence can't answer.
    var appleIntelligence: String
}

struct SuggestionReport: Codable, Equatable {
    /// "app:<bundle id>" or "site:<domain>".
    var activity: String
    var name: String
    /// What the watcher decided before asking: "ask model", "switch", or "skip: <why>".
    var decision: String
    /// Why the watcher itself would stay quiet now ("you said Never", "a card showed recently").
    /// The suggest URL asks anyway.
    var whileWatching: String?
    var appleIntelligence: String
    /// The model's answer as it came back, before matching it to a scene.
    var modelAnswer: String?
    /// "add" or "switch"; nil when there's nothing to suggest.
    var kind: String?
    var scene: String?
    /// The card's question.
    var card: String?
    var error: String?
}

/// Watches which app is in front (and, optionally, the site in a browser's front tab)
/// and suggests adding it to a scene, or switching to the scene it's in. Off by default.
@MainActor
@Observable
final class ActivityWatcher {
    private(set) var isOn: Bool
    private(set) var watchesSites: Bool
    /// The last thing that happened, for the menu.
    private(set) var lastNote = ""
    @ObservationIgnored let card = SuggestionCardController()
    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private let classifier: any SceneClassifier
    @ObservationIgnored private let memoryURL: URL
    @ObservationIgnored private var memory: SuggestionMemory
    @ObservationIgnored private var tokens: [NSObjectProtocol] = []
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var sitePoll: Task<Void, Never>?
    @ObservationIgnored private var asking = false
    @ObservationIgnored private var lastSiteRead: [String: ContinuousClock.Instant] = [:]

    static let defaultsKey = "watchActivity"
    static let sitesKey = "watchSites"
    /// While a browser stays in front, its front tab is read again this often.
    static let sitePollInterval: Duration = .seconds(60)

    init(model: AppModel, classifier: any SceneClassifier = OnDeviceSceneClassifier(),
         memoryURL: URL = SceneStore.defaultURL.deletingLastPathComponent().appending(path: "suggestions.json")) {
        self.model = model
        self.classifier = classifier
        self.memoryURL = memoryURL
        memory = (try? Data(contentsOf: memoryURL)).flatMap { try? SuggestionMemory.decode($0) } ?? SuggestionMemory()
        isOn = AppDefaults.shared.bool(forKey: Self.defaultsKey)
        watchesSites = AppDefaults.shared.bool(forKey: Self.sitesKey)
    }

    /// Called once the app has launched.
    func startIfOn() { if isOn { start() } }

    var availability: ClassifierAvailability { classifier.availability() }

    /// The menu's status line.
    var statusLine: String {
        guard isOn else { return "" }
        switch availability {
        case .available: return "Apple Intelligence: on this Mac"
        case .unavailable(let why): return why + ": no suggestions for new apps"
        }
    }

    func setOn(_ on: Bool) {
        isOn = on
        AppDefaults.shared.set(on, forKey: Self.defaultsKey)
        if on { start() } else { stop() }
        watchLog.notice("watching activity: \(on)")
    }

    func setWatchesSites(_ on: Bool) {
        watchesSites = on
        AppDefaults.shared.set(on, forKey: Self.sitesKey)
        if isOn { restartSitePoll() }
    }

    /// Forgets every Never and Not Now.
    func forgetAnswers() {
        // Apps noted for scenes aren't answers: the bar's + menu keeps suggesting them.
        memory = SuggestionMemory(sceneApps: memory.sceneApps)
        saveMemory()
        lastNote = "Forgot earlier answers"
    }

    private func start() {
        guard tokens.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        tokens = [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didLaunchApplicationNotification].map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.frontAppMayHaveChanged() }
            }
        }
        restartSitePoll()
    }

    private func stop() {
        tokens.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        tokens = []
        pending?.cancel()
        sitePoll?.cancel()
        sitePoll = nil
    }

    private func restartSitePoll() {
        sitePoll?.cancel()
        guard watchesSites else { sitePoll = nil; return }
        sitePoll = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.sitePollInterval)
                guard !Task.isCancelled, let self, self.isOn, self.watchesSites,
                      let front = NSWorkspace.shared.frontmostApplication else { continue }
                await self.consider(front)
            }
        }
    }

    /// An app came forward or launched. It counts once it has stayed in front for
    /// `ActivityPolicy.dwell`, so ⌘Tab-ing past apps doesn't.
    private func frontAppMayHaveChanged() {
        pending?.cancel()
        guard let front = NSWorkspace.shared.frontmostApplication else { return }
        let pid = front.processIdentifier
        pending = Task { [weak self] in
            try? await Task.sleep(for: ActivityPolicy.dwell)
            guard !Task.isCancelled, let self,
                  let now = NSWorkspace.shared.frontmostApplication, now.processIdentifier == pid else { return }
            await self.consider(now)
        }
    }

    private func consider(_ app: NSRunningApplication) async {
        guard isOn, app.activationPolicy == .regular, let id = app.bundleIdentifier else { return }
        noteForActiveScene(id)
        let name = app.localizedName ?? Self.appName(id)
        await consider(.app(bundleID: id, name: name))
        if watchesSites, let kind = BrowserKind(bundleID: id), kind != .finder, let domain = frontSite(kind) {
            await consider(.site(domain: domain))
        }
    }

    /// The domain of the front window's showing tab, read at most every 20 s per browser.
    /// Chromium's incognito windows are never read.
    private func frontSite(_ kind: BrowserKind) -> String? {
        let now = ContinuousClock.now
        if let last = lastSiteRead[kind.rawValue], now - last < .seconds(20) { return nil }
        lastSiteRead[kind.rawValue] = now
        guard case .success(let windows) = Browsers.windows(kind), let front = windows.first,
              front.urls.indices.contains(front.activeTab - 1) else { return nil }
        return SiteDomain.domain(from: front.urls[front.activeTab - 1])
    }

    private func consider(_ activity: Activity) async {
        guard let model, !asking, !card.isShowing else { return }
        let decision = ActivityPolicy.decide(activity, scenes: model.store.scenes, activeSceneID: model.activeSceneID,
                                             memory: memory, now: .now, own: Bundle.main.bundleIdentifier)
        switch decision {
        case .skip:
            return
        case .suggestSwitch(let id, let name):
            show(.switchTo(activity, sceneID: id, sceneName: name))
        case .askModel:
            guard availability.isAvailable else { return }
            asking = true
            defer { asking = false }
            let outcome = await ask(about: activity)
            let now = Date.now
            if let suggestion = outcome.suggestion {
                // The model took a moment: check again that a card may show.
                guard isOn, ActivityPolicy.canShowCard(memory: memory, now: now), !card.isShowing else { return }
                show(suggestion)
            } else {
                memory.snooze(activity.key, until: now.addingTimeInterval(
                    outcome.error == nil ? ActivityPolicy.noSceneFor : ActivityPolicy.failedFor))
                saveMemory()
                lastNote = outcome.error.map { "Couldn't sort \(activity.displayName): \($0)" }
                    ?? "\(activity.displayName) fits no scene"
                watchLog.notice("\(activity.key, privacy: .public): no suggestion; answer \(outcome.rawAnswer ?? "-", privacy: .public) error \(outcome.error ?? "-", privacy: .public)")
            }
        }
    }

    private func ask(about activity: Activity) async -> SceneSuggester.Outcome {
        guard let model else { return .init(error: "no model") }
        let scenes = model.store.scenes
        return await SceneSuggester.suggest(for: Self.describe(activity), scenes: scenes,
                                            summaries: scenes.map(Self.summary), classifier: classifier)
    }

    // MARK: Apps for the scene bar's + menu

    /// An app stayed in front while a scene was active: it's suggested for that scene
    /// in the bar's + menu (if it isn't in it). Only while watching is on.
    private func noteForActiveScene(_ bundleID: String) {
        guard let model, let active = model.activeSceneID,
              let scene = model.store.scenes.first(where: { $0.id == active }) else { return }
        if memory.noteSceneApp(bundleID, for: scene, own: Bundle.main.bundleIdentifier, now: .now) { saveMemory() }
    }

    /// The apps suggested for a scene in the bar's + menu, most recent first (see
    /// `SuggestionMemory.sceneApps`). Empty until watching has noted some.
    func suggestedApps(for sceneID: UUID) -> [String] {
        memory.suggestedApps(for: sceneID, now: .now)
    }

    // MARK: The card

    private func show(_ suggestion: Suggestion) {
        // Apple Intelligence's pick for an app is a suggestion for that scene's + menu too.
        if case .add(.app(let id, _), let sceneID, _) = suggestion,
           let scene = model?.store.scenes.first(where: { $0.id == sceneID }) {
            memory.noteSceneApp(id, for: scene, own: Bundle.main.bundleIdentifier, now: .now)
        }
        memory.lastCardAt = .now
        saveMemory()
        watchLog.notice("suggesting: \(suggestion.title, privacy: .public)")
        lastNote = suggestion.title
        card.show(suggestion, detail: detail(for: suggestion)) { [weak self] answer in
            self?.answered(answer, to: suggestion)
        }
    }

    private func detail(for suggestion: Suggestion) -> String {
        switch suggestion {
        case .add(let activity, _, let scene):
            return "Apple Intelligence on this Mac thinks \(activity.displayName) fits \(scene)."
        case .switchTo(let activity, _, let scene):
            return "\(activity.displayName) is part of \(scene)."
        }
    }

    private func answered(_ answer: ActivityPolicy.Answer, to suggestion: Suggestion) {
        ActivityPolicy.record(answer, for: suggestion, in: &memory, now: .now)
        memory.prune(now: .now)
        saveMemory()
        guard answer == .add, let model,
              let scene = model.store.scenes.first(where: { $0.id == suggestion.sceneID }) else { return }
        switch suggestion {
        case .add(let activity, _, _):
            // An app's open windows are saved with it, as Add App in the scene's menu does.
            let displays = DisplaySetup.current()
            var windows: [WindowSnapshot] = []
            if case .app(let id, _) = activity {
                windows = model.engine.snapshot(bundleIDs: [id], displays: displays).0.windows
            }
            model.store.upsert(ActivityPolicy.adding(activity, to: scene, windows: windows,
                                                     setupKey: DisplaySetup.key(displays), now: .now))
            model.status = "Added \(activity.displayName) to \(scene.name)"
            if case .app = activity {
                model.status += windows.isEmpty ? "; it had no windows open to save"
                    : " with \(windows.count) window\(windows.count == 1 ? "" : "s")"
            }
            lastNote = model.status
        case .switchTo:
            if model.refreshTrust() { model.restore(scene) }
        }
    }

    private func saveMemory() {
        do {
            try FileManager.default.createDirectory(at: memoryURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(memory).write(to: memoryURL, options: .atomic)
        } catch {
            watchLog.error("couldn't save suggestions: \(error)")
        }
    }

    // MARK: Asking on request (setpiece://suggest)

    /// Asks about an app (`bundleID`) or a site (`site`, a URL or domain) now,
    /// whatever "Never", "Not Now" and the rate limit say, and shows the card if
    /// there's something to suggest and `showCard`. Works with watching off too.
    func suggestNow(bundleID: String?, site: String?, showCard: Bool) async -> SuggestionReport {
        let availabilityText = availability.reason ?? "available"
        let activity: Activity
        if let bundleID, !bundleID.isEmpty {
            activity = .app(bundleID: bundleID, name: Self.appName(bundleID))
        } else if let site, let domain = SiteDomain.domain(from: site) {
            activity = .site(domain: domain)
        } else {
            return SuggestionReport(activity: "", name: "", decision: "skip: bad input", appleIntelligence: availabilityText,
                                    error: "need app=<bundle id> or site=<http(s) URL or domain>")
        }
        guard let model else {
            return SuggestionReport(activity: activity.key, name: activity.displayName, decision: "skip",
                                    appleIntelligence: availabilityText, error: "no model")
        }
        let scenes = model.store.scenes
        let own = Bundle.main.bundleIdentifier
        let strict = ActivityPolicy.decide(activity, scenes: scenes, activeSceneID: model.activeSceneID,
                                           memory: memory, now: .now, own: own)
        let decision = ActivityPolicy.decide(activity, scenes: scenes, activeSceneID: model.activeSceneID,
                                             memory: memory, now: .now, own: own, ignoreMemory: true)
        var report = SuggestionReport(activity: activity.key, name: activity.displayName, decision: Self.describe(decision),
                                      appleIntelligence: availabilityText)
        if case .skip(let why) = strict, strict != decision { report.whileWatching = why }
        var suggestion: Suggestion?
        switch decision {
        case .skip:
            break
        case .suggestSwitch(let id, let name):
            suggestion = .switchTo(activity, sceneID: id, sceneName: name)
        case .askModel:
            let outcome = await ask(about: activity)
            report.modelAnswer = outcome.rawAnswer
            report.error = outcome.error
            suggestion = outcome.suggestion
        }
        if let suggestion {
            report.kind = suggestion.kindName
            report.scene = scenes.first { $0.id == suggestion.sceneID }?.name
            report.card = suggestion.title
            if showCard { show(suggestion) }
        }
        return report
    }

    private static func describe(_ decision: ActivityPolicy.Decision) -> String {
        switch decision {
        case .skip(let why): "skip: \(why)"
        case .askModel: "ask model"
        case .suggestSwitch: "switch"
        }
    }

    // MARK: What the model is told

    static func appName(_ bundleID: String) -> String {
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.localizedName {
            return running
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return bundleID }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    /// "public.app-category.graphics-design" → "graphics design".
    static func category(_ bundleID: String) -> String? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID),
              let raw = Bundle(url: url)?.infoDictionary?["LSApplicationCategoryType"] as? String,
              let last = raw.split(separator: ".").last, raw.hasPrefix("public.app-category.") else { return nil }
        return last.replacingOccurrences(of: "-", with: " ")
    }

    static func describe(_ activity: Activity) -> ActivityDescription {
        if case .app(let id, _) = activity { return ActivityDescription(activity: activity, category: category(id)) }
        return ActivityDescription(activity: activity)
    }

    static func summary(_ scene: SavedScene) -> SceneSummary {
        let ids = scene.bundleIDs + scene.appsWithSavedWindows.filter { !scene.bundleIDs.contains($0) }
        return SceneSummary(name: scene.name, apps: ids.map(appName), sites: scene.knownSites)
    }
}

// MARK: The card

/// A card at the top right asking "Add Figma to Design?" or "Switch to Design?", with
/// Add (or Switch), Not Now and Never. Like the note card it doesn't take focus from
/// the app you're in. It closes by itself after `visibleFor`, which counts as Not Now.
@MainActor
@Observable
final class SuggestionCardController {
    private(set) var suggestion: Suggestion?
    private(set) var detail = ""
    @ObservationIgnored private var panel: NSPanel?
    @ObservationIgnored private var onAnswer: ((ActivityPolicy.Answer) -> Void)?
    @ObservationIgnored private var autoClose: Task<Void, Never>?
    /// Hides or brings back the card when a full-screen app comes or goes.
    @ObservationIgnored private var spaceWatch: SpaceChangeWatcher?
    static let visibleFor: Duration = .seconds(45)

    var isShowing: Bool { suggestion != nil }

    func show(_ suggestion: Suggestion, detail: String, onAnswer: @escaping (ActivityPolicy.Answer) -> Void) {
        // A card already up is answered Not Now by the new one replacing it.
        if isShowing { answer(.notNow) }
        self.suggestion = suggestion
        self.detail = detail
        self.onAnswer = onAnswer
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
        autoClose = Task { [weak self] in
            try? await Task.sleep(for: Self.visibleFor)
            guard !Task.isCancelled else { return }
            self?.answer(.notNow)
        }
    }

    func answer(_ answer: ActivityPolicy.Answer) {
        let finish = onAnswer
        autoClose?.cancel()
        autoClose = nil
        suggestion = nil
        onAnswer = nil
        panel?.orderOut(nil)
        finish?(answer)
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
        let host = NSHostingView(rootView: SuggestionCard(controller: self))
        host.sizingOptions = [.intrinsicContentSize]
        panel.contentView = host
        return panel
    }
}

struct SuggestionCard: View {
    let controller: SuggestionCardController

    var body: some View {
        let isSwitch: Bool = if case .switchTo = controller.suggestion { true } else { false }
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: isSwitch ? "arrow.right.square" : "sparkles")
                Text(controller.suggestion?.title ?? "").font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 0)
            }
            Text(controller.detail)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Never") { controller.answer(.never) }
                    .help("Never ask about this again")
                Spacer()
                Button("Not Now") { controller.answer(.notNow) }
                    .help("Ask again another day")
                Button(isSwitch ? "Switch" : "Add") { controller.answer(.add) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(14)
        .frame(width: 320)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.18)))
    }
}
