import AppKit
import ApplicationServices

/// A window that exists right now, with everything the matcher needs.
struct LiveWindow {
    var element: AXUIElement
    var bundleID: String
    var title: String
    var documentURL: URL?
    var frame: CGRect
    var windowNumber: CGWindowID?
    var appIndex: Int
    /// Filled in for Safari and Chrome windows whose tabs could be read.
    var browser: BrowserWindow? = nil

    struct BrowserWindow: Equatable {
        /// The browser's own window id, for addressing it from AppleScript.
        var id: Int
        var urls: [String]
        /// 1-based.
        var activeTab: Int
        /// Chromium: the profile directory, read from the window title. Nil when unknown.
        var profile: String? = nil
        /// Arc: the window's own id and its spaces. `id` above is unused for Arc.
        var arc: ArcState? = nil
    }

    struct ArcState: Equatable {
        /// Arc's window id, which is text.
        var windowID: String
        var activeSpace: String
        var spaces: [ArcSpace]
    }
}

/// The fields `WindowMatcher` reads, so the matching rules can be tested without AX.
protocol MatchCandidate {
    var title: String { get }
    var documentURL: URL? { get }
    var frame: CGRect { get }
    var windowNumber: CGWindowID? { get }
    /// Open tabs, for browser windows whose tabs were read; nil otherwise.
    var tabURLs: [String]? { get }
    /// Chromium: the window's profile directory, when known.
    var tabProfile: String? { get }
    /// Arc: the id of the space the window shows.
    var tabSpace: String? { get }
}

extension MatchCandidate {
    var tabURLs: [String]? { nil }
    var tabProfile: String? { nil }
    var tabSpace: String? { nil }
}

extension LiveWindow: MatchCandidate {
    var tabURLs: [String]? { browser?.urls }
    var tabProfile: String? { browser?.profile }
    var tabSpace: String? { browser?.arc?.activeSpace }
}

enum LiveWindows {
    /// Standard windows of one running app, front to back, paired with window-server IDs.
    static func of(_ app: NSRunningApplication) -> [LiveWindow] {
        guard let bundleID = app.bundleIdentifier else { return [] }
        let ax = AX.application(app.processIdentifier)
        let elements = ax.windows.filter { $0.isStandardWindow && !$0.isFullScreen }
        let frames = elements.map(\.frame)
        let numbers = WindowServer.pair(axFrames: frames,
                                        with: WindowServer.windows(ownedBy: app.processIdentifier))
        return elements.indices.compactMap { i in
            guard let frame = frames[i] else { return nil }
            let w = elements[i]
            return LiveWindow(element: w, bundleID: bundleID, title: w.title,
                              documentURL: w.documentURL, frame: frame,
                              windowNumber: numbers[i], appIndex: i)
        }
    }
}
