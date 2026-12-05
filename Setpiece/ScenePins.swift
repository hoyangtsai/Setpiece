import Foundation

// Sites and folders pinned to a scene ("Add App, Site or Folder"). They wait
// in the scene bar after the app icons and open when clicked: a site in the default
// browser, a folder in Finder. Restoring a scene never opens them (that's what
// `openItems` is for, on the first switch each day).
//
// Everything here is pure, so the rules can be tested without the bar or the disk.

/// What a pinned URL is.
enum ScenePinKind: Equatable, Sendable {
    /// An http or https address.
    case site
    /// A folder on disk (a file URL).
    case folder
}

enum ScenePins {
    /// Sites and folders past this many go in the scene bar's +N menu. App icons have
    /// their own cap (`SceneBar.maxApps`), so pinning never pushes an app off the bar.
    static let maxShown = 6

    static func kind(of url: URL) -> ScenePinKind? {
        if url.isFileURL { return .folder }
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host(), !host.isEmpty else { return nil }
        return .site
    }

    // MARK: Normalising

    /// A site from what was typed or dropped: "figma.com" becomes "https://figma.com",
    /// "localhost:3000" becomes "http://localhost:3000". Only http and https count;
    /// the scheme and host are lowercased and a bare "/" path is dropped, so the same
    /// site typed two ways is one pin. nil for anything that isn't a web address.
    static func site(from text: String) -> URL? {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, !s.contains(where: \.isWhitespace) else { return nil }
        let withScheme: String
        if s.contains("://") {
            withScheme = s
        } else {
            let lower = s.lowercased()
            // "localhost:3000" would otherwise parse as scheme "localhost".
            guard lower.contains(".") || lower.hasPrefix("localhost") else { return nil }
            withScheme = (lower.hasPrefix("localhost") ? "http://" : "https://") + s
        }
        guard var parts = URLComponents(string: withScheme),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.host?.lowercased(), !host.isEmpty,
              host.contains(".") || host == "localhost",
              // "mailto:a@b.com" with https:// in front parses as user "mailto" at b.com.
              parts.user == nil, parts.password == nil
        else { return nil }
        parts.scheme = scheme
        parts.host = host
        if parts.path == "/", parts.query == nil, parts.fragment == nil { parts.path = "" }
        return parts.url
    }

    /// A folder as it's stored: a standardized file URL (no "..", no trailing slash
    /// differences). nil for a URL that isn't a file.
    static func folder(from url: URL) -> URL? {
        guard url.isFileURL else { return nil }
        return URL(filePath: path(of: url), directoryHint: .isDirectory)
    }

    /// A pin in its stored form: a site normalised, a folder standardized.
    static func normalized(_ url: URL) -> URL? {
        url.isFileURL ? folder(from: url) : site(from: url.absoluteString)
    }

    /// A folder's path without a trailing slash ("/" stays "/").
    static func path(of url: URL) -> String {
        var p = url.standardizedFileURL.path(percentEncoded: false)
        while p.count > 1, p.hasSuffix("/") { p.removeLast() }
        return p
    }

    /// Two pins are the same when they normalise to the same site, or name the same folder.
    static func same(_ a: URL, _ b: URL) -> Bool {
        key(a) == key(b)
    }

    /// What `same` compares, and the scene bar's identity for a pin's tile.
    static func key(_ url: URL) -> String {
        if url.isFileURL { return "folder:" + path(of: url) }
        return "site:" + (site(from: url.absoluteString)?.absoluteString ?? url.absoluteString)
    }

    /// A dropped URL as a pin: a folder (a file URL that `isDirectory` says is one) or
    /// a web address. A dropped file that isn't a folder is refused: the bar
    /// takes folders, not files (`openItems` is where files go).
    static func dropped(_ url: URL, isDirectory: (URL) -> Bool) -> URL? {
        if url.isFileURL { return isDirectory(url) ? folder(from: url) : nil }
        return site(from: url.absoluteString)
    }

    // MARK: Adding and removing

    static func sites(in scene: SavedScene) -> [URL] {
        (scene.pins ?? []).filter { kind(of: $0) == .site }
    }

    static func folders(in scene: SavedScene) -> [URL] {
        (scene.pins ?? []).filter { kind(of: $0) == .folder }
    }

    static func contains(_ url: URL, in scene: SavedScene) -> Bool {
        (scene.pins ?? []).contains { same($0, url) }
    }

    /// The scene with `url` pinned at the end, in its stored form. A site's domain
    /// joins `sites` too (once), so activity suggestions count the site as part of
    /// this scene. Unchanged when `url` is neither a site nor a folder, or is
    /// already pinned.
    static func adding(_ url: URL, to scene: SavedScene) -> SavedScene {
        guard let pin = normalized(url), !contains(pin, in: scene) else { return scene }
        var scene = scene
        scene.pins = (scene.pins ?? []) + [pin]
        if kind(of: pin) == .site, let domain = SiteDomain.domain(from: pin.absoluteString) {
            var sites = scene.sites ?? []
            if !sites.contains(domain) { sites.append(domain) }
            scene.sites = sites
        }
        return scene
    }

    /// The scene without `url`. A removed site's domain leaves `sites` unless another
    /// pinned site still has it, so taking a site out of a scene takes it out of the
    /// suggestions' picture of the scene too (sites known from saved browser tabs
    /// stay known: `knownSites` reads those from the layouts, not from `sites`).
    /// An empty list goes back to nil, as an older scene would have it.
    static func removing(_ url: URL, from scene: SavedScene) -> SavedScene {
        guard contains(url, in: scene) else { return scene }
        var scene = scene
        let kept = (scene.pins ?? []).filter { !same($0, url) }
        scene.pins = kept.isEmpty ? nil : kept
        if kind(of: url) == .site, let domain = SiteDomain.domain(from: url.absoluteString) {
            let stillNeeded = kept.contains { kind(of: $0) == .site && SiteDomain.domain(from: $0.absoluteString) == domain }
            if !stillNeeded, var sites = scene.sites {
                sites.removeAll { $0 == domain }
                scene.sites = sites.isEmpty ? nil : sites
            }
        }
        return scene
    }

    /// A moved folder pointed at where it is now, in the same place in the row.
    /// If the new folder is already pinned, the old pin just goes.
    static func replacing(_ old: URL, with new: URL, in scene: SavedScene) -> SavedScene {
        guard let new = folder(from: new), contains(old, in: scene) else { return scene }
        if contains(new, in: scene) { return removing(old, from: scene) }
        var scene = scene
        scene.pins = (scene.pins ?? []).map { same($0, old) ? new : $0 }
        return scene
    }

    // MARK: Showing

    /// A folder whose path no longer exists: the bar dims it and clicking it asks
    /// where it went. Sites are never missing.
    static func isMissing(_ url: URL, fileExists: (String) -> Bool) -> Bool {
        url.isFileURL && !fileExists(path(of: url))
    }

    /// The name under the pointer and in menus: a folder's name, a site's host
    /// (without "www.") and path.
    static func name(_ url: URL) -> String {
        if url.isFileURL {
            let p = path(of: url)
            return p == "/" ? "/" : (p as NSString).lastPathComponent
        }
        var host = url.host()?.lowercased() ?? url.absoluteString
        if host.hasPrefix("www.") { host.removeFirst(4) }
        let path = url.path(percentEncoded: false)
        return path.isEmpty || path == "/" ? host : host + path
    }

    /// The tooltip: a folder's path ("~/…" in the home folder) or a site's address.
    /// A missing folder says so, and what clicking does.
    static func help(_ url: URL, missing: Bool, home: String = NSHomeDirectory()) -> String {
        guard url.isFileURL else { return url.absoluteString }
        let label = OpenItemsPolicy.label(URL(filePath: path(of: url)), home: home)
        return missing ? "\(name(url)) isn't where it was (\(label)). Click to choose where it is now." : label
    }

    /// What the picker asks when a moved folder is clicked.
    static func movedMessage(_ url: URL, sceneName: String) -> String {
        "\(name(url)) isn't where it was. Choose where it is now, or right-click it in the dock to remove it from \(sceneName)."
    }

    /// The letter on a site's icon: the first letter or digit of its domain.
    static func initial(_ url: URL) -> String {
        let domain = SiteDomain.domain(from: url.absoluteString) ?? url.host() ?? ""
        return domain.first { $0.isLetter || $0.isNumber }.map { String($0).uppercased() } ?? "?"
    }

    /// A hue (0..<1) for a site's icon, the same on every launch (String's own hash
    /// changes per process), so a site keeps its colour.
    static func hue(_ url: URL) -> Double {
        let domain = SiteDomain.domain(from: url.absoluteString) ?? url.absoluteString
        var h: UInt32 = 5381
        for byte in domain.utf8 { h = (h &* 33) &+ UInt32(byte) }
        return Double(h % 360) / 360
    }
}

/// Reading what's in front for the menu's quick adds: the front browser tab and the
/// front Finder window's folder. Both go over AppleScript (Automation permission).
enum FrontItems {
    /// The browser to read the front tab from: the one whose window is frontmost on
    /// screen, else the first running one in `BrowserKind` order. nil if none runs.
    static func browser(frontToBack: [String], running: Set<String>) -> BrowserKind? {
        let browsers = BrowserKind.allCases.filter { $0 != .finder }
        if let id = frontToBack.first(where: { id in browsers.contains { $0.rawValue == id } }) {
            return BrowserKind(bundleID: id)
        }
        return browsers.first { running.contains($0.rawValue) }
    }

    /// Returns the front window's showing tab's URL.
    static func frontTabScript(_ kind: BrowserKind) -> String {
        let tab = kind == .safari ? "current tab" : "active tab"
        return """
        tell application id "\(kind.rawValue)"
          return URL of \(tab) of front window
        end tell
        """
    }

    /// Returns the POSIX path of the folder the front Finder window shows.
    static let frontFinderFolderScript = """
    tell application id "com.apple.finder"
      return POSIX path of ((get target of front Finder window) as alias)
    end tell
    """
}
