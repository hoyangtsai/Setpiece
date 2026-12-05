import AppKit
import OSLog

private let openItemsLog = Logger(subsystem: "dev.layoutkeeper.LayoutKeeper", category: "openitems")

/// What a restore did with a scene's open items, for last-run.json.
struct OpenItemsRun: Codable, Equatable, Sendable {
    /// When restore decided to open them; saved as the scene's `openItemsOpenedAt`.
    var at: Date
    /// Why nothing was opened ("already opened today", "not coming back"); nil when they were.
    var skipped: String?
    var opened: [String] = []
    /// Files that no longer exist: reported, not opened.
    var missing: [String] = []
    /// Items NSWorkspace couldn't open, with why.
    var failed: [String] = []
}

/// A scene's files and links, opened the first time you come into it each day.
/// The rules are pure functions so they can be tested without opening anything.
enum OpenItemsPolicy {
    /// Opens when you come into the scene (`ComingBack.isComingBack`: switching in
    /// from another scene or none, or waking it) and its items haven't been opened
    /// yet on this calendar day, in the current time zone. A last-opened date on
    /// another day, earlier or later (the clock was changed), counts as not today.
    static func shouldOpen(hasItems: Bool, comingBack: Bool, lastOpened: Date?,
                           now: Date, calendar: Calendar = .current) -> Bool {
        skipReason(hasItems: hasItems, comingBack: comingBack, lastOpened: lastOpened,
                   now: now, calendar: calendar) == nil
    }

    /// Why a restore doesn't open the items; nil when it does.
    static func skipReason(hasItems: Bool, comingBack: Bool, lastOpened: Date?,
                           now: Date, calendar: Calendar = .current) -> String? {
        if !hasItems { return "no items" }
        if !comingBack { return "not coming back (re-tidying the scene you're in)" }
        if let lastOpened, calendar.isDate(lastOpened, inSameDayAs: now) { return "already opened today" }
        return nil
    }

    /// Splits items into what to open and files that are gone. Web links (and
    /// anything that isn't a file URL) always go to NSWorkspace.
    static func partition(_ items: [URL], fileExists: (String) -> Bool) -> (open: [URL], missing: [URL]) {
        var open: [URL] = [], missing: [URL] = []
        for item in items {
            if item.isFileURL, !fileExists(item.path(percentEncoded: false)) {
                missing.append(item)
            } else {
                open.append(item)
            }
        }
        return (open, missing)
    }

    /// Turns what was typed or passed in `add=` into an item: an absolute or `~`
    /// path, a `file://` URL, a URL with a scheme, or a bare host ("example.com"
    /// becomes https). Setpiece's own URLs are refused: opening one on the way
    /// in would start another action.
    static func item(from text: String, home: String = NSHomeDirectory()) -> URL? {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if s.hasPrefix("/") { return URL(filePath: s).standardizedFileURL }
        if s == "~" || s.hasPrefix("~/") {
            return URL(filePath: home + s.dropFirst()).standardizedFileURL
        }
        if let url = URL(string: s), let scheme = url.scheme?.lowercased() {
            if ["setpiece", "layoutkeeper"].contains(scheme) { return nil }   // own links (old scheme still works)
            if url.isFileURL { return url.standardizedFileURL }
            // "localhost:3000" parses with scheme "localhost": only "scheme://…" and
            // the few schemes without slashes count as a URL.
            if s.contains("://") || ["mailto", "tel", "sms", "facetime"].contains(scheme) { return url }
        }
        // A bare host: "example.com", "example.com/path", "localhost:3000".
        if !s.contains(" "), s.contains(".") || s.hasPrefix("localhost"),
           let url = URL(string: (s.hasPrefix("localhost") ? "http://" : "https://") + s), url.host() != nil {
            return url
        }
        return nil
    }

    /// Two items are the same when their URLs match; file URLs by standardized path.
    static func same(_ a: URL, _ b: URL) -> Bool {
        if a.isFileURL, b.isFileURL {
            return a.standardizedFileURL.path(percentEncoded: false) == b.standardizedFileURL.path(percentEncoded: false)
        }
        return a.absoluteString == b.absoluteString
    }

    /// Appends items not already in the list, keeping its order.
    static func adding(_ new: [URL], to items: [URL]) -> [URL] {
        var result = items
        for url in new where !result.contains(where: { same($0, url) }) { result.append(url) }
        return result
    }

    static func removing(_ url: URL, from items: [URL]) -> [URL] {
        items.filter { !same($0, url) }
    }

    /// What the menu and last-run.json show: a file's path ("~/…" in the home
    /// folder), a link as written.
    static func label(_ url: URL, home: String = NSHomeDirectory()) -> String {
        guard url.isFileURL else { return url.absoluteString }
        let path = url.path(percentEncoded: false)
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    /// The short name in the menu: a file's name, a link's host and path.
    static func shortLabel(_ url: URL) -> String {
        if url.isFileURL { return url.lastPathComponent }
        guard let host = url.host(), !host.isEmpty else { return url.absoluteString }
        let path = url.path(percentEncoded: false)
        return path.isEmpty || path == "/" ? host : host + path
    }
}

/// Opens a scene's items with NSWorkspace, without taking focus from the scene's
/// front app. An app that opens an item is unhidden, so a restore that hid it
/// (it isn't in the scene) doesn't leave the item out of sight.
@MainActor
enum OpenItemsOpener {
    /// Links go to the browser profile the scene keeps to (`browserProfiles`), when
    /// it names one; otherwise, or if that fails, NSWorkspace opens them as usual.
    static func open(_ items: [URL], run: inout OpenItemsRun, browserProfiles: [String: String]? = nil) async {
        let (toOpen, missing) = OpenItemsPolicy.partition(items) { FileManager.default.fileExists(atPath: $0) }
        run.missing = missing.map { OpenItemsPolicy.label($0) }
        for url in toOpen {
            if let result = await SceneBrowserOpener.open(url, chosen: browserProfiles, background: true),
               result.failure == nil {
                run.opened.append(OpenItemsPolicy.label(url))
                continue
            }
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            do {
                let app = try await NSWorkspace.shared.open(url, configuration: config)
                if app.isHidden { app.unhide() }
                run.opened.append(OpenItemsPolicy.label(url))
            } catch {
                run.failed.append("\(OpenItemsPolicy.label(url)): \(error.localizedDescription)")
            }
        }
        let (opened, gone, failed) = (run.opened.count, run.missing.count, run.failed.count)
        openItemsLog.notice("opened \(opened) items; \(gone) missing, \(failed) failed")
    }
}

// MARK: Adding items from the menu

@MainActor
enum OpenItemsPicker {
    /// Add Files…: files and folders, several at once.
    static func chooseFiles(sceneName: String) -> [URL] {
        let panel = NSOpenPanel()
        panel.title = "Open with \(sceneName)"
        panel.message = "Choose files or folders to open the first time you come into \(sceneName) each day."
        panel.prompt = "Add"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        NSApp.activate()
        return panel.runModal() == .OK ? panel.urls : []
    }

}

/// Add Link…'s prompt: its words, and what it accepts. Shown by `TextPromptController`,
/// which comes to the front and takes typing without activating Setpiece (an
/// NSAlert could open behind the app you're in, deaf to the keyboard).
enum AddLinkPrompt {
    static func title(sceneName: String) -> String { "Add a Link to \(sceneName)" }
    static func message(sceneName: String) -> String {
        "It opens the first time you come into \(sceneName) each day."
    }
    static let placeholder = "https://example.com"
    static let confirmTitle = "Add"
    static let invalid = "Type a link or a path, like example.com or ~/Documents"

    /// Why `text` can't be added (shown under the field, which stays open), or nil
    /// when it's a link or path `OpenItemsPolicy.item` accepts.
    static func error(for text: String, home: String = NSHomeDirectory()) -> String? {
        OpenItemsPolicy.item(from: text, home: home) == nil ? invalid : nil
    }
}
