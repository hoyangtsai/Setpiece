import AppKit

/// One Arc space as its AppleScript reports it.
struct ArcSpace: Equatable, Sendable {
    var id: String
    var title: String
    /// Its tabs' URLs, pinned and unpinned, without the favorites (Arc's
    /// "topApp" tabs, which every space shares).
    var urls: [String]
    /// Arc's tab ids, parallel to `urls`.
    var tabIDs: [String] = []
}

/// One Arc window as its AppleScript reports it.
struct ArcWindow: Equatable, Sendable {
    /// Arc's window id (text).
    var id: String
    var title: String
    var activeSpace: String
    var activeTabID: String
    var spaces: [ArcSpace]

    /// 1-based index of the showing tab in the active space; 0 when it isn't there
    /// (a favorite is showing).
    var activeTab: Int {
        guard let space = spaces.first(where: { $0.id == activeSpace }),
              let i = space.tabIDs.firstIndex(of: activeTabID) else { return 0 }
        return i + 1
    }
}

/// Arc's AppleScript dictionary (checked against `sdef` of Arc 1.174): windows have
/// an id (text), a name, `active tab`, `active space` and `incognito`, but no
/// bounds; spaces have an id, a title, tabs and a `focus` command; tabs have an id,
/// a URL, a `location` ("topApp", "pinned", "unpinned") and a `select` command.
/// Spaces are the app's, not a window's: any window can show any space.
enum ArcScripts {
    static let bundleID = BrowserKind.arc.rawValue

    /// A "W" line per window (id, active space id, active tab id, then the title,
    /// last because it's free text), followed by an "S" line per space (id, title,
    /// then per tab: id, location and URL joined by character 31).
    static let read = """
    set TB to character id 9
    set LF to character id 10
    set US to character id 31
    set out to ""
    tell application id "\(bundleID)"
      repeat with w in windows
        try
          set inc to false
          try
            set inc to incognito of w
          end try
          if not inc then
            set aid to ""
            try
              set aid to id of active tab of w
            end try
            set wn to name of w
            if wn is missing value then set wn to ""
            set out to out & "W" & TB & (id of w) & TB & (id of active space of w) & TB & aid & TB & wn & LF
            repeat with s in spaces of w
              set st to title of s
              if st is missing value then set st to ""
              set rec to "S" & TB & (id of s) & TB & st
              set tids to id of tabs of s
              set turls to URL of tabs of s
              set tlocs to {}
              try
                set tlocs to location of tabs of s
              end try
              repeat with i from 1 to count of tids
                set u to item i of turls
                if u is missing value then set u to ""
                set l to ""
                if (count of tlocs) >= i then set l to item i of tlocs
                if l is missing value then set l to ""
                set rec to rec & TB & (item i of tids) & US & l & US & u
              end repeat
              set out to out & rec & LF
            end repeat
          end if
        end try
      end repeat
    end tell
    return out
    """

    static func parse(_ output: String) -> [ArcWindow] {
        var windows: [ArcWindow] = []
        for line in output.split(whereSeparator: \.isNewline) {
            let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            if f.first == "W", f.count >= 5 {
                windows.append(ArcWindow(id: f[1], title: f[4...].joined(separator: "\t"),
                                         activeSpace: f[2], activeTabID: f[3], spaces: []))
            } else if f.first == "S", f.count >= 3, !windows.isEmpty {
                var space = ArcSpace(id: f[1], title: f[2], urls: [])
                for tab in f.dropFirst(3) {
                    let parts = tab.split(separator: "\u{1F}", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
                    guard parts.count == 3, parts[1] != "topApp" else { continue }
                    space.tabIDs.append(parts[0])
                    space.urls.append(parts[2])
                }
                windows[windows.count - 1].spaces.append(space)
            }
        }
        return windows
    }

    /// Pairs script windows to AX windows (both front to back): first every title
    /// that exactly one script window and one AX window share, then, when the rest
    /// are equal in number, the rest in order. Returns AX index → script index.
    static func pair(scriptTitles: [String], axTitles: [String]) -> [Int: Int] {
        var result: [Int: Int] = [:]
        for (ax, title) in axTitles.enumerated() where !title.isEmpty {
            let s = scriptTitles.indices.filter { scriptTitles[$0] == title }
            if s.count == 1, axTitles.filter({ $0 == title }).count == 1 { result[ax] = s[0] }
        }
        let usedScript = Set(result.values)
        let restAX = axTitles.indices.filter { result[$0] == nil }
        let restScript = scriptTitles.indices.filter { !usedScript.contains($0) }
        if restAX.count == restScript.count {
            for (ax, s) in zip(restAX, restScript) { result[ax] = s }
        }
        return result
    }

    static func browserWindow(_ w: ArcWindow) -> LiveWindow.BrowserWindow {
        let urls = w.spaces.first { $0.id == w.activeSpace }?.urls ?? []
        return .init(id: 0, urls: urls, activeTab: w.activeTab,
                     arc: .init(windowID: w.id, activeSpace: w.activeSpace, spaces: w.spaces))
    }

    /// The saved space among the live ones: by id, else by title (a space made
    /// again gets a new id).
    static func space(id: String?, title: String?, in spaces: [ArcSpace]) -> ArcSpace? {
        if let id, let s = spaces.first(where: { $0.id == id }) { return s }
        if let title, !title.isEmpty, let s = spaces.first(where: { $0.title == title }) { return s }
        return nil
    }

    /// The saved tabs against a matched window: which space to switch to (nil when
    /// it already shows), what to add there and which tab to show.
    struct Plan: Equatable {
        var focus: String?
        var missing: [String]
        /// URL of the tab to select; nil when the saved one already shows.
        var select: String?
        /// The saved space no longer exists; tabs go to the space showing.
        var spaceGone: Bool
        var isEmpty: Bool { focus == nil && missing.isEmpty && select == nil }
    }

    static func plan(saved: BrowserTabs, live: LiveWindow.ArcState, liveActive: Int) -> Plan {
        let target = space(id: saved.space, title: saved.spaceTitle, in: live.spaces)
        let showing = live.spaces.first { $0.id == live.activeSpace }
        let switching = target.map { $0.id != live.activeSpace } ?? false
        let urls = (target ?? showing)?.urls ?? []
        // After switching, Arc shows whatever tab that space last showed: always select.
        let fill = TabMatching.fill(saved: saved, live: urls, liveActive: switching ? 0 : liveActive)
        let all = urls + fill.missing
        return Plan(focus: switching ? target?.id : nil, missing: fill.missing,
                    select: fill.select.flatMap { all.indices.contains($0 - 1) ? all[$0 - 1] : nil },
                    spaceGone: saved.space != nil && target == nil)
    }

    /// Switches a window to a space, adds tabs to it and selects one.
    static func fill(windowID: String, plan: Plan) -> String {
        let q = BrowserScripts.quoted
        let focus = plan.focus.map { "focus (space id \(q($0)) of w)\n  delay 0.3" } ?? ""
        let adds = plan.missing.map { "make new tab with properties {URL:\(q($0))}" }.joined(separator: "\n    ")
        return """
        tell application id "\(bundleID)"
          set w to window id \(q(windowID))
          \(focus)
          tell w
            \(adds)
          end tell
          \(plan.select.map(selectTab) ?? "")
        end tell
        """
    }

    /// Opens a window, switches it to the saved space (by id, else by title), adds
    /// the saved tabs that space doesn't have, and selects the saved tab. Arc
    /// windows can't be given bounds over AppleScript; restore places it over AX.
    static func openWindow(_ tabs: BrowserTabs) -> String {
        let q = BrowserScripts.quoted
        let urls = "{" + tabs.urls.map(q).joined(separator: ", ") + "}"
        let shown = tabs.urls.indices.contains(tabs.activeIndex) ? tabs.urls[tabs.activeIndex] : nil
        return """
        tell application id "\(bundleID)"
          make new window
          delay 0.5
          set w to front window
          set sp to missing value
          try
            set sp to space id \(q(tabs.space ?? "")) of w
          end try
          if sp is missing value then
            try
              set sp to (first space of w whose title is \(q(tabs.spaceTitle ?? "")))
            end try
          end if
          if sp is not missing value then
            focus sp
            delay 0.3
            set existing to URL of tabs of sp
          else
            set existing to URL of tabs of w
          end if
          tell w
            repeat with u in \(urls)
              if existing does not contain (contents of u) then make new tab with properties {URL:(contents of u)}
            end repeat
          end tell
          \(shown.map(selectTab) ?? "")
        end tell
        """
    }

    /// Selects the first tab of `w` showing `url` (Arc may have added a trailing slash).
    static func selectTab(_ url: String) -> String {
        let q = BrowserScripts.quoted
        return """
        try
            repeat with t in tabs of w
              set u to URL of t
              if u is \(q(url)) or u is \(q(url + "/")) then
                select t
                exit repeat
              end if
            end repeat
          end try
        """
    }
}

/// The Arc space a scene keeps to: its id and, should the id change (a space made
/// again), its title, which is also what the menu shows when the space is gone.
struct SceneArcSpace: Codable, Equatable, Sendable {
    var id: String
    var title: String
}

/// An Arc space per scene, Setpiece's counterpart of a browser profile per scene
/// (Arc's spaces are its profiles' everyday face; no file lists them, so they're read
/// over AppleScript). Switching in shows the space in Arc's front window, and the
/// scene's pinned sites open in it as tabs. The rules and scripts are pure so they can
/// be tested.
enum SceneArcSpaces {
    /// The spaces, one per line: id, then title. Spaces are Arc's, not a window's, so
    /// one window is enough: the frontmost that isn't incognito. Two Apple Events,
    /// whatever the number of spaces. Empty when Arc has no such window.
    static let read = """
    set TB to character id 9
    set LF to character id 10
    set out to ""
    tell application id "\(ArcScripts.bundleID)"
      \(frontWindow(create: false))
      if w is missing value then return ""
      set ids to id of spaces of w
      set titles to title of spaces of w
      repeat with i from 1 to count of ids
        set t to item i of titles
        if t is missing value then set t to ""
        set out to out & (item i of ids) & TB & t & LF
      end repeat
    end tell
    return out
    """

    static func parse(_ output: String) -> [ArcSpace] {
        output.split(whereSeparator: \.isNewline).compactMap { line in
            let f = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard f.count == 2, !f[0].isEmpty else { return nil }
            return ArcSpace(id: f[0], title: f[1], urls: [])
        }
    }

    /// Sets `w` to Arc's frontmost window that isn't incognito; with `create`, opens
    /// a window when there's none, else leaves `w` missing value.
    static func frontWindow(create: Bool) -> String {
        """
        set w to missing value
          repeat with wid in (get id of windows)
            set x to window id (contents of wid)
            set inc to false
            try
              set inc to incognito of x
            end try
            if not inc then
              set w to x
              exit repeat
            end if
          end repeat
        """ + (create ? """

          if w is missing value then
            make new window
            delay 0.5
            set w to front window
          end if
        """ : "")
    }

    /// Finds the space in `w` by id, else by title, as `ArcScripts.openWindow` does,
    /// focuses it and sets `found` to "ok", or leaves it "gone".
    static func focusSpace(_ space: SceneArcSpace) -> String {
        let q = BrowserScripts.quoted
        return """
        set found to "gone"
          set sp to missing value
          try
            set sp to space id \(q(space.id)) of w
          end try
          if sp is missing value then
            try
              set sp to (first space of w whose title is \(q(space.title)))
            end try
          end if
          if sp is not missing value then
            focus sp
            delay 0.3
            set found to "ok"
          end if
        """
    }

    /// Switching in: shows the space in the front window. Returns "ok" or "gone".
    static func focusScript(_ space: SceneArcSpace) -> String {
        """
        tell application id "\(ArcScripts.bundleID)"
          \(frontWindow(create: true))
          \(focusSpace(space))
          return found
        end tell
        """
    }

    /// A pinned site: shows the space in the front window, opens the site there as a
    /// new tab and brings Arc forward. A space that's gone leaves the tab in the space
    /// showing. Returns "ok" or "gone".
    static func openScript(_ url: String, in space: SceneArcSpace) -> String {
        """
        tell application id "\(ArcScripts.bundleID)"
          \(frontWindow(create: true))
          \(focusSpace(space))
          tell w to make new tab with properties {URL:\(BrowserScripts.quoted(url))}
          activate
          return found
        end tell
        """
    }

    static func found(_ output: String) -> Bool {
        output.trimmingCharacters(in: .whitespacesAndNewlines) == "ok"
    }

    /// The scene's space among Arc's, by id, else by title.
    static func live(_ chosen: SceneArcSpace, among spaces: [ArcSpace]) -> ArcSpace? {
        ArcScripts.space(id: chosen.id, title: chosen.title, in: spaces)
    }

    /// The menu's spaces: Arc's, then the scene's when it's gone (so it can be seen
    /// and cleared).
    static func choices(_ spaces: [ArcSpace], chosen: SceneArcSpace?) -> [SceneArcSpace] {
        var list = spaces.map { SceneArcSpace(id: $0.id, title: $0.title) }
        if let chosen, live(chosen, among: spaces) == nil { list.append(chosen) }
        return list
    }

    /// The id the menu ticks: the live space's (its id may have changed), else the saved one's.
    static func selection(_ chosen: SceneArcSpace?, among spaces: [ArcSpace]) -> String? {
        chosen.map { live($0, among: spaces)?.id ?? $0.id }
    }

    /// What a scene's menu says about a space that's no longer there.
    static func goneMessage(_ title: String) -> String {
        "Arc has no space called \(title) now. Pick another, or Any Space."
    }

    /// How long a read of Arc's spaces is used before Arc is asked again.
    static let freshFor: TimeInterval = 30

    static func isFresh(readAt: Date, now: Date) -> Bool {
        now >= readAt && now.timeIntervalSince(readAt) < freshFor
    }
}

/// Arc's spaces for the scene menu's Arc Space submenu, read only when a submenu is
/// built and only while Arc is running, and kept for `SceneArcSpaces.freshFor` so a
/// menu with many scenes asks Arc once.
@MainActor
final class ArcSpaceList {
    static let shared = ArcSpaceList()
    private var last: (at: Date, result: Result<[ArcSpace], Browsers.Failure>)?

    static var isRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: ArcScripts.bundleID).isEmpty
    }

    /// nil when Arc isn't running (nothing is read then).
    func spaces(now: Date = .now) -> Result<[ArcSpace], Browsers.Failure>? {
        guard Self.isRunning else { return nil }
        if let last, SceneArcSpaces.isFresh(readAt: last.at, now: now) { return last.result }
        let result = Browsers.run(SceneArcSpaces.read).map(SceneArcSpaces.parse)
        last = (now, result)
        return result
    }
}

/// Opens a scene's pinned site in the Arc space it keeps to.
@MainActor
enum SceneArcOpener {
    /// Arc opens `url` (it's the default browser for it) and is running. When Arc isn't
    /// running the site opens as usual: there's no window to show the space in yet.
    static func opensInArc(_ url: URL) -> Bool {
        guard ArcSpaceList.isRunning,
              let app = NSWorkspace.shared.urlForApplication(toOpen: url) else { return false }
        return Bundle(url: app)?.bundleIdentifier == ArcScripts.bundleID
    }

    /// Opens the site as a tab in the space. Returns a status line when something went
    /// wrong (the space is gone, or the script failed and the site opened as usual).
    static func open(_ url: URL, in space: SceneArcSpace) -> String? {
        switch Browsers.run(SceneArcSpaces.openScript(url.absoluteString, in: space)) {
        case .success(let out):
            return SceneArcSpaces.found(out) ? nil : SceneArcSpaces.goneMessage(space.title)
        case .failure(let f):
            NSWorkspace.shared.open(url)
            return "Couldn't open \(ScenePins.name(url)) in Arc's \(space.title) space: \(f)"
        }
    }
}
