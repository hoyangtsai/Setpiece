import AppKit
import CoreGraphics
import OSLog

private let log = Logger(subsystem: "dev.layoutkeeper.LayoutKeeper", category: "browsers")

/// A browser window's tabs as saved: their URLs in order, and which one was showing.
struct BrowserTabs: Codable, Equatable, Sendable {
    var urls: [String]
    /// 0-based index into `urls` of the tab that was showing.
    var activeIndex: Int
    /// Chromium browsers: the profile directory the window belonged to ("Default",
    /// "Profile 1"). Optional, like the fields below, so older scenes still decode.
    var profile: String? = nil
    /// Arc: the space the window showed, by id and, should the id change, by title.
    var space: String? = nil
    var spaceTitle: String? = nil
}

/// Apps whose windows' contents Setpiece reads and restores over AppleScript:
/// browsers' tabs, and the folders Finder windows show (Finder's tabs are folders).
enum BrowserKind: String, Sendable, CaseIterable {
    case safari = "com.apple.Safari"
    case chrome = "com.google.Chrome"
    case brave = "com.brave.Browser"
    case edge = "com.microsoft.edgemac"
    case arc = "company.thebrowser.Browser"
    case finder = "com.apple.finder"

    init?(bundleID: String) { self.init(rawValue: bundleID) }

    /// What a "tab" is called in notes and reports.
    var itemName: String { self == .finder ? "folders" : "tabs" }
    /// Finder's AppleScript can open a window on a folder but not add a tab to one.
    var canAddTabs: Bool { self != .finder }
    /// Chromium browsers share Chrome's AppleScript dictionary (windows, tabs,
    /// `active tab index`, and `mode` "incognito" for private and InPrivate windows).
    var isChromium: Bool { [.chrome, .brave, .edge].contains(self) }

    /// The browser's name as its window titles carry it.
    var appName: String {
        switch self {
        case .safari: "Safari"
        case .chrome: "Google Chrome"
        case .brave: "Brave Browser"
        case .edge: "Microsoft Edge"
        case .arc: "Arc"
        case .finder: "Finder"
        }
    }
}

/// One window as the browser's own AppleScript reports it.
struct ScriptWindow: Equatable, Sendable {
    /// The browser's window id (for `window id N`), not the window-server number.
    var id: Int
    var bounds: CGRect
    /// 1-based, as AppleScript counts.
    var activeTab: Int
    var urls: [String]
}

/// AppleScript text and its output format, kept free of side effects so tests can cover them.
enum BrowserScripts {
    /// One window per line: id, left,top,right,bottom, active tab (1-based), then each tab's URL,
    /// all tab-separated. URLs never contain tabs or line breaks. Chrome's incognito windows
    /// are skipped: their tabs shouldn't be written to disk.
    static func readTabs(_ kind: BrowserKind) -> String {
        if kind == .finder { return readFinderFolders }
        if kind == .arc { return ArcScripts.read }
        let activeTab = kind == .safari ? "index of current tab of w" : "active tab index of w"
        let skip = kind.isChromium ? "if mode of w is not \"incognito\" then" : "if true then"
        return """
        set TB to character id 9
        set LF to character id 10
        set out to ""
        tell application id "\(kind.rawValue)"
          repeat with w in windows
            try
              \(skip)
                set ts to tabs of w
                if (count of ts) > 0 then
                  set b to bounds of w
                  set rec to ((id of w) as text) & TB & ((item 1 of b) as integer as text) & "," & ((item 2 of b) as integer as text) & "," & ((item 3 of b) as integer as text) & "," & ((item 4 of b) as integer as text) & TB & ((\(activeTab)) as text)
                  repeat with t in ts
                    set u to URL of t
                    if u is missing value then set u to ""
                    set rec to rec & TB & u
                  end repeat
                  set out to out & rec & LF
                end if
              end if
            end try
          end repeat
        end tell
        return out
        """
    }

    /// Finder reports each tab as its own "Finder window", one folder each, front to
    /// back. Windows that aren't folders (Recents, AirDrop, a search) are skipped.
    static let readFinderFolders = """
    set TB to character id 9
    set LF to character id 10
    set out to ""
    tell application id "com.apple.finder"
      -- Address windows by id: iterating "Finder windows" yields references by index
      -- ("item 42 of every Finder window") that Finder can fail to resolve.
      repeat with wid in (get id of every Finder window)
        try
          set w to Finder window id wid
          -- Evaluate the target first: coercing the unevaluated reference to an alias fails.
          set t to (get target of w)
          set p to POSIX path of (t as alias)
          set b to bounds of w
          set out to out & ((id of w) as text) & TB & ((item 1 of b) as integer as text) & "," & ((item 2 of b) as integer as text) & "," & ((item 3 of b) as integer as text) & "," & ((item 4 of b) as integer as text) & TB & "1" & TB & p & LF
        on error errMsg
          set out to out & "#ERR" & TB & errMsg & LF
        end try
      end repeat
    end tell
    return out
    """

    /// Pairs Finder's script windows (one per tab, front to back) with its AX windows
    /// (one per window, front to back). Entries sharing a frame are tabs of one window
    /// when only one AX window has that frame, and separate stacked windows, paired in
    /// order, when several do. Returns, for each AX index, the folders it shows; the
    /// first (frontmost) is the one showing.
    static func pairFinder(scripted: [ScriptWindow], axFrames: [CGRect]) -> [Int: ScriptWindow] {
        var result: [Int: ScriptWindow] = [:]
        var claimed = Set<Int>()
        for (i, frame) in axFrames.enumerated() where !claimed.contains(i) {
            let sameFrame = axFrames.indices.filter { WindowServer.close(axFrames[$0], frame) }
            let entries = scripted.filter { WindowServer.close($0.bounds, frame) }
            guard !entries.isEmpty else { continue }
            if sameFrame.count == 1 {
                result[i] = ScriptWindow(id: entries[0].id, bounds: entries[0].bounds, activeTab: 1,
                                         urls: entries.flatMap(\.urls))
            } else {
                for (ax, entry) in zip(sameFrame, entries) { result[ax] = entry }
            }
            claimed.formUnion(sameFrame)
        }
        return result
    }

    static func parse(_ output: String) -> [ScriptWindow] {
        output.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 3, let id = Int(fields[0]), let active = Int(fields[2]) else { return nil }
            let edges = fields[1].split(separator: ",").compactMap { Double($0) }
            guard edges.count == 4 else { return nil }
            return ScriptWindow(id: id,
                                bounds: CGRect(x: edges[0], y: edges[1], width: edges[2] - edges[0], height: edges[3] - edges[1]),
                                activeTab: active, urls: Array(fields.dropFirst(3)))
        }
    }

    /// What to save for a window: tabs with no URL (a blank new tab) are dropped, and the
    /// active index follows the tab it pointed at, or the first tab if that one was dropped.
    static func savedTabs(urls all: [String], activeTab: Int) -> BrowserTabs? {
        var urls: [String] = []
        var active = 0
        for (i, url) in all.enumerated() where !url.isEmpty {
            if i == activeTab - 1 { active = urls.count }
            urls.append(url)
        }
        return urls.isEmpty ? nil : BrowserTabs(urls: urls, activeIndex: active)
    }

    /// What to save for a live window: its tabs, its Chromium profile and its Arc
    /// space. An Arc window showing an empty space still saves the space.
    static func savedTabs(_ w: LiveWindow.BrowserWindow) -> BrowserTabs? {
        var tabs = savedTabs(urls: w.urls, activeTab: w.activeTab)
        if tabs == nil, w.arc != nil { tabs = BrowserTabs(urls: [], activeIndex: 0) }
        tabs?.profile = w.profile
        if let arc = w.arc, let space = arc.spaces.first(where: { $0.id == arc.activeSpace }) {
            tabs?.space = space.id
            tabs?.spaceTitle = space.title
        }
        return tabs
    }

    /// An AppleScript string literal.
    static func quoted(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    static func boundsList(_ r: CGRect) -> String {
        let r = r.integral
        return "{\(Int(r.minX)), \(Int(r.minY)), \(Int(r.maxX)), \(Int(r.maxY))}"
    }

    /// Opens one window holding `tabs`, shows the saved tab, and puts it at `frame`.
    static func openWindow(_ kind: BrowserKind, tabs: BrowserTabs, frame: CGRect) -> String {
        if kind == .arc { return ArcScripts.openWindow(tabs) }
        guard let first = tabs.urls.first else { return "" }
        if kind == .finder {
            // One window on the folder that was showing; Finder can't add the other tabs.
            let shown = finderFolderToOpen(tabs) ?? first
            return """
            tell application id "\(kind.rawValue)"
              set w to make new Finder window to (POSIX file \(quoted(shown)))
              set bounds of w to \(boundsList(frame))
            end tell
            """
        }
        let rest = tabs.urls.dropFirst().map { "make new tab at end of tabs with properties {URL:\(quoted($0))}" }
            .joined(separator: "\n    ")
        let active = tabs.activeIndex + 1
        switch kind {
        case .finder, .arc:
            return ""   // handled above
        case .safari:
            return """
            tell application id "\(kind.rawValue)"
              make new document with properties {URL:\(quoted(first))}
              set w to front window
              tell w
                \(rest)
              end tell
              set current tab of w to tab \(active) of w
              set bounds of w to \(boundsList(frame))
            end tell
            """
        case .chrome, .brave, .edge:
            return """
            tell application id "\(kind.rawValue)"
              set w to make new window
              set URL of active tab of w to \(quoted(first))
              tell w
                \(rest)
              end tell
              set active tab index of w to \(active)
              set bounds of w to \(boundsList(frame))
            end tell
            """
        }
    }

    /// The folder a reopened Finder window shows: the tab that was in front.
    static func finderFolderToOpen(_ tabs: BrowserTabs) -> String? {
        tabs.urls.indices.contains(tabs.activeIndex) ? tabs.urls[tabs.activeIndex] : tabs.urls.first
    }

    /// Adds `missing` tabs at the end of an open window and selects tab `active` (1-based).
    static func fillWindow(_ kind: BrowserKind, id: Int, missing: [String], active: Int?) -> String {
        let adds = missing.map { "make new tab at end of tabs with properties {URL:\(quoted($0))}" }
            .joined(separator: "\n    ")
        let select = active.map {
            kind == .safari ? "set current tab of w to tab \($0) of w" : "set active tab index of w to \($0)"
        } ?? ""
        return """
        tell application id "\(kind.rawValue)"
          set w to window id \(id)
          tell w
            \(adds)
          end tell
          \(select)
        end tell
        """
    }
}

/// Tab comparison rules: which open window holds a saved window's tabs, and what it lacks.
enum TabMatching {
    /// URLs compare without their #fragment or a trailing slash, so a page that
    /// scrolled to an anchor still counts as the same tab. Folder paths keep any
    /// "#" (it can be part of a folder's name) and lose only the trailing slash.
    static func normalized(_ url: String) -> String {
        var s = url
        if s.contains("://"), let hash = s.firstIndex(of: "#") { s = String(s[..<hash]) }
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    /// Shared tabs over the smaller window's tab count: a window that gained or
    /// lost a few tabs still matches, one where every tab changed doesn't.
    static func overlap(_ a: [String], _ b: [String]) -> Double {
        let sa = Set(a.map(normalized)), sb = Set(b.map(normalized))
        guard !sa.isEmpty, !sb.isEmpty else { return 0 }
        return Double(sa.intersection(sb).count) / Double(min(sa.count, sb.count))
    }

    static let minimumOverlap = 0.5

    /// Index of the candidate sharing the most tabs, at least half of the smaller set.
    static func best(for saved: [String], among candidates: [[String]?]) -> Int? {
        best(for: saved, profile: nil, among: candidates, profiles: [])
    }

    /// Profile-aware: a window known to be in another profile never matches (its tabs
    /// would be filled in the wrong profile; restore opens a window in the saved
    /// profile instead). A window in the same profile beats one whose profile is
    /// unknown, whatever their scores; within each group the most shared tabs wins.
    static func best(for saved: [String], profile: String?, among candidates: [[String]?],
                     profiles: [String?]) -> Int? {
        var best: (index: Int, same: Bool, score: Double)?
        for (i, urls) in candidates.enumerated() {
            guard let urls else { continue }
            let theirs = profiles.indices.contains(i) ? profiles[i] : nil
            if let profile, let theirs, profile != theirs { continue }
            let same = profile != nil && theirs == profile
            let score = overlap(saved, urls)
            guard score >= minimumOverlap else { continue }
            if let b = best, (b.same ? 1 : 0, b.score) >= (same ? 1 : 0, score) { continue }
            best = (i, same, score)
        }
        return best?.index
    }

    struct Fill: Equatable {
        /// Saved tabs not open in the window, in saved order, to add at its end.
        var missing: [String]
        /// 1-based tab to select afterwards; nil when the saved tab already shows.
        var select: Int?
        var isEmpty: Bool { missing.isEmpty && select == nil }
    }

    /// What a matched window needs to hold the saved tabs. Tabs the window has
    /// beyond the saved ones are left alone: restore never closes a tab.
    static func fill(saved: BrowserTabs, live: [String], liveActive: Int) -> Fill {
        let open = Set(live.map(normalized))
        var seen = Set<String>()
        let missing = saved.urls.filter { u in
            let n = normalized(u)
            return !open.contains(n) && seen.insert(n).inserted
        }
        let after = live + missing
        guard saved.urls.indices.contains(saved.activeIndex) else { return Fill(missing: missing, select: nil) }
        let wanted = normalized(saved.urls[saved.activeIndex])
        guard let i = after.firstIndex(where: { normalized($0) == wanted }) else { return Fill(missing: missing, select: nil) }
        // Adding tabs moves the selection in Chrome, so select again whenever tabs were added.
        let select = (i + 1 == liveActive && missing.isEmpty) ? nil : i + 1
        return Fill(missing: missing, select: select)
    }
}

/// Runs the scripts. Apple Events to another app need the user's OK once per
/// browser (System Settings › Privacy & Security › Automation).
@MainActor
enum Browsers {
    struct Failure: Error, CustomStringConvertible {
        var number: Int
        var message: String
        var description: String {
            number == -1743 ? "not allowed to control it (Automation permission)" : "\(message) (\(number))"
        }
    }

    @discardableResult
    static func run(_ source: String) -> Result<String, Failure> {
        guard let script = NSAppleScript(source: source) else {
            return .failure(Failure(number: 0, message: "script didn't compile"))
        }
        var error: NSDictionary?
        let result = script.executeAndReturnError(&error)
        if let error {
            let number = error[NSAppleScript.errorNumber] as? Int ?? 0
            let message = error[NSAppleScript.errorMessage] as? String ?? "AppleScript error"
            log.error("AppleScript failed: \(message, privacy: .public) (\(number))")
            return .failure(Failure(number: number, message: message))
        }
        return .success(result.stringValue ?? "")
    }

    static func windows(_ kind: BrowserKind) -> Result<[ScriptWindow], Failure> {
        run(BrowserScripts.readTabs(kind)).map { output in
            let windows = BrowserScripts.parse(output)
            // Windows a script skipped report why as "#ERR<tab>message" lines.
            for line in output.split(separator: "\n") where line.hasPrefix("#ERR") {
                log.notice("\(kind.rawValue): skipped a window: \(line.dropFirst(5), privacy: .public)")
            }
            log.notice("\(kind.rawValue): read \(windows.count) windows: \(windows.map { "\(String(describing: $0.bounds)) \($0.urls.count) \(kind.itemName)" }, privacy: .public)")
            return windows
        }
    }

    /// Adds tab info to an app's live windows, pairing script windows to AX
    /// windows by bounds (within 3 pt, and only when exactly one fits).
    /// Returns the windows unchanged, and the failure, when tabs can't be read.
    static func withTabs(_ live: [LiveWindow], kind: BrowserKind) -> ([LiveWindow], Failure?) {
        if kind == .arc { return withArcTabs(live) }
        switch windows(kind) {
        case .failure(let failure):
            return (live, failure)
        case .success(let scripted):
            var live = live
            if kind == .finder {
                for (i, w) in BrowserScripts.pairFinder(scripted: scripted, axFrames: live.map(\.frame)) {
                    live[i].browser = .init(id: w.id, urls: w.urls, activeTab: w.activeTab)
                }
                return (live, nil)
            }
            for i in live.indices {
                let hits = scripted.filter { WindowServer.close($0.bounds, live[i].frame) }
                guard hits.count == 1 else {
                    log.notice("\(kind.rawValue): AX window at \(String(describing: live[i].frame)) matched \(hits.count) script windows")
                    continue
                }
                live[i].browser = .init(id: hits[0].id, urls: hits[0].urls, activeTab: hits[0].activeTab)
            }
            if kind.isChromium {
                let profiles = ChromiumProfiles.load(kind)
                for i in live.indices where live[i].browser != nil {
                    let title = live[i].title
                    live[i].browser?.profile = ChromiumProfiles.profile(forTitle: title, among: profiles,
                                                                        appName: kind.appName)
                }
            }
            return (live, nil)
        }
    }

    /// Arc's dictionary gives windows no bounds, so they pair to AX windows by
    /// title, then by front-to-back order (see `ArcScripts.pair`).
    private static func withArcTabs(_ live: [LiveWindow]) -> ([LiveWindow], Failure?) {
        switch run(ArcScripts.read) {
        case .failure(let failure):
            return (live, failure)
        case .success(let output):
            let scripted = ArcScripts.parse(output)
            var live = live
            let pairs = ArcScripts.pair(scriptTitles: scripted.map(\.title), axTitles: live.map(\.title))
            for (ax, s) in pairs { live[ax].browser = ArcScripts.browserWindow(scripted[s]) }
            log.notice("Arc: read \(scripted.count) windows, paired \(pairs.count) of \(live.count) AX windows")
            return (live, nil)
        }
    }

    /// Runs `/usr/bin/open` with `arguments` and waits for it to exit.
    nonisolated static func open(_ arguments: [String]) async -> Failure? {
        let status: Int32 = await withCheckedContinuation { done in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            p.arguments = arguments
            p.terminationHandler = { done.resume(returning: $0.terminationStatus) }
            do { try p.run() } catch { done.resume(returning: -1) }
        }
        return status == 0 ? nil : Failure(number: Int(status), message: "open exited with \(status)")
    }
}
