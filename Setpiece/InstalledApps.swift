import AppKit
import Foundation

/// An app found in one of the Applications folders.
struct InstalledApp: Equatable, Sendable {
    var bundleID: String
    /// The name Finder shows, without ".app".
    var name: String
    var url: URL
}

/// The apps installed in the usual places, so you can add one by name when it isn't
/// running. A scan reads each bundle's Info.plist and
/// Finder name: a few hundred bundles take well under a second cold, tens of
/// milliseconds warm, so it runs off the main thread and its result is kept.
enum InstalledApps {
    /// Where apps are looked for, in order: the first copy of a bundle ID wins.
    static func folders(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
        ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
            + [home.appendingPathComponent("Applications", isDirectory: true)]
    }

    /// Every app in `folders` and in their plain subfolders (an app's own folder, like
    /// "Microsoft Office"), one per bundle ID, background-only apps left out.
    static func scan(_ folders: [URL]) -> [InstalledApp] {
        let fm = FileManager.default
        var seen = Set<String>()
        var out: [InstalledApp] = []
        func contents(_ url: URL) -> [URL] {
            (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        }
        for folder in folders {
            let items = contents(folder)
            let bundles = items.filter { $0.pathExtension == "app" }
                + items.filter { $0.pathExtension.isEmpty }.flatMap(contents).filter { $0.pathExtension == "app" }
            for url in bundles {
                guard let info = NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist")),
                      let id = info["CFBundleIdentifier"] as? String, !id.isEmpty,
                      (info["LSBackgroundOnly"] as? Bool) != true,
                      seen.insert(id).inserted else { continue }
                out.append(InstalledApp(bundleID: id, name: name(of: url), url: url))
            }
        }
        return out
    }

    /// An app bundle's name as Finder shows it (localized, without ".app").
    static func name(of url: URL) -> String {
        let shown = FileManager.default.displayName(atPath: url.path)
        return shown.hasSuffix(".app") ? String(shown.dropLast(4)) : shown
    }

    /// Scanned more than `interval` ago, or never: opening a menu or panel scans again.
    static func isStale(scannedAt: Date?, now: Date, interval: TimeInterval = 30) -> Bool {
        scannedAt.map { now.timeIntervalSince($0) >= interval } ?? true
    }
}

/// The kept list of installed apps. `refresh()` is called when the + menu or a panel
/// that searches apps opens; it scans in the background at most every 30 seconds, and
/// whoever reads `apps` (observed) sees the new list when the scan finishes.
@MainActor
@Observable
final class InstalledAppsIndex {
    private(set) var apps: [InstalledApp] = []
    @ObservationIgnored private var scanning = false
    @ObservationIgnored private var scannedAt: Date?

    func refresh(now: Date = .now) {
        guard !scanning, InstalledApps.isStale(scannedAt: scannedAt, now: now) else { return }
        scanning = true
        let folders = InstalledApps.folders()
        Task.detached(priority: .userInitiated) { [weak self] in
            let found = InstalledApps.scan(folders)
            await MainActor.run {
                guard let self else { return }
                self.scanning = false
                self.scannedAt = .now
                if found != self.apps { self.apps = found }
            }
        }
    }
}

/// Finding an app by a typed name, among running and installed apps. Pure, for tests.
enum AppSearch {
    struct App: Equatable, Identifiable, Sendable {
        var bundleID: String
        var name: String
        /// False for an installed app that isn't running ("Not running" beside it).
        var isRunning: Bool
        var id: String { bundleID }
    }

    /// What could be added: running regular apps, then installed apps, one per bundle
    /// ID (a running app's own name wins), sorted by name. Never Setpiece (`own`)
    /// and never an app in `excluding` (the scene's apps).
    static func candidates(running: [AddApp.Running], installed: [InstalledApp],
                           excluding: Set<String>, own: String?) -> [App] {
        let runningIDs = Set(running.map(\.bundleID))
        var out = AddApp.choices(running: running, scene: excluding, own: own)
            .map { App(bundleID: $0.bundleID, name: $0.name, isRunning: true) }
        var seen = Set(out.map(\.bundleID))
        for app in installed where app.bundleID != own && !excluding.contains(app.bundleID)
            && seen.insert(app.bundleID).inserted {
            out.append(App(bundleID: app.bundleID, name: app.name.isEmpty ? app.bundleID : app.name,
                           isRunning: runningIDs.contains(app.bundleID)))
        }
        return out.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The apps matching `query`, best first; every app, unchanged, for a blank query.
    /// Best is the whole name, then the name's start, then the start of a word in it
    /// (each typed word starting one), then anywhere in the name, then anywhere in the
    /// bundle ID. Ties: running apps first, then by name.
    static func matches(_ query: String, in apps: [App]) -> [App] {
        let q = fold(query)
        guard !q.isEmpty else { return apps }
        return apps.compactMap { app in rank(q, name: app.name, bundleID: app.bundleID).map { (app, $0) } }
            .sorted { a, b in
                if a.1 != b.1 { return a.1 < b.1 }
                if a.0.isRunning != b.0.isRunning { return a.0.isRunning }
                return a.0.name.localizedStandardCompare(b.0.name) == .orderedAscending
            }
            .map(\.0)
    }

    /// How well a folded query matches an app, lower is better; nil for no match.
    static func rank(_ q: String, name: String, bundleID: String) -> Int? {
        let n = fold(name)
        if n == q { return 0 }
        if n.hasPrefix(q) { return 1 }
        let words = self.words(n), typed = self.words(q)
        if !typed.isEmpty, typed.allSatisfy({ t in words.contains { $0.hasPrefix(t) } }) { return 2 }
        if q.count >= 2, n.contains(q) { return 3 }
        if q.count >= 3, fold(bundleID).contains(q) { return 4 }
        return nil
    }

    /// Case-, diacritic- and width-insensitive, trimmed: "Café " and "cafe" are one.
    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func words(_ s: String) -> [String] {
        s.split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// Shown when a typed name matches nothing.
    static func noMatch(_ query: String) -> String {
        "No app called \(query.trimmingCharacters(in: .whitespacesAndNewlines))"
    }
}
