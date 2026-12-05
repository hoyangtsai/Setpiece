import AppKit

/// Dia (The Browser Company's Chromium browser) as a scene's browser profile: the Dia
/// profile a scene keeps to.
///
/// Dia's profiles aren't Chromium's: its `Local State` (`~/Library/Application
/// Support/Dia/User Data`) lists Chromium profiles, but one can back several of Dia's
/// profiles and its names can be stale, so it isn't read. Dia's AppleScript (Dia 1.7+)
/// names them instead: a window has `profile` elements (name, tabs) and an `active
/// profile`, `focus profile "Name" of w` switches the window to one, and `make new tab
/// at end of tabs of profile "Name" of w` opens a site in it. Profiles are kept by
/// name, the only handle the dictionary gives. No `--profile-directory`, window bounds
/// or `make new window` is known, so Dia's tabs aren't saved or restored.
///
/// The dictionary is taken from The Browser Company's own Raycast extension
/// (raycast/extensions, extensions/dia); Dia wasn't installed where this was written,
/// so it hasn't been checked against `sdef` or run.
enum DiaScripts {
    static let bundleID = "company.thebrowser.dia"
    static let appName = "Dia"

    /// The profiles' names, one per line, as the front window lists them (profiles are
    /// Dia's, so one window is enough). Empty when Dia has no window.
    static let read = """
    set LF to character id 10
    set out to ""
    tell application id "\(bundleID)"
      if (count of windows) is 0 then return ""
      set ns to name of every profile of window 1
      repeat with n in ns
        if contents of n is not missing value then set out to out & (contents of n) & LF
      end repeat
    end tell
    return out
    """

    /// Names in Dia's order, without blanks or repeats.
    static func parse(_ output: String) -> [String] {
        var seen = Set<String>()
        return output.split(whereSeparator: \.isNewline).map(String.init)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty && seen.insert($0).inserted }
    }

    /// What a script reports back.
    enum Outcome: Equatable, Sendable {
        /// The profile shows (and the site opened in it).
        case ok
        /// Dia has no profile by that name now.
        case gone
        /// Dia has no window to show it in.
        case noWindow
        /// Output this version doesn't know.
        case other(String)

        init(_ output: String) {
            switch output.trimmingCharacters(in: .whitespacesAndNewlines) {
            case "ok": self = .ok
            case "gone": self = .gone
            case "nowindow": self = .noWindow
            case let s: self = .other(s)
            }
        }
    }

    /// Sets `w` to Dia's front window and returns "nowindow" or "gone" when the
    /// profile can't be shown in it.
    private static func findProfile(_ name: String) -> String {
        let q = BrowserScripts.quoted(name)
        return """
        if (count of windows) is 0 then return "nowindow"
          set w to window 1
          if (name of every profile of w) does not contain \(q) then return "gone"
        """
    }

    /// Switches Dia's front window to the profile, unless it already shows it.
    /// Returns "ok", "gone" or "nowindow".
    static func focusScript(profile name: String) -> String {
        let q = BrowserScripts.quoted(name)
        return """
        tell application id "\(bundleID)"
          \(findProfile(name))
          set current to ""
          try
            set current to name of active profile of w
          end try
          if current is not \(q) then focus profile \(q) of w
          return "ok"
        end tell
        """
    }

    /// A pinned site: switches the front window to the profile, opens the site there
    /// as a new tab and brings Dia forward. Returns "ok", or "gone" / "nowindow" with
    /// nothing opened (the caller opens the site as usual).
    static func openScript(_ url: String, profile name: String) -> String {
        let q = BrowserScripts.quoted(name)
        return """
        tell application id "\(bundleID)"
          \(findProfile(name))
          focus profile \(q) of w
          delay 0.3
          make new tab at end of tabs of profile \(q) of w with properties {URL:\(BrowserScripts.quoted(url))}
          activate
          return "ok"
        end tell
        """
    }
}

/// The scene menu's rules for Dia's profile, pure so they can be tested.
enum SceneDiaProfiles {
    /// The menu's profiles: Dia's, then the scene's when it's gone (so it can be seen
    /// and cleared).
    static func choices(_ profiles: [String], chosen: String?) -> [String] {
        guard let chosen, !profiles.contains(chosen) else { return profiles }
        return profiles + [chosen]
    }

    /// Dia gets a menu when it's installed or the scene already names a profile.
    static func showsMenu(installed: Bool, chosen: String?) -> Bool {
        installed || chosen != nil
    }

    /// What a scene's menu says about a profile that's no longer there.
    static func goneMessage(_ name: String) -> String {
        "Dia has no profile called \(name) now. Pick another, or Any Profile."
    }

    /// One line for last-run.json, or a note, after switching in.
    static func report(_ outcome: DiaScripts.Outcome, profile: String) -> (shown: String?, note: String?) {
        switch outcome {
        case .ok: ("showing profile \(profile)", nil)
        case .gone: (nil, goneMessage(profile))
        case .noWindow: (nil, "Dia has no window open, profile \(profile) not shown")
        case .other(let s): (nil, "couldn't show profile \(profile)" + (s.isEmpty ? "" : ", Dia said \(s)"))
        }
    }
}

/// Dia's profiles for the scene menu's Dia Profile submenu, read only when a submenu
/// is built and only while Dia is running, and kept for `SceneArcSpaces.freshFor`, as
/// Arc's spaces are.
@MainActor
final class DiaProfileList {
    static let shared = DiaProfileList()
    private var last: (at: Date, result: Result<[String], Browsers.Failure>)?

    static var isRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: DiaScripts.bundleID).isEmpty
    }

    static var isInstalled: Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: DiaScripts.bundleID) != nil
    }

    /// nil when Dia isn't running (nothing is read then).
    func profiles(now: Date = .now) -> Result<[String], Browsers.Failure>? {
        guard Self.isRunning else { return nil }
        if let last, SceneArcSpaces.isFresh(readAt: last.at, now: now) { return last.result }
        let result = Browsers.run(DiaScripts.read).map(DiaScripts.parse)
        last = (now, result)
        return result
    }
}

/// Opens a scene's pinned site in the Dia profile it keeps to.
@MainActor
enum SceneDiaOpener {
    /// Dia opens `url` (it's the default browser for it) and is running.
    static func opensInDia(_ url: URL) -> Bool {
        guard DiaProfileList.isRunning,
              let app = NSWorkspace.shared.urlForApplication(toOpen: url) else { return false }
        return Bundle(url: app)?.bundleIdentifier == DiaScripts.bundleID
    }

    /// Opens the site as a tab in the profile; when that can't be done the site opens
    /// as usual. Returns a status line when something went wrong.
    static func open(_ url: URL, profile: String) -> String? {
        switch Browsers.run(DiaScripts.openScript(url.absoluteString, profile: profile)) {
        case .success(let out):
            let outcome = DiaScripts.Outcome(out)
            if outcome == .ok { return nil }
            NSWorkspace.shared.open(url)
            return outcome == .gone ? SceneDiaProfiles.goneMessage(profile) : nil
        case .failure(let f):
            NSWorkspace.shared.open(url)
            return "Couldn't open \(ScenePins.name(url)) in Dia's \(profile) profile: \(f)"
        }
    }
}

extension LayoutEngine {
    /// Switching in: shows the scene's Dia profile in Dia's front window, under the
    /// same rules as the Chromium profiles' windows (`SceneBrowserWindows.shouldRun`).
    /// Dia isn't launched for it.
    func focusDiaProfile(_ scene: SavedScene, sceneApps: Set<String>, report: inout Report) {
        guard let profile = scene.diaProfile,
              SceneBrowserWindows.shouldRun(policy: exitPolicy, browser: DiaScripts.bundleID,
                                            sceneApps: sceneApps, neverHide: neverHiddenApps),
              DiaProfileList.isRunning
        else { return }
        let outcome: DiaScripts.Outcome
        switch Browsers.run(DiaScripts.focusScript(profile: profile)) {
        case .success(let out): outcome = DiaScripts.Outcome(out)
        case .failure(let f):
            report.notes.append("\(DiaScripts.bundleID): couldn't show the scene's profile, \(f)")
            return
        }
        let (shown, note) = SceneDiaProfiles.report(outcome, profile: profile)
        if let shown { report.browserWindows.append("\(DiaScripts.bundleID): \(shown)") }
        if let note { report.notes.append("\(DiaScripts.bundleID): \(note)") }
    }
}
