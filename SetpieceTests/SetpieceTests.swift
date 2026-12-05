import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import Setpiece

/// A settings domain for one test, never the app's own, emptied when it's made and
/// again by `remove()`.
///
/// The name is fixed per test (its type and function), not random: macOS keeps a
/// preferences file for every suite name, and writes an emptied one back a minute
/// or so after it's deleted, so random names left a new file behind per test per
/// run. A fixed name reuses the same file each run, and tests running in parallel
/// still never share one (no test runs twice at once: none is parameterized).
struct ThrowawayDefaults {
    static let prefix = "dev.layoutkeeper.tests."

    let name: String
    let defaults: UserDefaults

    /// `owner` is the test's type (`Self.self`); `test` its function (`#function`).
    init(_ owner: Any.Type, _ test: String = #function) {
        name = Self.name(owner: owner, test: test)
        defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
    }

    /// "dev.layoutkeeper.tests.SettingsTests.settingsDefaultsAndStorage".
    static func name(owner: Any.Type, test: String) -> String {
        let function = test.split(separator: "(").first.map(String.init) ?? test
        let raw = "\(String(describing: owner)).\(function)"
        return prefix + String(raw.unicodeScalars.map {
            CharacterSet.alphanumerics.contains($0) || $0 == "." ? Character($0) : "_"
        })
    }

    func remove() { defaults.removePersistentDomain(forName: name) }
}

private struct FakeWindow: MatchCandidate, Equatable {
    var title = ""
    var documentURL: URL? = nil
    var frame = CGRect(x: 100, y: 100, width: 800, height: 600)
    var windowNumber: CGWindowID? = nil
}

private func snapshot(title: String = "", doc: URL? = nil, index: Int = 0,
                      number: CGWindowID? = nil) -> WindowSnapshot {
    WindowSnapshot(bundleID: "com.example", title: title, documentURL: doc, displayID: "D",
                   normalizedFrame: CGRect(x: 0, y: 0, width: 0.5, height: 0.5),
                   appIndex: index, windowNumber: number)
}

private let screen = [CGRect(x: 0, y: 0, width: 1440, height: 900)]

@Suite("Matching order")
struct MatcherTests {
    @Test func windowNumberBeatsEverythingElse() {
        let doc = URL(filePath: "/tmp/a.txt")
        let live = [FakeWindow(title: "a.txt", documentURL: doc, windowNumber: 1),
                    FakeWindow(title: "other", windowNumber: 42)]
        let saved = snapshot(title: "a.txt", doc: doc, number: 42)
        #expect(WindowMatcher.choose(for: saved, among: live, displays: screen) == 1)
    }

    @Test func documentBeatsTitle() {
        let doc = URL(filePath: "/tmp/a.txt")
        let live = [FakeWindow(title: "Notes"), FakeWindow(title: "renamed", documentURL: doc)]
        let saved = snapshot(title: "Notes", doc: doc)
        #expect(WindowMatcher.choose(for: saved, among: live, displays: screen) == 1)
    }

    @Test func staleWindowNumberFallsThroughToTitle() {
        let live = [FakeWindow(title: "Inbox", windowNumber: 7), FakeWindow(title: "Drafts", windowNumber: 8)]
        let saved = snapshot(title: "Drafts", number: 99)   // app relaunched: IDs changed
        #expect(WindowMatcher.choose(for: saved, among: live, displays: screen) == 1)
    }

    @Test func emptyTitleNeverMatchesByTitle() {
        let live = [FakeWindow(title: "x"), FakeWindow(title: "")]
        let saved = snapshot(title: "", index: 0)
        // Falls to the index rule, which picks index 0, not the empty-titled window.
        #expect(WindowMatcher.choose(for: saved, among: live, displays: screen) == 0)
    }

    @Test func indexFallbackIsClampedAndSkipsOffscreenWindows() {
        let offscreen = CGRect(x: 5000, y: 5000, width: 800, height: 600)
        let live = [FakeWindow(title: "a"), FakeWindow(title: "b", frame: offscreen), FakeWindow(title: "c")]
        // On-screen candidates are [0, 2]; saved index 5 clamps to the last of them.
        #expect(WindowMatcher.choose(for: snapshot(title: "zzz", index: 5), among: live, displays: screen) == 2)
        #expect(WindowMatcher.choose(for: snapshot(title: "zzz", index: 1), among: live, displays: screen) == 2)
    }

    @Test func barelyVisibleWindowIsNotOnScreen() {
        let sliver = CGRect(x: 1430, y: 100, width: 800, height: 600)   // 10 pt visible
        #expect(!WindowMatcher.isOnScreen(sliver, displays: screen))
        let enough = CGRect(x: 1416, y: 100, width: 800, height: 600)   // 24 pt visible
        #expect(WindowMatcher.isOnScreen(enough, displays: screen))
    }

    @Test func unmatchedFileDocumentDoesNotHijackAnotherWindow() {
        let live = [FakeWindow(title: "Untitled")]
        let saved = snapshot(title: "report.pages", doc: URL(filePath: "/tmp/report.pages"))
        #expect(WindowMatcher.choose(for: saved, among: live, displays: screen) == nil)
    }

    @Test func nonFileDocumentStillUsesIndexFallback() {
        let live = [FakeWindow(title: "x")]
        let saved = snapshot(title: "page", doc: URL(string: "https://example.com"))
        #expect(WindowMatcher.choose(for: saved, among: live, displays: screen) == 0)
    }

    @Test func assignUsesEachLiveWindowOnce() {
        let live = [FakeWindow(title: "A"), FakeWindow(title: "B")]
        let saved = [snapshot(title: "A", index: 0), snapshot(title: "A", index: 1), snapshot(title: "Q", index: 2)]
        let result = WindowMatcher.assign(saved, to: live, displays: screen)
        #expect(result.pairs.map(\.live.title) == ["A", "B"])
        #expect(result.unmatched.map(\.appIndex) == [2])
    }
}

@Suite("Window-server pairing")
struct PairingTests {
    let ax = CGRect(x: 100, y: 100, width: 800, height: 600)

    @Test func pairsWithinThreePoints() {
        let server = [ServerWindow(number: 10, bounds: ax.offsetBy(dx: 2.9, dy: -2.9))]
        #expect(WindowServer.pair(axFrames: [ax], with: server) == [10])
    }

    @Test func rejectsThreePointsOrMore() {
        let server = [ServerWindow(number: 10, bounds: ax.offsetBy(dx: 3, dy: 0))]
        #expect(WindowServer.pair(axFrames: [ax], with: server) == [nil])
    }

    @Test func ambiguousMatchGivesNoID() {
        let server = [ServerWindow(number: 10, bounds: ax), ServerWindow(number: 11, bounds: ax)]
        #expect(WindowServer.pair(axFrames: [ax], with: server) == [nil])
    }

    @Test func missingAXFrameGivesNoID() {
        #expect(WindowServer.pair(axFrames: [nil], with: [ServerWindow(number: 1, bounds: ax)]) == [nil])
    }
}

@Suite("Frame setter")
struct FrameSetterTests {
    let current = CGRect(x: 100, y: 100, width: 800, height: 600)

    @Test func skipsWithinOneAndAHalfPoints() {
        #expect(FrameSetter.plan(from: current, to: current.offsetBy(dx: 1.5, dy: -1.5)) == .none)
    }

    @Test func movesOnlyWhenSizeAlreadyMatches() {
        #expect(FrameSetter.plan(from: current, to: current.offsetBy(dx: 200, dy: 0)) == .position)
    }

    @Test func resizesOnlyWhenPositionAlreadyMatches() {
        let target = CGRect(origin: current.origin, size: CGSize(width: 1000, height: 600))
        #expect(FrameSetter.plan(from: current, to: target) == .size)
    }

    @Test func movingAndResizingSetsSizeTwice() {
        #expect(FrameSetter.plan(from: current, to: CGRect(x: 0, y: 25, width: 1440, height: 875)) == .sizePositionSize)
    }
}

@Suite("Hiding other apps")
struct HidePolicyTests {
    private func app(_ id: String, regular: Bool = true, hidden: Bool = false) -> HidePolicy.RunningApp {
        .init(bundleID: id, isRegular: regular, isHidden: hidden)
    }

    @Test func hidesOnlyRegularVisibleAppsOutsideTheScene() {
        let running = [app("com.apple.dt.Xcode"), app("com.apple.Safari"), app("com.hnc.Discord"),
                       app("com.apple.Music", hidden: true), app("com.example.agent", regular: false),
                       app("dev.layoutkeeper.LayoutKeeper")]
        let hide = HidePolicy.bundleIDsToHide(running: running, scene: ["com.apple.dt.Xcode", "com.apple.Safari"],
                                              own: "dev.layoutkeeper.LayoutKeeper")
        #expect(hide == ["com.hnc.Discord"])
    }

    private func window(_ app: String) -> WindowSnapshot {
        WindowSnapshot(bundleID: app, title: "", documentURL: nil, displayID: "D",
                       normalizedFrame: .zero, appIndex: 0, windowNumber: nil)
    }

    @Test func activatesSavedFrontmostWhenItHasAWindow() {
        let windows = [window("com.apple.Safari"), window("com.apple.dt.Xcode")]
        #expect(HidePolicy.appToActivate(frontmost: "com.apple.dt.Xcode", windows: windows) == "com.apple.dt.Xcode")
    }

    @Test func fallbackSkipsAppsWithoutSavedWindows() {
        // RunCheck's case: no saved front app, and Fork (first alphabetically) has no window.
        let windows = [window("md.obsidian"), window("com.apple.Safari")]
        #expect(HidePolicy.appToActivate(frontmost: nil, windows: windows) == "md.obsidian")
        #expect(HidePolicy.appToActivate(frontmost: "com.DanPristupov.Fork", windows: windows) == "md.obsidian")
        #expect(HidePolicy.appToActivate(frontmost: nil, windows: []) == nil)
    }

    @Test func capturedFrontAppSkipsAppsOutsideTheScene() {
        let captured: Set = ["com.apple.Safari", "md.obsidian"]
        // The terminal is frontmost but has no captured window: take the frontmost captured window's app.
        #expect(HidePolicy.frontmostSceneApp(frontmost: "com.superlogical.rex",
                                             frontToBack: ["com.superlogical.rex", "md.obsidian", "com.apple.Safari"],
                                             captured: captured) == "md.obsidian")
        #expect(HidePolicy.frontmostSceneApp(frontmost: "com.apple.Safari", frontToBack: ["md.obsidian"],
                                             captured: captured) == "com.apple.Safari")
        #expect(HidePolicy.frontmostSceneApp(frontmost: nil, frontToBack: [], captured: captured) == nil)
    }

    @Test func oldLayoutsWithoutFrontmostStillDecode() throws {
        let json = #"{"windows":[],"capturedAt":0}"#.data(using: .utf8)!
        #expect(try JSONDecoder().decode(Layout.self, from: json).frontmostBundleID == nil)
    }
}

@Suite("Scene apps")
struct SceneAppsTests {
    private func layout(_ apps: [String]) -> Layout {
        Layout(windows: apps.map {
            WindowSnapshot(bundleID: $0, title: "", documentURL: nil, displayID: "D",
                           normalizedFrame: .zero, appIndex: 0, windowNumber: nil)
        }, capturedAt: Date(timeIntervalSince1970: 0))
    }

    @Test func appsComeFromSavedWindowsOnly() {
        var scene = SavedScene(name: "RunCheck", bundleIDs: ["com.figma.Desktop", "md.obsidian", "com.apple.Safari"])
        scene.layouts["laptop"] = layout(["md.obsidian", "com.apple.Safari", "md.obsidian"])
        // Figma has no saved window, so it isn't listed here (it stays in the app list
        // all the same: see "Creating scenes"); no duplicates.
        #expect(scene.appsWithSavedWindows == ["com.apple.Safari", "md.obsidian"])
    }

    @Test func appsInAnyDisplaySetupAreKept() {
        var scene = SavedScene(name: "Desk", bundleIDs: [])
        scene.layouts["laptop"] = layout(["md.obsidian"])
        scene.layouts["laptop+monitor"] = layout(["com.apple.dt.Xcode"])
        #expect(scene.appsWithSavedWindows == ["com.apple.dt.Xcode", "md.obsidian"])
    }
}

@Suite("Creating scenes")
struct CreatingScenesTests {
    private func window(_ app: String, x: CGFloat = 0) -> WindowSnapshot {
        WindowSnapshot(bundleID: app, title: "", documentURL: nil, displayID: "D",
                       normalizedFrame: CGRect(x: x, y: 0, width: 0.5, height: 0.5), appIndex: 0, windowNumber: nil)
    }

    private func running(_ id: String, _ name: String, regular: Bool = true) -> AddApp.Running {
        AddApp.Running(bundleID: id, name: name, isRegular: regular)
    }

    @Test func pickListIsRunningRegularAppsWithoutSetpieceSortedByName() {
        let choices = PickApps.choices(running: [
            running("com.apple.Safari", "Safari"),
            running("md.obsidian", "Obsidian"),
            running("com.apple.dock", "Dock", regular: false),
            running("dev.layoutkeeper.LayoutKeeper", "Setpiece"),
            running("com.figma.Desktop", "Figma"),
            running("md.obsidian", "Obsidian"),          // a second copy running
        ], own: "dev.layoutkeeper.LayoutKeeper")
        #expect(choices.map(\.name) == ["Figma", "Obsidian", "Safari"])
    }

    @Test func pickedAppsKeepTheListOrder() {
        let choices = [AddApp.Choice(bundleID: "com.figma.Desktop", name: "Figma"),
                       AddApp.Choice(bundleID: "md.obsidian", name: "Obsidian"),
                       AddApp.Choice(bundleID: "com.apple.Safari", name: "Safari")]
        #expect(PickApps.picked(["com.apple.Safari", "com.figma.Desktop", "gone.app"], in: choices)
                == ["com.figma.Desktop", "com.apple.Safari"])
    }

    @Test func aPickMakesTheSceneWithItsAppsAndTheirWindows() {
        let now = Date(timeIntervalSince1970: 100)
        let open = [window("com.apple.Safari", x: 0.1), window("md.obsidian", x: 0.2),
                    window("com.apple.Safari", x: 0.3), window("com.apple.Notes")]   // Notes wasn't picked
        let scene = PickApps.creating(name: "Writing", picked: ["md.obsidian", "com.apple.Safari", "com.apple.TextEdit"],
                                      windows: open, setupKey: "desk", now: now)
        #expect(scene.name == "Writing")
        #expect(scene.bundleIDs == ["md.obsidian", "com.apple.Safari", "com.apple.TextEdit"])   // TextEdit: no window, still in
        #expect(scene.layouts.keys.sorted() == ["desk"])
        #expect(scene.layouts["desk"]?.windows.map(\.bundleID) == ["md.obsidian", "com.apple.Safari", "com.apple.Safari"])
        #expect(scene.layouts["desk"]?.capturedAt == now)
        #expect(scene.layouts["desk"]?.frontmostBundleID == nil)
    }

    @Test func aPickWithNoWindowsOpenMakesNoLayout() {
        let scene = PickApps.creating(name: "Later", picked: ["com.apple.TextEdit"], windows: [], setupKey: "desk", now: .now)
        #expect(scene.bundleIDs == ["com.apple.TextEdit"])
        #expect(scene.layouts.isEmpty)
    }

    @Test func nameDefaultsAndRefusesATakenName() {
        let existing = [SavedScene(name: "Scene 1", bundleIDs: []), SavedScene(name: "Code", bundleIDs: [])]
        #expect(PickApps.name("  ", existing: existing) == "Scene 3")
        #expect(PickApps.name(" Writing ", existing: existing) == "Writing")
        #expect(PickApps.error(name: "Writing", checked: 2, existing: existing) == nil)
        #expect(PickApps.error(name: "Code ", checked: 2, existing: existing) == "You already have a scene called Code")
        #expect(PickApps.error(name: "Writing", checked: 0, existing: existing) != nil)
    }

    @Test func captureKeepsChosenAppsWithoutWindowsAndAddsAppsWithWindows() {
        // Obsidian was added with no window open; the capture found Safari and Xcode.
        #expect(CapturedApps.merged(kept: ["com.apple.Safari", "md.obsidian"],
                                    saved: ["com.apple.Safari", "com.apple.dt.Xcode"])
                == ["com.apple.Safari", "md.obsidian", "com.apple.dt.Xcode"])
    }

    @Test func captureIntoANewSceneTakesTheAppsWithWindows() {
        // New Scene from Open Windows: an empty list, so exactly the apps with windows.
        #expect(CapturedApps.merged(kept: [], saved: ["com.apple.Safari", "md.obsidian"])
                == ["com.apple.Safari", "md.obsidian"])
    }

    @Test func removeAppStillTakesOutAWindowlessApp() {
        var scene = SavedScene(name: "Code", bundleIDs: ["com.apple.Safari", "md.obsidian"])
        scene.layouts["desk"] = Layout(windows: [window("com.apple.Safari")], capturedAt: .now)
        scene.bundleIDs = CapturedApps.merged(kept: scene.bundleIDs, saved: scene.appsWithSavedWindows)
        #expect(scene.bundleIDs == ["com.apple.Safari", "md.obsidian"])
        #expect(RemoveApp.removing("md.obsidian", from: scene).bundleIDs == ["com.apple.Safari"])
    }

    // MARK: Keep the layout from before

    private let sceneID = UUID()

    /// The same scene (one ID) with its windows at `x`.
    private func scene(_ apps: [String], x: CGFloat) -> SavedScene {
        var scene = SavedScene(id: sceneID, name: "Code", bundleIDs: apps)
        scene.layouts["desk"] = Layout(windows: apps.map { window($0, x: x) }, capturedAt: Date(timeIntervalSince1970: x))
        return scene
    }

    @Test func keepTheLayoutFromBeforePutsBackWhatTheUpdateReplaced() {
        let before = scene(["com.apple.Safari"], x: 0.1)
        var after = before
        after.layouts["desk"] = Layout(windows: [window("com.apple.Safari", x: 0.5), window("md.obsidian")],
                                       capturedAt: .now)
        after.bundleIDs = ["com.apple.Safari", "md.obsidian"]
        after.note = SceneNote(text: "left off here")   // not part of the layout
        let undo = LayoutUndo.recording(before: before, after: after, previous: nil)
        let reverted = undo?.reverted(after)
        #expect(reverted?.layouts == before.layouts)
        #expect(reverted?.bundleIDs == ["com.apple.Safari"])
        #expect(reverted?.note == after.note)
    }

    @Test func nothingToKeepOnceTheSceneChangedAgainOrForAnotherScene() {
        let before = scene(["com.apple.Safari"], x: 0.1)
        let after = scene(["com.apple.Safari"], x: 0.5)
        let undo = LayoutUndo.recording(before: before, after: after, previous: nil)
        #expect(undo != nil)
        #expect(undo?.reverted(AddApp.adding("md.obsidian", windows: [], setupKey: "desk", to: after, now: .now)) == nil)
        #expect(undo?.reverted(SavedScene(name: "Other", bundleIDs: [])) == nil)
        #expect(LayoutUndo.recording(before: after, after: after, previous: nil) == nil)   // nothing changed
    }

    @Test func updatesInARowGoBackToBeforeTheFirst() {
        // Learning saves at each pause in a drag: Keep the Layout from Before undoes the run.
        let first = scene(["com.apple.Safari"], x: 0.1)
        let second = scene(["com.apple.Safari"], x: 0.2)
        let third = scene(["com.apple.Safari"], x: 0.3)
        let undo = LayoutUndo.recording(before: second, after: third,
                                        previous: LayoutUndo.recording(before: first, after: second, previous: nil))
        #expect(undo?.reverted(third)?.layouts == first.layouts)
        // Back where the run started: nothing left to undo.
        #expect(LayoutUndo.recording(before: third, after: first, previous: undo) == nil)
    }
}

@Suite("Adding apps by name")
struct AddingAppsByNameTests {
    private let own = "dev.layoutkeeper.LayoutKeeper"

    private func app(_ id: String, _ name: String, running: Bool = false) -> AppSearch.App {
        AppSearch.App(bundleID: id, name: name, isRunning: running)
    }

    private func installed(_ id: String, _ name: String) -> InstalledApp {
        InstalledApp(bundleID: id, name: name, url: URL(fileURLWithPath: "/Applications/\(name).app"))
    }

    private var library: [AppSearch.App] {
        [app("com.figma.Desktop", "Figma"), app("com.apple.dt.Xcode", "Xcode"),
         app("com.microsoft.VSCode", "Visual Studio Code"), app("com.apple.Safari", "Safari", running: true),
         app("org.mozilla.firefox", "Firefox"), app("com.apple.Notes", "Notes", running: true),
         app("com.notability.app", "Notability"), app("com.example.cafe", "Café Menu")]
    }

    @Test func figFindsFigma() {
        #expect(AppSearch.matches("fig", in: library).map(\.name) == ["Figma"])
        #expect(AppSearch.matches("FIG", in: library).map(\.name) == ["Figma"])
    }

    @Test func codeFindsVisualStudioCodeByItsWordThenXcodeInsideItsName() {
        #expect(AppSearch.matches("code", in: library).map(\.name) == ["Visual Studio Code", "Xcode"])
        #expect(AppSearch.matches("studio", in: library).map(\.name) == ["Visual Studio Code"])
        #expect(AppSearch.matches("vis code", in: library).map(\.name) == ["Visual Studio Code"])
    }

    @Test func caseAndAccentsDontMatter() {
        #expect(AppSearch.matches("cafe", in: library).map(\.name) == ["Café Menu"])
        #expect(AppSearch.matches("  CAFÉ ", in: library).map(\.name) == ["Café Menu"])
        #expect(AppSearch.fold("Café ") == AppSearch.fold("cafe"))
    }

    @Test func theWholeNameComesFirstThenTheStartThenRunningApps() {
        // "notes" is Notes exactly; "not" starts both, and the running one comes first.
        #expect(AppSearch.matches("notes", in: library).first?.name == "Notes")
        #expect(AppSearch.matches("not", in: library).map(\.name) == ["Notes", "Notability"])
        #expect(AppSearch.matches("notab", in: library).map(\.name) == ["Notability"])
    }

    @Test func oneLetterMatchesOnlyAStartAndTheBundleIDNeedsThree() {
        // "x" starts Xcode; it's inside Firefox, but one letter would match too much.
        #expect(AppSearch.matches("x", in: library).map(\.name) == ["Xcode"])
        #expect(AppSearch.matches("vscode", in: library).map(\.name) == ["Visual Studio Code"])
        #expect(AppSearch.matches("mozilla", in: library).map(\.name) == ["Firefox"])
        #expect(AppSearch.matches("mo", in: library).isEmpty)   // too short for the bundle ID
    }

    @Test func aBlankSearchKeepsTheListAndAMissShowsScenesWords() {
        #expect(AppSearch.matches("  ", in: library) == library)
        #expect(AppSearch.matches("figmaa", in: library).isEmpty)
        #expect(AppSearch.noMatch(" Figmaa ") == "No app called Figmaa")
    }

    @Test func candidatesAreRunningAndInstalledAppsOutsideTheSceneWithoutSetpiece() {
        let running = [AddApp.Running(bundleID: "com.apple.Safari", name: "Safari", isRegular: true),
                       AddApp.Running(bundleID: own, name: "Setpiece", isRegular: true),
                       AddApp.Running(bundleID: "com.example.menubar", name: "Timer", isRegular: false),
                       AddApp.Running(bundleID: "com.apple.dt.Xcode", name: "Xcode", isRegular: true)]
        let found = AppSearch.candidates(
            running: running,
            installed: [installed("com.apple.Safari", "Safari Copy"), installed("com.figma.Desktop", "Figma"),
                        installed(own, "Setpiece"), installed("com.example.menubar", "Timer"),
                        installed("com.apple.dt.Xcode", "Xcode"), installed("com.figma.Desktop", "Figma Beta")],
            excluding: ["com.apple.dt.Xcode"], own: own)
        #expect(found == [app("com.figma.Desktop", "Figma"),
                          app("com.apple.Safari", "Safari", running: true),     // its running name wins
                          app("com.example.menubar", "Timer", running: true)])  // running, just not in the Dock
    }

    @Test func thePickShowsRunningAppsUntilANameIsTyped() {
        let all = library.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        #expect(PickApps.visible(query: "", candidates: all, checked: []).map(\.name) == ["Notes", "Safari"])
        // A non-running app checked after a search stays in view.
        #expect(PickApps.visible(query: "", candidates: all, checked: ["com.figma.Desktop"]).map(\.name)
                == ["Figma", "Notes", "Safari"])
        #expect(PickApps.visible(query: "fig", candidates: all, checked: []).map(\.name) == ["Figma"])
        #expect(PickApps.visible(query: "zzz", candidates: all, checked: []).isEmpty)
        #expect(PickApps.picked(["com.apple.Safari", "com.figma.Desktop"], in: all) == ["com.figma.Desktop", "com.apple.Safari"])
    }

    @Test func addAppByNameListsAndMovesTheHighlightWithinIt() {
        #expect(AddAppByName.shown(query: "code", candidates: library).map(\.name) == ["Visual Studio Code", "Xcode"])
        #expect(AddAppByName.moved(0, by: 1, count: 2) == 1)
        #expect(AddAppByName.moved(1, by: 1, count: 2) == 1)
        #expect(AddAppByName.moved(0, by: -1, count: 2) == 0)
        #expect(AddAppByName.moved(0, by: 1, count: 0) == nil)
    }

    @Test func installedAppsAreReadFromTheApplicationsFolders() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("lk-apps-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        func bundle(_ path: String, id: String?, backgroundOnly: Bool = false) throws {
            let contents = root.appendingPathComponent(path).appendingPathComponent("Contents")
            try fm.createDirectory(at: contents, withIntermediateDirectories: true)
            var info: [String: Any] = [:]
            if let id { info["CFBundleIdentifier"] = id }
            if backgroundOnly { info["LSBackgroundOnly"] = true }
            #expect((info as NSDictionary).write(to: contents.appendingPathComponent("Info.plist"), atomically: true))
        }
        try bundle("A/Figma.app", id: "com.figma.Desktop")
        try bundle("A/Office/Word.app", id: "com.microsoft.Word")     // an app's own folder
        try bundle("A/Helper.app", id: "com.example.helper", backgroundOnly: true)
        try bundle("A/Broken.app", id: nil)
        try bundle("B/Figma.app", id: "com.figma.Desktop")              // the first folder's copy wins
        try bundle("B/Xcode.app", id: "com.apple.dt.Xcode")
        let apps = InstalledApps.scan([root.appendingPathComponent("A"), root.appendingPathComponent("B"),
                                       root.appendingPathComponent("missing")])
        #expect(apps.map(\.bundleID).sorted() == ["com.apple.dt.Xcode", "com.figma.Desktop", "com.microsoft.Word"])
        #expect(apps.first { $0.bundleID == "com.figma.Desktop" }?.url.path.contains("/A/") == true)
        #expect(apps.first { $0.bundleID == "com.apple.dt.Xcode" }?.name == "Xcode")
    }

    @Test func theScanLooksInTheUsualFoldersAndRunsAgainOnlyAfterAWhile() {
        let folders = InstalledApps.folders(home: URL(fileURLWithPath: "/Users/someone")).map(\.path)
        #expect(folders == ["/Applications", "/Applications/Utilities", "/System/Applications",
                            "/System/Applications/Utilities", "/Users/someone/Applications"])
        let then = Date(timeIntervalSince1970: 1000)
        #expect(InstalledApps.isStale(scannedAt: nil, now: then))
        #expect(!InstalledApps.isStale(scannedAt: then, now: then.addingTimeInterval(10)))
        #expect(InstalledApps.isStale(scannedAt: then, now: then.addingTimeInterval(30)))
    }
}

@Suite("Starting desk")
struct StartingDeskTests {
    private let display = Display(id: "MAIN", bounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
                                  visibleFrame: CGRect(x: 0, y: 25, width: 1440, height: 800))
    private let now = Date(timeIntervalSince1970: 500)

    /// The tiles in points on `visible`, for exact comparisons.
    private func frames(_ count: Int, on visible: CGRect) -> [CGRect] {
        PickApps.deskTiles(count: count, visible: visible).map {
            CGRect(x: visible.minX + $0.minX * visible.width, y: visible.minY + $0.minY * visible.height,
                   width: $0.width * visible.width, height: $0.height * visible.height)
        }
    }

    private func same(_ a: [CGRect], _ b: [CGRect]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { r, s in
            [r.minX - s.minX, r.minY - s.minY, r.width - s.width, r.height - s.height].allSatisfy { abs($0) < 0.001 }
        }
    }

    // The automatic arrangement: a 10 pt margin, 10 pt between tiles.

    @Test func oneAppFillsTheDisplayInsideTheMargin() {
        let visible = display.visibleFrame          // 1440 × 800 at (0, 25)
        #expect(PickApps.deskTiling(count: 1, visible: visible) == .fill)
        #expect(same(frames(1, on: visible), [CGRect(x: 10, y: 35, width: 1420, height: 780)]))
    }

    @Test func twoAppsSitSideBySide() {
        let visible = display.visibleFrame
        #expect(PickApps.deskTiling(count: 2, visible: visible) == .sideBySide)
        #expect(same(frames(2, on: visible), [CGRect(x: 10, y: 35, width: 705, height: 780),
                                              CGRect(x: 725, y: 35, width: 705, height: 780)]))
    }

    @Test func threeAppsAreMainAndStack() {
        let visible = display.visibleFrame
        #expect(PickApps.deskTiling(count: 3, visible: visible) == .mainAndStack)
        let main = 1420.0 * 2 / 3
        #expect(same(frames(3, on: visible), [
            CGRect(x: 10, y: 35, width: main - 5, height: 780),
            CGRect(x: 10 + main + 5, y: 35, width: 1420 - main - 5, height: 385),
            CGRect(x: 10 + main + 5, y: 430, width: 1420 - main - 5, height: 385),
        ]))
    }

    @Test func threeAppsOnAnUltraWideDisplayTakeThirds() {
        let visible = CGRect(x: 0, y: 25, width: 3440, height: 1415)   // 2.43:1
        #expect(PickApps.deskTiling(count: 3, visible: visible) == .thirds)
        let third = 3420.0 / 3
        #expect(same(frames(3, on: visible), [
            CGRect(x: 10, y: 35, width: third - 5, height: 1395),
            CGRect(x: 10 + third + 5, y: 35, width: third - 10, height: 1395),
            CGRect(x: 10 + 2 * third + 5, y: 35, width: third - 5, height: 1395),
        ]))
        // Just under 2.2:1 is still main and stack; two apps there still sit side by side.
        #expect(PickApps.deskTiling(count: 3, visible: CGRect(x: 0, y: 0, width: 2190, height: 1000)) == .mainAndStack)
        #expect(PickApps.deskTiling(count: 3, visible: CGRect(x: 0, y: 0, width: 2200, height: 1000)) == .thirds)
        #expect(PickApps.deskTiling(count: 2, visible: visible) == .sideBySide)
    }

    @Test func fourAppsTakeAGridFilledRowByRow() {
        let visible = display.visibleFrame
        #expect(PickApps.deskTiling(count: 4, visible: visible) == .grid)
        #expect(same(frames(4, on: visible), [
            CGRect(x: 10, y: 35, width: 705, height: 385), CGRect(x: 725, y: 35, width: 705, height: 385),
            CGRect(x: 10, y: 430, width: 705, height: 385), CGRect(x: 725, y: 430, width: 705, height: 385),
        ]))
    }

    @Test func onAPortraitDisplayTwoOrThreeStackInRows() {
        let visible = CGRect(x: 0, y: 0, width: 1080, height: 1895)   // 1.75 times as tall
        #expect(PickApps.deskTiling(count: 1, visible: visible) == .fill)
        #expect(PickApps.deskTiling(count: 2, visible: visible) == .rows)
        #expect(PickApps.deskTiling(count: 3, visible: visible) == .rows)
        #expect(PickApps.deskTiling(count: 4, visible: visible) == .grid)
        #expect(same(frames(3, on: visible), [
            CGRect(x: 10, y: 10, width: 1060, height: 625 - 5),
            CGRect(x: 10, y: 10 + 625 + 5, width: 1060, height: 625 - 10),
            CGRect(x: 10, y: 10 + 1250 + 5, width: 1060, height: 625 - 5),
        ]))
        // Under 1.2 times as tall counts as landscape.
        #expect(PickApps.deskTiling(count: 3, visible: CGRect(x: 0, y: 0, width: 1000, height: 1190)) == .mainAndStack)
        #expect(PickApps.deskTiling(count: 3, visible: CGRect(x: 0, y: 0, width: 1000, height: 1200)) == .rows)
    }

    @Test func aGridsShortLastRowSharesItsWidth() {
        // Past four the desk stops, but the grid itself goes on: ⌈√n⌉ columns.
        let five = PickApps.deskUnits(.grid, count: 5)
        #expect(five.map(\.minY) == [0, 0, 0, 0.5, 0.5])
        #expect(five.prefix(3).allSatisfy { abs($0.width - 1.0 / 3) < 1e-9 })
        #expect(five.suffix(2).map(\.width) == [0.5, 0.5])
        #expect(PickApps.deskUnits(.grid, count: 9).map(\.width).allSatisfy { abs($0 - 1.0 / 3) < 1e-9 })
        #expect(PickApps.deskUnits(.mainAndStack, count: 1) == [CGRect(x: 0, y: 0, width: 2.0 / 3, height: 1)])
    }

    @Test func moreThanFourStillGetFourTiles() {
        let four = PickApps.deskTiles(count: 4, visible: display.visibleFrame)
        #expect(PickApps.deskTiles(count: 7, visible: display.visibleFrame) == four)
        #expect(PickApps.deskTiles(count: 0, visible: display.visibleFrame).isEmpty)
        #expect(PickApps.deskTiles(count: 2, visible: .zero).isEmpty)
    }

    @Test func theCaptionSaysWhenTheRestWait() {
        #expect(PickApps.deskCaption(checked: 4).hasPrefix("Setpiece lays out a starting desk"))
        #expect(PickApps.deskCaption(checked: 5)
                == "The first four open; the rest wait in the scene bar. Move things and Setpiece remembers.")
    }

    @Test func theNewSceneHasItsAppsAndOneSlotEachOnTheMainDisplay() {
        let picked = ["com.figma.Desktop", "com.apple.dt.Xcode", "com.figma.Desktop"]   // twice: once
        let scene = PickApps.startingDesk(name: "Design", picked: picked, display: display, setupKey: "desk", now: now)
        #expect(scene.name == "Design")
        #expect(scene.bundleIDs == ["com.figma.Desktop", "com.apple.dt.Xcode"])
        #expect(scene.arrangement == nil)       // saved frames: moving things is remembered, not re-tiled
        #expect(scene.layouts.keys.sorted() == ["desk"])
        let layout = scene.layouts["desk"]
        #expect(layout?.capturedAt == now)
        #expect(layout?.frontmostBundleID == "com.figma.Desktop")
        #expect(layout?.windows.map(\.bundleID) == ["com.figma.Desktop", "com.apple.dt.Xcode"])
        #expect(layout?.windows.map(\.normalizedFrame) == PickApps.deskTiles(count: 2, visible: display.visibleFrame))
        #expect(layout?.windows.allSatisfy {
            $0.displayID == "MAIN" && $0.title.isEmpty && $0.documentURL == nil && $0.appIndex == 0
                && $0.windowNumber == nil && $0.tabs == nil
        } == true)
    }

    @Test func pastFourTheRestJoinWithNoWindow() {
        let picked = (1...6).map { "app.\($0)" }
        let scene = PickApps.startingDesk(name: "Busy", picked: picked, display: display, setupKey: "desk", now: now)
        #expect(scene.bundleIDs == picked)
        #expect(scene.layouts["desk"]?.windows.map(\.bundleID) == Array(picked.prefix(PickApps.maxOnDesk)))
    }

    @Test func noDisplayMeansJustTheApps() {
        let scene = PickApps.startingDesk(name: "Away", picked: ["com.apple.Notes"], display: nil, setupKey: "", now: now)
        #expect(scene.bundleIDs == ["com.apple.Notes"])
        #expect(scene.layouts.isEmpty)
    }

    @Test func restorePutsAnAppsFrontWindowInItsSlot() throws {
        // A slot has no title or document, so restore matches the app's first window
        // on screen, whichever window a freshly launched app opens.
        let scene = PickApps.startingDesk(name: "Design", picked: ["com.example"], display: display, setupKey: "desk", now: now)
        let slot = try #require(scene.layouts["desk"]?.windows.first)
        let live = [FakeWindow(title: "Untitled"), FakeWindow(title: "Other")]
        #expect(WindowMatcher.choose(for: slot, among: live, displays: screen) == 0)
    }
}

@Suite("Starting desk leaves the scene bar free")
struct StartingDeskBarStripTests {
    private let display = Display(id: "MAIN", bounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
                                  visibleFrame: CGRect(x: 0, y: 25, width: 1440, height: 800))
    private let now = Date(timeIntervalSince1970: 500)

    /// The tiles in points on `visible`, for exact comparisons.
    private func frames(_ count: Int, on visible: CGRect, strip: CGFloat) -> [CGRect] {
        PickApps.deskTiles(count: count, visible: visible, barStrip: strip).map {
            CGRect(x: visible.minX + $0.minX * visible.width, y: visible.minY + $0.minY * visible.height,
                   width: $0.width * visible.width, height: $0.height * visible.height)
        }
    }

    private func close(_ a: CGRect, _ b: CGRect) -> Bool {
        [a.minX - b.minX, a.minY - b.minY, a.width - b.width, a.height - b.height].allSatisfy { abs($0) < 0.001 }
    }

    // The strip is the bar's height + 6, else 76, at most a third of the height.
    @Test func theStripIsTheBarsHeightAndSixPoints() {
        #expect(PickApps.barStrip(visibleHeight: 800, barHeight: 60) == 66)
        #expect(PickApps.barStrip(visibleHeight: 800, barHeight: 44.5) == 50.5)
    }

    @Test func withNoBarToMeasureItIs76Points() {
        #expect(PickApps.barStrip(visibleHeight: 800, barHeight: nil) == 76)
        #expect(PickApps.barStrip(visibleHeight: 800, barHeight: 0) == 76)
    }

    @Test func itNeverTakesMoreThanAThirdOfTheHeight() {
        #expect(PickApps.barStrip(visibleHeight: 150, barHeight: 60) == 50)
        #expect(PickApps.barStrip(visibleHeight: 150, barHeight: nil) == 50)
        #expect(PickApps.barStrip(visibleHeight: 0, barHeight: 60) == 0)
        // Passed straight to the tiles, a too-big strip is still held to a third.
        #expect(PickApps.deskTiles(count: 1, visible: display.visibleFrame, barStrip: 5000)
                == PickApps.deskTiles(count: 1, visible: display.visibleFrame, barStrip: 800.0 / 3))
    }

    @Test func onlyTheBarsDisplayLeavesItsStrip() {
        // The bar on this display (main, or picked by name): its strip is left.
        #expect(PickApps.deskBarStrip(display: display, barDisplay: .main, barScreenID: "MAIN", barHeight: 60) == 66)
        #expect(PickApps.deskBarStrip(display: display, barDisplay: .display("MAIN"), barScreenID: "MAIN",
                                      barHeight: nil) == 76)
        // The bar on another display, or no display for it: the whole frame is tiled.
        #expect(PickApps.deskBarStrip(display: display, barDisplay: .main, barScreenID: "SIDE", barHeight: 60) == 0)
        #expect(PickApps.deskBarStrip(display: display, barDisplay: .display("SIDE"), barScreenID: "SIDE",
                                      barHeight: 60) == 0)
        #expect(PickApps.deskBarStrip(display: display, barDisplay: .main, barScreenID: nil, barHeight: nil) == 0)
        // A bar that follows the pointer can come here any time.
        #expect(PickApps.deskBarStrip(display: display, barDisplay: .pointer, barScreenID: "SIDE", barHeight: 60) == 66)
    }

    @Test func theStripComesOffTheBottom() {
        // 800 visible, 66 strip: one app fills 10...724 below the top margin, ending 10 pt above the strip.
        let one = frames(1, on: display.visibleFrame, strip: 66)
        #expect(one.count == 1)
        #expect(close(one[0], CGRect(x: 10, y: 35, width: 1420, height: 714)))
        #expect(abs(one[0].maxY - (display.visibleFrame.maxY - 66 - PickApps.deskMargin)) < 0.001)
        // Two side by side: same top and height, the bottom strip free under both.
        let two = frames(2, on: display.visibleFrame, strip: 66)
        #expect(two.allSatisfy { abs($0.minY - 35) < 0.001 && abs($0.height - 714) < 0.001 })
        #expect(close(two[0], CGRect(x: 10, y: 35, width: 705, height: 714)))
        // A grid: the bottom row ends above the strip; rows share the shorter height.
        let four = frames(4, on: display.visibleFrame, strip: 66)
        #expect(four.allSatisfy { $0.maxY <= display.visibleFrame.maxY - 66 - PickApps.deskMargin + 0.001 })
        #expect(close(four[0], CGRect(x: 10, y: 35, width: 705, height: 352)))
        #expect(close(four[3], CGRect(x: 725, y: 397, width: 705, height: 352)))
    }

    @Test func theArrangementIsStillPickedFromTheWholeFrame() {
        // 2100×1000 is under 2.2:1, so three apps are main and stack; with the strip off,
        // 2100×924 would be over 2.2:1 (thirds). The whole frame decides.
        let visible = CGRect(x: 0, y: 0, width: 2100, height: 1000)
        #expect(PickApps.deskTiling(count: 3, visible: visible) == .mainAndStack)
        let three = frames(3, on: visible, strip: 76)
        #expect(close(three[0], CGRect(x: 10, y: 10, width: 2080.0 * 2 / 3 - 5, height: 904)))
        #expect(three.allSatisfy { $0.maxY <= 1000 - 76 - 10 + 0.001 })
    }

    @Test func noStripTilesTheWholeVisibleFrameAsBefore() {
        #expect(PickApps.deskTiles(count: 3, visible: display.visibleFrame, barStrip: 0)
                == PickApps.deskTiles(count: 3, visible: display.visibleFrame))
        #expect(PickApps.deskTiles(count: 3, visible: display.visibleFrame, barStrip: -20)
                == PickApps.deskTiles(count: 3, visible: display.visibleFrame))
    }

    @Test func theNewScenesSlotsLeaveTheStripFree() {
        let strip = PickApps.deskBarStrip(display: display, barDisplay: .main, barScreenID: "MAIN", barHeight: 60)
        let picked = ["com.figma.Desktop", "com.apple.dt.Xcode", "com.apple.Notes"]
        let scene = PickApps.startingDesk(name: "Design", picked: picked, display: display, barStrip: strip,
                                          setupKey: "desk", now: now)
        let slots = scene.layouts["desk"]?.windows.map(\.normalizedFrame) ?? []
        #expect(slots == PickApps.deskTiles(count: 3, visible: display.visibleFrame, barStrip: 66))
        // Fractions of the whole visible frame, so restore places them as before; none reaches the strip.
        #expect(slots.count == 3)
        #expect(slots.allSatisfy { $0.maxY <= (800 - 66 - 10) / 800 + 0.000_01 })
    }

    // Live check C4: the desk's windows overlapped the scene bar. The strip was only
    // left when the desk was made; at restore the bar is wherever it is now.

    /// A 1800×1169 display with the Dock showing, as measured: visible 39…1095 (y down),
    /// the 67 pt bar at 1022…1089, so a 73 pt strip.
    private let measured = CGRect(x: 0, y: 39, width: 1800, height: 1056)

    @Test func aDesksSlotsAreMarkedAndOtherWindowsArent() throws {
        let scene = PickApps.startingDesk(name: "Desk 3", picked: ["a", "b", "c"], display: display, barStrip: 66,
                                          setupKey: "desk", now: now)
        #expect(scene.layouts["desk"]?.windows.allSatisfy { $0.startingDesk == true } == true)
        // A captured window isn't one, and scenes saved before the flag still decode, as not one.
        let captured = WindowSnapshot(bundleID: "a", title: "Doc", documentURL: nil, displayID: "MAIN",
                                      normalizedFrame: CGRect(x: 0, y: 0, width: 1, height: 1), appIndex: 0, windowNumber: 7)
        #expect(captured.startingDesk == nil)
        let old = try JSONEncoder().encode(captured)
        let decoded = try JSONDecoder().decode(WindowSnapshot.self, from: old)
        #expect(decoded.startingDesk == nil && decoded == captured)
        let marked = try JSONDecoder().decode(WindowSnapshot.self,
                                              from: JSONEncoder().encode(scene.layouts["desk"]!.windows[0]))
        #expect(marked.startingDesk == true)
    }

    @Test func atRestoreASlotIntoTheBarEndsAboveIt() {
        // Laid out with no strip (the bar elsewhere then): TextEdit's slot reaches 1085, into the bar.
        let main = PickApps.deskTiles(count: 3, visible: measured, barStrip: 0)[0].denormalized(in: measured)
        #expect(main.maxY == 1085)
        let fitted = PickApps.deskFit(main, visible: measured, barStrip: 73)
        #expect(fitted == CGRect(x: main.minX, y: main.minY, width: main.width, height: 1012 - main.minY))
        #expect(fitted.maxY == 1012 && 1022 - fitted.maxY == CGFloat(PickApps.deskMargin))   // 10 pt above the bar's top
        // A slot already clear of the strip is left exactly as saved.
        let clear = PickApps.deskTiles(count: 3, visible: measured, barStrip: 73)[0].denormalized(in: measured)
        #expect(PickApps.deskFit(clear, visible: measured, barStrip: 73) == clear)
        // No bar on that display now: nothing to keep clear of.
        #expect(PickApps.deskFit(main, visible: measured, barStrip: 0).maxY == 1085)
    }

    @Test func aWindowThatWontShrinkIsMovedUpOutOfTheBar() {
        // Calculator-like: it keeps its own 408 pt height from its slot's top at 700, reaching 1108.
        let stuck = CGRect(x: 1201, y: 700, width: 232, height: 408)
        #expect(PickApps.deskNudge(stuck, visible: measured, barStrip: 73) == CGPoint(x: 1201, y: 1012 - 408))
        // Already clear: left alone.
        #expect(PickApps.deskNudge(CGRect(x: 1201, y: 535, width: 232, height: 408), visible: measured, barStrip: 73) == nil)
        // Taller than the free area: up to the visible top, no higher.
        #expect(PickApps.deskNudge(CGRect(x: 0, y: 300, width: 500, height: 1050), visible: measured, barStrip: 73)
                == CGPoint(x: 0, y: 39))
    }

    @Test func movingASlotInAdjustLayoutMakesItYours() throws {
        let desk = PickApps.startingDesk(name: "Desk 1", picked: ["a"], display: display, barStrip: 66,
                                         setupKey: DisplaySetup.key([display]), now: now)
        var draft = LayoutDraft(scene: desk, displays: [display])
        #expect(draft.windows.first?.startingDesk == true)
        let start = try #require(draft.frame(of: 0))
        draft.drag(0, from: start, handle: .move, by: CGSize(width: 0, height: 40), threshold: 0)
        #expect(draft.windows.first?.startingDesk == nil)
    }
}

@Suite("Add app to a scene")
struct AddAppTests {
    private func window(_ app: String, x: CGFloat = 0, index: Int = 0) -> WindowSnapshot {
        WindowSnapshot(bundleID: app, title: "", documentURL: nil, displayID: "D",
                       normalizedFrame: CGRect(x: x, y: 0, width: 0.5, height: 0.5), appIndex: index, windowNumber: nil)
    }

    private func running(_ id: String, _ name: String, regular: Bool = true) -> AddApp.Running {
        AddApp.Running(bundleID: id, name: name, isRegular: regular)
    }

    @Test func choicesAreRunningRegularAppsOutsideTheSceneSortedByName() {
        let choices = AddApp.choices(running: [
            running("com.apple.Safari", "Safari"),
            running("md.obsidian", "Obsidian"),
            running("com.apple.dock", "Dock", regular: false),
            running("dev.layoutkeeper", "Setpiece"),
            running("com.figma.Desktop", "figma"),
            running("md.obsidian", "Obsidian"),          // a second copy running
            running("com.example.noname", ""),
        ], scene: ["com.apple.Safari"], own: "dev.layoutkeeper")
        #expect(choices.map(\.bundleID) == ["com.example.noname", "com.figma.Desktop", "md.obsidian"])
        #expect(choices.first?.name == "com.example.noname")   // no name: the bundle ID shows
    }

    @Test func noChoicesWhenEveryAppIsInTheScene() {
        let choices = AddApp.choices(running: [running("md.obsidian", "Obsidian")], scene: ["md.obsidian"], own: nil)
        #expect(choices.isEmpty)
    }

    @Test func addingKeepsOtherAppsSavedWindowsAndFrontApp() {
        var scene = SavedScene(name: "Code", bundleIDs: ["com.apple.dt.Xcode", "md.obsidian"])
        let saved = [window("com.apple.dt.Xcode", x: 0.1), window("md.obsidian", x: 0.2)]
        scene.layouts["desk"] = Layout(windows: saved, capturedAt: Date(timeIntervalSince1970: 0),
                                       frontmostBundleID: "com.apple.dt.Xcode")
        scene.layouts["laptop"] = Layout(windows: [window("md.obsidian")], capturedAt: Date(timeIntervalSince1970: 0))
        let new = [window("com.apple.Safari", x: 0.5), window("com.apple.Safari", x: 0.6, index: 1)]

        let added = AddApp.adding("com.apple.Safari", windows: new, setupKey: "desk", to: scene, now: .now)

        #expect(added.bundleIDs == ["com.apple.dt.Xcode", "md.obsidian", "com.apple.Safari"])   // appended
        #expect(added.layouts["desk"]?.windows == saved + new)
        #expect(added.layouts["desk"]?.frontmostBundleID == "com.apple.dt.Xcode")
        #expect(added.layouts["desk"]?.capturedAt == Date(timeIntervalSince1970: 0))
        #expect(added.layouts["laptop"] == scene.layouts["laptop"])
        #expect(added.appsWithSavedWindows.contains("com.apple.Safari"))   // survives the next Save Current Layout
    }

    @Test func addingAgainReplacesThatAppsWindowsWithoutDuplicates() {
        var scene = SavedScene(name: "Code", bundleIDs: ["com.apple.Safari"])
        scene.layouts["desk"] = Layout(windows: [window("com.apple.Safari", x: 0.1), window("md.obsidian")],
                                       capturedAt: .now)
        let added = AddApp.adding("com.apple.Safari", windows: [window("com.apple.Safari", x: 0.7)],
                                  setupKey: "desk", to: scene, now: .now)
        #expect(added.bundleIDs == ["com.apple.Safari"])
        #expect(added.layouts["desk"]?.windows == [window("md.obsidian"), window("com.apple.Safari", x: 0.7)])
    }

    @Test func addingMakesALayoutForANewDisplaySetup() {
        let scene = SavedScene(name: "Code", bundleIDs: ["md.obsidian"])
        let now = Date(timeIntervalSince1970: 100)
        let added = AddApp.adding("com.apple.Safari", windows: [window("com.apple.Safari")], setupKey: "desk",
                                  to: scene, now: now)
        #expect(added.layouts["desk"] == Layout(windows: [window("com.apple.Safari")], capturedAt: now))
    }

    @Test func appWithNoWindowsJoinsWithoutAnEmptyLayout() {
        let scene = SavedScene(name: "Code", bundleIDs: ["md.obsidian"])
        let added = AddApp.adding("com.spotify.client", windows: [], setupKey: "desk", to: scene, now: .now)
        #expect(added.bundleIDs == ["md.obsidian", "com.spotify.client"])
        #expect(added.layouts.isEmpty)
    }

    @Test func otherAppsWindowsPassedInAreIgnored() {
        let scene = SavedScene(name: "Code", bundleIDs: [])
        let added = AddApp.adding("com.apple.Safari", windows: [window("com.apple.Safari"), window("md.obsidian")],
                                  setupKey: "desk", to: scene, now: .now)
        #expect(added.layouts["desk"]?.windows == [window("com.apple.Safari")])
        #expect(added.bundleIDs == ["com.apple.Safari"])
    }
}

@Suite("Remove app from a scene")
struct RemoveAppTests {
    private func window(_ app: String, x: CGFloat = 0) -> WindowSnapshot {
        WindowSnapshot(bundleID: app, title: "", documentURL: nil, displayID: "D",
                       normalizedFrame: CGRect(x: x, y: 0, width: 0.5, height: 0.5), appIndex: 0, windowNumber: nil)
    }

    private let epoch = Date(timeIntervalSince1970: 0)

    /// Xcode and Safari on the desk (Safari in front), Safari alone on the laptop.
    private func codeScene() -> SavedScene {
        var scene = SavedScene(name: "Code", bundleIDs: ["com.apple.dt.Xcode", "com.apple.Safari", "md.obsidian"])
        scene.layouts["desk"] = Layout(windows: [window("com.apple.dt.Xcode"), window("com.apple.Safari", x: 0.5)],
                                       capturedAt: epoch, frontmostBundleID: "com.apple.Safari")
        scene.layouts["laptop"] = Layout(windows: [window("com.apple.Safari")], capturedAt: epoch,
                                         frontmostBundleID: "com.apple.Safari")
        scene.note = SceneNote(text: "Pick up at step 3", createdAt: epoch)
        return scene
    }

    @Test func listsTheAppListAndAppsWithSavedWindowsByName() {
        var scene = SavedScene(name: "Code", bundleIDs: ["com.apple.Safari", "md.obsidian"])
        scene.layouts["desk"] = Layout(windows: [window("com.apple.dt.Xcode"), window("com.apple.Safari")], capturedAt: epoch)
        let names = ["com.apple.Safari": "Safari", "com.apple.dt.Xcode": "Xcode"]
        let apps = RemoveApp.apps(in: scene) { names[$0] }
        #expect(apps.map(\.bundleID) == ["md.obsidian", "com.apple.Safari", "com.apple.dt.Xcode"])
        #expect(apps.first?.name == "md.obsidian")   // no name known: the bundle ID shows, sorted with the rest
    }

    @Test func removingDropsTheAppAndItsWindowsFromEveryDisplaySetup() {
        let scene = codeScene()
        let removed = RemoveApp.removing("com.apple.Safari", from: scene)

        #expect(removed.bundleIDs == ["com.apple.dt.Xcode", "md.obsidian"])
        #expect(removed.layouts["desk"]?.windows == [window("com.apple.dt.Xcode")])
        #expect(removed.layouts["desk"]?.frontmostBundleID == nil)   // restore falls back to a saved window's app
        #expect(removed.layouts["laptop"] == nil)                     // left with no windows: dropped
        #expect(!removed.appsWithSavedWindows.contains("com.apple.Safari"))
        #expect(removed.note == scene.note)
        #expect(removed.id == scene.id)
    }

    @Test func removingAnotherAppKeepsTheSavedFrontApp() {
        let removed = RemoveApp.removing("com.apple.dt.Xcode", from: codeScene())
        #expect(removed.layouts["desk"]?.frontmostBundleID == "com.apple.Safari")
        #expect(removed.layouts["desk"]?.windows == [window("com.apple.Safari", x: 0.5)])
        #expect(removed.layouts["laptop"] == codeScene().layouts["laptop"])
    }

    @Test func aSleepingSceneWontRelaunchTheRemovedApp() {
        var scene = codeScene()
        scene.sleep = SleepState(since: epoch, runningBundleIDs: ["com.apple.Safari", "md.obsidian"], displayKey: "desk",
                                 layout: Layout(windows: [window("com.apple.Safari"), window("md.obsidian")],
                                                capturedAt: epoch, frontmostBundleID: "com.apple.Safari"),
                                 stillOpen: ["com.apple.Safari"])
        let removed = RemoveApp.removing("com.apple.Safari", from: scene)
        #expect(removed.sleep?.runningBundleIDs == ["md.obsidian"])
        #expect(removed.sleep?.stillOpen == [])
        #expect(removed.sleep?.layout.windows == [window("md.obsidian")])
        #expect(removed.sleep?.layout.frontmostBundleID == nil)
        #expect(SleepPolicy.layoutToRestore(removed, displayKey: "desk")?.windows.contains { $0.bundleID == "com.apple.Safari" } == false)
    }

    @Test func theLastAppCanBeRemovedLeavingAnEmptyScene() {
        // An empty app list is just an empty scene, never "every app".
        var scene = SavedScene(name: "Music", bundleIDs: ["com.spotify.client"])
        scene.layouts["desk"] = Layout(windows: [window("com.spotify.client")], capturedAt: epoch)
        #expect(RemoveApp.canRemove("com.spotify.client", from: scene))
        let emptied = RemoveApp.removing("com.spotify.client", from: scene)
        #expect(emptied.bundleIDs == [])
        #expect(emptied.layouts.isEmpty)
        #expect(emptied.appsWithSavedWindows == [])
        #expect(RemoveApp.apps(in: emptied) { _ in nil }.isEmpty)

        // An app known only from saved windows still counts as one of the scene's apps.
        scene.layouts["laptop"] = Layout(windows: [window("md.obsidian")], capturedAt: epoch)
        #expect(RemoveApp.removing("com.spotify.client", from: scene).appsWithSavedWindows == ["md.obsidian"])
    }

    @Test func anAppNotInTheSceneLeavesItAlone() {
        let scene = codeScene()
        #expect(!RemoveApp.canRemove("com.figma.Desktop", from: scene))
        #expect(RemoveApp.removing("com.figma.Desktop", from: scene) == scene)
    }

    @Test func sceneBarIconsOfferRemoveFromScene() {
        let item = RemoveApp.barMenuItem(for: "com.apple.Safari", in: codeScene())
        #expect(item == RemoveApp.BarMenuItem(title: "Remove from Code", isEnabled: true, note: nil))
    }

    @Test func sceneBarLastAppItemIsOnToo() {
        let scene = SavedScene(name: "Music", bundleIDs: ["com.spotify.client"])
        #expect(RemoveApp.barMenuItem(for: "com.spotify.client", in: scene) ==
                RemoveApp.BarMenuItem(title: "Remove from Music", isEnabled: true, note: nil))
        // An app that isn't in the scene is off (the bar never shows one).
        #expect(RemoveApp.barMenuItem(for: "md.obsidian", in: scene) ==
                RemoveApp.BarMenuItem(title: "Remove from Music", isEnabled: false, note: nil))
    }

    @Test func sceneBarShowsRunningAppsNewestFirstAndDropsARemovedOne() {
        let scene = codeScene()   // Xcode, Safari, Obsidian
        let running: Set = ["com.apple.Safari", "com.apple.dt.Xcode", "com.apple.Terminal"]
        let dates = ["com.apple.dt.Xcode": epoch, "com.apple.Safari": epoch.addingTimeInterval(60),
                     "com.apple.Terminal": epoch.addingTimeInterval(120)]
        #expect(SceneBarApps.shown(in: scene, running: running, launchDates: dates)
                == ["com.apple.Safari", "com.apple.dt.Xcode"])
        // With no launch dates known, list order.
        #expect(SceneBarApps.shown(in: scene, running: running) == ["com.apple.dt.Xcode", "com.apple.Safari"])

        // What the right-click does: RemoveApp.removing, after which the icon is gone.
        let removed = RemoveApp.removing("com.apple.Safari", from: scene)
        #expect(SceneBarApps.shown(in: removed, running: running, launchDates: dates) == ["com.apple.dt.Xcode"])
        #expect(RemoveApp.barMenuItem(for: "com.apple.dt.Xcode", in: removed).isEnabled)   // Obsidian is still in it
    }

    @Test func sceneBarOrdersRunningAppsMostRecentlyOpenedFirst() {
        let scene = SavedScene(name: "S", bundleIDs: ["a", "b", "c", "d"])
        let dates = ["a": epoch.addingTimeInterval(10), "b": epoch.addingTimeInterval(40),
                     "c": epoch.addingTimeInterval(20), "d": epoch.addingTimeInterval(30)]
        #expect(SceneBarApps.shown(in: scene, running: ["a", "b", "c", "d"], launchDates: dates)
                == ["b", "d", "c", "a"])
        // An app opened again (a new launch date) moves to the front.
        var reopened = dates
        reopened["a"] = epoch.addingTimeInterval(50)
        #expect(SceneBarApps.shown(in: scene, running: ["a", "b", "c", "d"], launchDates: reopened)
                == ["a", "b", "d", "c"])
    }

    @Test func sceneBarCapKeepsTheMostRecentlyOpenedApps() {
        let open = (0..<10).map { "app\($0)" }
        let scene = SavedScene(name: "Big", bundleIDs: open)
        // app0 opened first, app9 last.
        let dates = Dictionary(uniqueKeysWithValues: open.enumerated().map { ($1, epoch.addingTimeInterval(Double($0))) })
        let row = SceneBarApps.row(in: scene, running: Set(open), launchDates: dates,
                                   isInstalled: { _ in true }, maxIcons: 8)
        #expect(row.icons == ["app9", "app8", "app7", "app6", "app5", "app4", "app3", "app2"])
        #expect(row.more == ["app1", "app0"])
        #expect(row.quit.isEmpty)
    }

    @Test func sceneBarPutsAppsWithNoLaunchDateLast() {
        let scene = SavedScene(name: "S", bundleIDs: ["a", "b", "c", "d"])
        let dates = ["b": epoch, "d": epoch.addingTimeInterval(5)]
        #expect(SceneBarApps.shown(in: scene, running: ["a", "b", "c", "d"], launchDates: dates)
                == ["d", "b", "a", "c"])   // undated a and c keep list order
    }

    @Test func sceneBarBreaksLaunchDateTiesByListOrder() {
        let scene = SavedScene(name: "S", bundleIDs: ["c", "a", "b"])
        let dates = ["a": epoch, "b": epoch, "c": epoch]
        let shown = SceneBarApps.shown(in: scene, running: ["a", "b", "c"], launchDates: dates)
        #expect(shown == ["c", "a", "b"])
        // Stable: the same input gives the same order every time.
        for _ in 0..<20 {
            #expect(SceneBarApps.shown(in: scene, running: ["a", "b", "c"], launchDates: dates) == shown)
        }
        let later = ["a": epoch, "b": epoch.addingTimeInterval(1), "c": epoch]
        #expect(SceneBarApps.shown(in: scene, running: ["a", "b", "c"], launchDates: later) == ["b", "c", "a"])
    }

    @Test func sceneBarQuitAppsKeepTheirOrder() {
        var scene = SavedScene(name: "S", bundleIDs: ["q1", "a", "q2", "b", "q3"])
        scene.layouts["desk"] = Layout(windows: [window("q4")], capturedAt: epoch)
        // Dates for quit apps (stale or not) don't reorder them.
        let dates = ["a": epoch, "b": epoch.addingTimeInterval(10),
                     "q1": epoch.addingTimeInterval(1), "q3": epoch.addingTimeInterval(99)]
        let row = SceneBarApps.row(in: scene, running: ["a", "b"], launchDates: dates,
                                   isInstalled: { _ in true }, maxIcons: 8)
        #expect(row.icons == ["b", "a"])
        #expect(row.quit == ["q1", "q2", "q3", "q4"])
        #expect(row.quit == SceneBarApps.quit(in: scene, running: ["a", "b"]))
    }

    @Test func quitAppsGoInTheMoreMenu() {
        let row = SceneBarApps.row(in: codeScene(), running: ["com.apple.dt.Xcode", "com.apple.Terminal"],
                                   isInstalled: { _ in true }, maxIcons: 8)
        #expect(row == SceneBarApps.Row(icons: ["com.apple.dt.Xcode"], more: [],
                                        quit: ["com.apple.Safari", "md.obsidian"]))
        #expect(row.moreCount == 2)   // a +N button shows even with no overflow
    }

    @Test func quitAppsIncludeAppsKnownOnlyFromSavedWindowsOnce() {
        var scene = SavedScene(name: "Code", bundleIDs: ["com.apple.Safari"])
        scene.layouts["desk"] = Layout(windows: [window("com.apple.dt.Xcode"), window("com.apple.Safari")], capturedAt: epoch)
        #expect(SceneBarApps.quit(in: scene, running: []) == ["com.apple.Safari", "com.apple.dt.Xcode"])
        // Every app Remove App lists is reachable from the bar when nothing runs.
        #expect(Set(SceneBarApps.quit(in: scene, running: [])) == Set(RemoveApp.apps(in: scene) { _ in nil }.map(\.bundleID)))
    }

    @Test func overflowAndQuitAppsShareTheMoreMenuAndUninstalledAppsStayRemovable() {
        let open = (0..<10).map { "app\($0)" }
        let scene = SavedScene(name: "Big", bundleIDs: open + ["quit.app", "deleted.app"])
        let row = SceneBarApps.row(in: scene, running: Set(open),
                                   isInstalled: { $0 != "app3" && $0 != "deleted.app" }, maxIcons: 8)
        // A running app that isn't installed still has no icon to show.
        #expect(row.icons == ["app0", "app1", "app2", "app4", "app5", "app6", "app7", "app8"])
        #expect(row.more == ["app9"])
        #expect(row.quit == ["quit.app"])
        // A quit app that's been deleted was left out, so only the menu could remove it;
        // now it's listed (with a generic icon) under Not Running, and counts in +N.
        #expect(row.missing == ["deleted.app"])
        #expect(row.moreCount == 3)
        #expect(SceneBarApps.row(in: SavedScene(name: "Empty", bundleIDs: []), running: [],
                                 isInstalled: { _ in true }, maxIcons: 8).moreCount == 0)   // no +N button
    }

    @Test func aQuitAppCanBeRemovedFromTheMoreMenu() {
        let scene = codeScene()
        let running: Set = ["com.apple.dt.Xcode"]
        #expect(RemoveApp.barMenuItem(for: "md.obsidian", in: scene).isEnabled)

        // What its Remove from Scene does: RemoveApp.removing, after which it leaves the menu.
        let removed = RemoveApp.removing("md.obsidian", from: scene)
        #expect(SceneBarApps.quit(in: removed, running: running) == ["com.apple.Safari"])

        // A scene whose only app has quit lists it, and can lose it, ending up empty.
        let music = SavedScene(name: "Music", bundleIDs: ["com.spotify.client"])
        #expect(SceneBarApps.quit(in: music, running: []) == ["com.spotify.client"])
        #expect(RemoveApp.barMenuItem(for: "com.spotify.client", in: music).isEnabled)
        #expect(SceneBarApps.quit(in: RemoveApp.removing("com.spotify.client", from: music), running: []) == [])
    }

    @Test func moreButtonTooltip() {
        #expect(SceneBarApps.moreHelp(more: 3, quit: 0) == "3 more apps")
        #expect(SceneBarApps.moreHelp(more: 1, quit: 0) == "1 more app")
        #expect(SceneBarApps.moreHelp(more: 0, quit: 2) == "2 not running")
        #expect(SceneBarApps.moreHelp(more: 2, quit: 1) == "2 more apps, 1 not running")
    }

    @Test func addThenRemoveGivesTheSceneBack() {
        let scene = codeScene()
        let added = AddApp.adding("com.figma.Desktop", windows: [window("com.figma.Desktop", x: 0.25)],
                                  setupKey: "desk", to: scene, now: .now)
        #expect(RemoveApp.removing("com.figma.Desktop", from: added) == scene)
    }
}

@Suite("Scene bar motion")
struct SceneBarMotionTests {
    // A 1440-wide display whose Dock takes the bottom 70 points.
    private let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
    private let visible = CGRect(x: 0, y: 70, width: 1440, height: 805)

    @Test func barSitsCentredAboveAShowingDockElseNearTheBottomEdge() {
        let bar = SceneBarMotion.barFrame(size: CGSize(width: 401, height: 67), screen: screen, visible: visible)
        #expect(bar == CGRect(x: 520, y: 76, width: 401, height: 67))   // (720 - 200.5) rounded
        let hidden = SceneBarMotion.barFrame(size: CGSize(width: 400, height: 67), screen: screen,
                                             visible: CGRect(x: 0, y: 0, width: 1440, height: 875))
        #expect(hidden == CGRect(x: 520, y: 8, width: 400, height: 67))
        // A second display to the left: centred on that display.
        let left = SceneBarMotion.barFrame(size: CGSize(width: 200, height: 56),
                                           screen: CGRect(x: -1920, y: 0, width: 1920, height: 1080),
                                           visible: CGRect(x: -1920, y: 0, width: 1920, height: 1055))
        #expect(left.midX == -960)
    }

    @Test func aShrinkingBarKeepsItsOldWidthUntilTheAnimationSettles() {
        // An app leaves: the window stays wide enough for the old bar, centred, same bottom.
        let before = SceneBarMotion.barFrame(size: CGSize(width: 452, height: 67), screen: screen, visible: visible)
        let after = SceneBarMotion.barFrame(size: CGSize(width: 400, height: 67), screen: screen, visible: visible)
        #expect(SceneBarMotion.heldFrame(current: before, target: after) == before)
    }

    @Test func aGrowingBarGetsItsNewWidthAtOnce() {
        let before = SceneBarMotion.barFrame(size: CGSize(width: 400, height: 67), screen: screen, visible: visible)
        let after = SceneBarMotion.barFrame(size: CGSize(width: 452, height: 67), screen: screen, visible: visible)
        #expect(SceneBarMotion.heldFrame(current: before, target: after) == after)
    }

    @Test func removingTheLastIconHoldsTheTallerBarOnTheSameBottomEdge() {
        // The icons with their running dots make the bar taller than the tabs alone.
        let before = SceneBarMotion.barFrame(size: CGSize(width: 300, height: 67), screen: screen, visible: visible)
        let after = SceneBarMotion.barFrame(size: CGSize(width: 236, height: 56), screen: screen, visible: visible)
        let held = SceneBarMotion.heldFrame(current: before, target: after)
        #expect(held == CGRect(x: before.minX, y: after.minY, width: 300, height: 67))
        #expect(held.midX == after.midX)
    }

    @Test func aBarThatMovedIsNotHeld() {
        let bar = SceneBarMotion.barFrame(size: CGSize(width: 400, height: 67), screen: screen, visible: visible)
        // The Dock hid, so the bar dropped to the bottom edge.
        let dropped = bar.offsetBy(dx: 0, dy: -68)
        #expect(SceneBarMotion.heldFrame(current: bar, target: dropped) == dropped)
        // Another display.
        let moved = bar.offsetBy(dx: 1440, dy: 0)
        #expect(SceneBarMotion.heldFrame(current: bar, target: moved) == moved)
    }

    @Test func onlyAChangeWithinTheShownSceneAnimates() {
        #expect(SceneBarMotion.animatesResize(wasShowing: true, sceneChanged: false, reduceMotion: false))
        #expect(!SceneBarMotion.animatesResize(wasShowing: true, sceneChanged: true, reduceMotion: false))   // row swaps
        #expect(!SceneBarMotion.animatesResize(wasShowing: false, sceneChanged: false, reduceMotion: false)) // appearing
        #expect(!SceneBarMotion.animatesResize(wasShowing: true, sceneChanged: false, reduceMotion: true))
        #expect(SceneBarMotion.animation(reduceMotion: true) == nil)
    }

    @Test func theWindowIsHeldUntilTheSlideHasFinished() {
        #expect(SceneBarMotion.settleTime >= .seconds(SceneBarMotion.duration))
        #expect(SceneBarMotion.settleTime < .seconds(1))   // not long enough to notice a wide window
    }

    @Test func timingsMatchTheDock() {
        // Measured from a recording of the macOS Dock as an app quit: settled after
        // about 450 ms, the leaving icon gone after about 330 ms, before the gap closed.
        #expect(abs(SceneBarMotion.duration - 0.45) < 0.03)
        #expect(abs(SceneBarMotion.leaveDuration - 0.33) < 0.03)
        #expect(SceneBarMotion.leaveDuration < SceneBarMotion.duration)
        #expect(SceneBarMotion.smallScale <= 0.15)   // the Dock's icon shrinks to a sliver, not to 30 %
        // The Dock's slide doesn't overshoot: an ease-in-out, not a bouncy spring.
        #expect(SceneBarMotion.animation(reduceMotion: false) == .easeInOut(duration: SceneBarMotion.duration))
    }
}

@Suite("Scene bar over full-screen apps")
struct FullScreenWindowsTests {
    // Window-server coordinates (top-left origin): a 1800×1169 display with a 39 pt
    // menu bar, and a second display to its right.
    private let display = CGRect(x: 0, y: 0, width: 1800, height: 1169)
    private let right = CGRect(x: 1800, y: 0, width: 2560, height: 1440)

    @Test func fullScreenWindowSpansWithOrWithoutTheMenuBarStrip() {
        #expect(FullScreenWindows.spans(CGRect(x: 0, y: 39, width: 1800, height: 1130), display: display))
        #expect(FullScreenWindows.spans(CGRect(x: 0, y: 0, width: 1800, height: 1169), display: display))
    }

    @Test func ordinaryWindowsDoNotSpan() {
        // Narrower, stopping above the Dock, or only a strip along the bottom.
        #expect(!FullScreenWindows.spans(CGRect(x: 104, y: 39, width: 1588, height: 1056), display: display))
        #expect(!FullScreenWindows.spans(CGRect(x: 0, y: 39, width: 1800, height: 1050), display: display))
        #expect(!FullScreenWindows.spans(CGRect(x: 0, y: 1100, width: 1800, height: 69), display: display))
    }

    @Test func spanningIsPerDisplay() {
        let fullOnRight = CGRect(x: 1800, y: 25, width: 2560, height: 1415)
        #expect(FullScreenWindows.spans(fullOnRight, display: right))
        #expect(!FullScreenWindows.spans(fullOnRight, display: display))
    }
}

@Suite("Scene bar display and Dock")
@MainActor
struct SceneBarDisplayTests {
    // Two displays side by side, in AppKit coordinates. The built-in one has the menu
    // bar (first) and no Dock; the external one has the Dock at its bottom (80 pt).
    private let builtIn = SceneBarScreen.Candidate(
        id: "BUILT-IN", frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
        visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 949))
    private let external = SceneBarScreen.Candidate(
        id: "EXTERNAL", frame: CGRect(x: 1512, y: 0, width: 2560, height: 1440),
        visibleFrame: CGRect(x: 1512, y: 80, width: 2560, height: 1335))
    private var both: [SceneBarScreen.Candidate] { [builtIn, external] }
    private let onBuiltIn = CGPoint(x: 300, y: 500)
    private let onExternal = CGPoint(x: 2000, y: 700)

    @Test func mainIsTheDisplayWithTheDockElseTheMenuBarDisplay() {
        #expect(SceneBarScreen.choose(.main, from: both, pointer: onBuiltIn) == external)
        // Dock on the left, or hidden: no bottom inset anywhere, so the menu bar display.
        var noDock = external
        noDock.visibleFrame = external.frame
        #expect(SceneBarScreen.choose(.main, from: [builtIn, noDock], pointer: onExternal) == builtIn)
        #expect(SceneBarScreen.choose(.main, from: [], pointer: .zero) == nil)
    }

    @Test func pointerFollowsThePointer() {
        #expect(SceneBarScreen.choose(.pointer, from: both, pointer: onBuiltIn) == builtIn)
        #expect(SceneBarScreen.choose(.pointer, from: both, pointer: onExternal) == external)
        // At the very top edge, which CGRect.contains leaves out.
        #expect(SceneBarScreen.choose(.pointer, from: both, pointer: CGPoint(x: 300, y: 982)) == builtIn)
        // Nowhere (between displays of different heights): the main display.
        #expect(SceneBarScreen.choose(.pointer, from: both, pointer: CGPoint(x: 300, y: 1300)) == external)
    }

    @Test func aChosenDisplayAndAMissingOne() {
        #expect(SceneBarScreen.choose(.display("BUILT-IN"), from: both, pointer: onExternal) == builtIn)
        #expect(SceneBarScreen.choose(.display("EXTERNAL"), from: both, pointer: onBuiltIn) == external)
        // Unplugged: the main display, and back again once it's reconnected.
        #expect(SceneBarScreen.choose(.display("EXTERNAL"), from: [builtIn], pointer: onBuiltIn) == builtIn)
        #expect(SceneBarScreen.choose(.display("GONE"), from: both, pointer: onBuiltIn) == external)
    }

    @Test func rawValuesRoundTrip() {
        for choice in [SceneBarDisplay.main, .pointer, .display("37D8832A-2D66-02CA-B9F7-8F30A301B230")] {
            #expect(SceneBarDisplay(rawValue: choice.rawValue) == choice)
        }
        #expect(SceneBarDisplay.display("ABC").rawValue == "display:ABC")
        #expect(SceneBarDisplay(rawValue: "display:") == nil)
        #expect(SceneBarDisplay(rawValue: "2") == nil)
    }

    private func offers(_ dock: DockState, on screen: SceneBarScreen.Candidate,
                        declined: Bool = false, shown: Bool = false) -> Bool {
        DockOffer.shouldOffer(dock: dock, barScreen: screen.frame, barVisible: screen.visibleFrame,
                              declined: declined, shownThisLaunch: shown)
    }

    @Test func dockOfferOnlyForAVisibleBottomDockUnderTheBar() {
        let bottom = DockState(orientation: "bottom", autohide: false)
        #expect(offers(bottom, on: external))
        // No orientation key means bottom; no autohide key means always showing.
        #expect(offers(DockState(orientation: nil, autohide: nil), on: external))
        // On the left or right, the Dock and the bar don't meet.
        #expect(!offers(DockState(orientation: "left", autohide: false), on: external))
        #expect(!offers(DockState(orientation: "right", autohide: false), on: external))
        // Already hides itself.
        #expect(!offers(DockState(orientation: "bottom", autohide: true), on: external))
        // The bar is on the display without the Dock.
        #expect(!offers(bottom, on: builtIn))
        // "Don't Ask Again", or already offered since launch.
        #expect(!offers(bottom, on: external, declined: true))
        #expect(!offers(bottom, on: external, shown: true))
        #expect(DockOffer.message.contains("System Settings › Desktop & Dock"))
    }

    @Test func dockFailureSaysWhatToDo() {
        let denied = DockOffer.failureMessage(Browsers.Failure(number: -1743, message: "Not authorized"))
        #expect(denied.contains("Automation"))
        #expect(denied.contains("Desktop & Dock"))
    }

    @Test func settingsDefaultsAndStorage() {
        let throwaway = ThrowawayDefaults(Self.self)
        let defaults = throwaway.defaults
        defer { throwaway.remove() }
        let settings = AppSettings(defaults: defaults)
        #expect(settings.sceneBarDisplay == .main)
        #expect(settings.sceneBarDisplayName == nil)
        #expect(!settings.dockOfferDeclined)

        settings.sceneBarDisplay = .display("ABC")
        settings.sceneBarDisplayName = "LG UltraFine"
        settings.dockOfferDeclined = true
        #expect(defaults.string(forKey: "sceneBarDisplay") == "display:ABC")
        #expect(defaults.string(forKey: "sceneBarDisplayName") == "LG UltraFine")
        #expect(defaults.bool(forKey: "dockOfferDeclined"))
        #expect(AppSettings(defaults: defaults).sceneBarDisplay == .display("ABC"))

        defaults.set("pointer", forKey: "sceneBarDisplay")
        #expect(settings.sceneBarDisplay == .pointer)
        defaults.set("sideways", forKey: "sceneBarDisplay")
        #expect(settings.sceneBarDisplay == .main)
    }

    @Test func cardSitsAboveTheBar() {
        let bar = CGRect(x: 100, y: 90, width: 400, height: 60)
        let card = DockOfferController.cardFrame(size: CGSize(width: 360, height: 140), above: bar)
        #expect(card.midX == bar.midX)
        #expect(card.minY == bar.maxY + 8)
    }
}

@Suite("Scene bar icons")
@MainActor
struct AppIconsTests {
    private let finder = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")
    private let calculator = URL(fileURLWithPath: "/System/Applications/Calculator.app")

    @Test func aPinnedFolderKeepsTheSameIconImageToo() {
        // Folder pins hover-scale like app icons, so they need the same image each render.
        let applications = URL(fileURLWithPath: "/Applications", isDirectory: true)
        #expect(AppIcons.icon(for: applications) === AppIcons.icon(for: URL(fileURLWithPath: "/Applications")))
    }

    @Test func anAppKeepsTheSameIconImageAcrossRenders() {
        // A new image on each render makes SwiftUI cross-fade the icon while hover
        // scales it: the icon blinks. The same app must give the very same image.
        #expect(AppIcons.icon(for: finder) === AppIcons.icon(for: finder))
        #expect(AppIcons.icon(for: URL(fileURLWithPath: finder.path)) === AppIcons.icon(for: finder))
        // NSWorkspace alone would hand back a new image each time.
        #expect(NSWorkspace.shared.icon(forFile: finder.path) !== NSWorkspace.shared.icon(forFile: finder.path))
    }

    @Test func eachAppHasItsOwnIcon() {
        #expect(AppIcons.icon(for: finder) !== AppIcons.icon(for: calculator))
    }
}

@Suite("Browser profile per scene")
struct BrowserProfilePerSceneTests {
    private let localState = #"""
    {"profile":{"profiles_order":["Default","Profile 2","Profile 1"],"info_cache":{
      "Default":{"name":"Personal"},
      "Profile 1":{"name":"Work"},
      "Profile 2":{"name":"Side"},
      "System Profile":{"name":"System","is_omitted_from_profile_list":true}}}}
    """#
    private let chrome = BrowserKind.chrome.rawValue
    private let brave = BrowserKind.brave.rawValue

    @Test func menuListsTheBrowsersOwnProfilesInItsOrder() {
        let all = ChromiumProfiles.parse(localState: Data(localState.utf8))
        #expect(all.first { $0.directory == "System Profile" }?.omitted == true)
        let choices = SceneBrowserProfiles.choices(all)
        #expect(choices.map(\.directory) == ["Default", "Profile 2", "Profile 1"])
        #expect(SceneBrowserProfiles.name(of: "Profile 1", among: choices) == "Work")
        #expect(SceneBrowserProfiles.name(of: "Profile 9", among: choices) == nil)
        #expect(SceneBrowserProfiles.browsers == [.chrome, .brave, .edge])
    }

    @Test func menuOnlyForInstalledBrowsersWithAChoice() {
        #expect(SceneBrowserProfiles.showsMenu(installed: true, choices: 2, chosen: nil))
        #expect(!SceneBrowserProfiles.showsMenu(installed: true, choices: 1, chosen: nil))
        #expect(!SceneBrowserProfiles.showsMenu(installed: false, choices: 3, chosen: nil))
        // One profile left, but the scene still names one: shown so it can be cleared.
        #expect(SceneBrowserProfiles.showsMenu(installed: true, choices: 1, chosen: "Profile 1"))
        #expect(SceneBrowserProfiles.goneMessage(.chrome, directory: "Profile 3")
                == "Google Chrome has no profile called Profile 3 now. Pick another, or Any Profile.")
    }

    @Test func savedWindowProfileWinsOverTheScenes() {
        let available = ["Default", "Profile 1", "Profile 2"]
        func choice(_ saved: String?, _ scene: String?) -> SceneBrowserProfiles.WindowProfile {
            SceneBrowserProfiles.forWindow(saved: saved, sceneDefault: scene, available: available)
        }
        #expect(choice("Profile 2", "Profile 1") == .init(profile: "Profile 2"))
        #expect(choice(nil, "Profile 1") == .init(profile: "Profile 1"))
        #expect(choice(nil, nil) == .init(profile: nil))
        #expect(choice("Profile 2", nil) == .init(profile: "Profile 2"))
        // The saved profile is gone: the scene's, else the browser's choice, with a note.
        #expect(choice("Profile 7", "Profile 1").profile == "Profile 1")
        #expect(choice("Profile 7", "Profile 1").note?.contains("Profile 7 is gone") == true)
        #expect(choice("Profile 7", nil) == .init(profile: nil,
                                                  note: "profile Profile 7 is gone, window opened in the current profile"))
        #expect(choice(nil, "Profile 8").profile == nil)
        #expect(choice(nil, "Profile 8").note?.contains("Profile 8 is gone") == true)
    }

    @Test func linksOpenInTheProfileTheSceneKeepsTo() {
        let site = URL(string: "https://figma.com")!
        let profiles: (BrowserKind) -> [String] = { kind in
            switch kind {
            case .chrome: ["Default", "Profile 1"]
            case .brave: ["Default", "Profile 2"]
            default: []   // not installed
            }
        }
        func target(_ url: URL, default browser: String?, _ chosen: [String: String]?) -> SceneBrowserProfiles.LinkTarget? {
            SceneBrowserProfiles.target(for: url, defaultBrowser: browser, chosen: chosen, available: profiles)
        }
        let both = [chrome: "Profile 1", brave: "Profile 2"]
        // The default browser's profile first.
        #expect(target(site, default: brave, both) == .init(kind: .brave, profile: "Profile 2"))
        #expect(target(site, default: chrome, both) == .init(kind: .chrome, profile: "Profile 1"))
        // Default browser without one (Safari): the first browser the scene keeps to.
        #expect(target(site, default: "com.apple.Safari", [brave: "Profile 2"]) == .init(kind: .brave, profile: "Profile 2"))
        #expect(target(site, default: nil, both) == .init(kind: .chrome, profile: "Profile 1"))
        // Nothing chosen, a profile that's gone, a browser not installed, or not a web link: as usual.
        #expect(target(site, default: chrome, nil) == nil)
        #expect(target(site, default: chrome, [:]) == nil)
        #expect(target(site, default: chrome, [chrome: "Profile 9"]) == nil)
        #expect(target(site, default: nil, [BrowserKind.edge.rawValue: "Default"]) == nil)
        #expect(target(URL(filePath: "/tmp/notes.txt"), default: chrome, both) == nil)
        #expect(target(URL(string: "mailto:a@example.com")!, default: chrome, both) == nil)
    }

    @Test func linkOpensAsATabInTheProfile() {
        #expect(ChromiumProfiles.openLinkArguments(.chrome, profile: "Profile 1", urls: ["https://a"], background: false)
                == ["-n", "-b", "com.google.Chrome", "--args", "--profile-directory=Profile 1", "https://a"])
        #expect(ChromiumProfiles.openLinkArguments(.brave, profile: "Default", urls: ["https://a"], background: true)
                == ["-g", "-n", "-b", "com.brave.Browser", "--args", "--profile-directory=Default", "https://a"])
    }

    @Test func scenesDecodeWithAndWithoutProfiles() throws {
        let old = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"Work","bundleIDs":["com.google.Chrome"],"layouts":{}}"#
        let decoded = try JSONDecoder().decode(SavedScene.self, from: Data(old.utf8))
        #expect(decoded.browserProfiles == nil)
        var scene = decoded
        scene.browserProfiles = [chrome: "Profile 1"]
        let again = try JSONDecoder().decode(SavedScene.self, from: JSONEncoder().encode(scene))
        #expect(again.browserProfiles == [chrome: "Profile 1"])
        #expect(again == scene)
    }
}

@Suite("Restore timing")
struct RestoreTimingTests {
    @Test func alreadyRunningAppsGetAShortWait() {
        #expect(LayoutEngine.windowWait(appWasRunning: true) < .seconds(1))
        #expect(LayoutEngine.windowWait(appWasRunning: false) == .seconds(6))
        #expect(LayoutEngine.documentWait < LayoutEngine.windowWait(appWasRunning: false))
    }
}

@Suite("Hotkeys")
struct HotKeyTests {
    @Test func nineDistinctDigitKeysWithControlOption() {
        #expect(HotKeys.digitKeyCodes.count == 9)
        #expect(Set(HotKeys.digitKeyCodes).count == 9)
        #expect(HotKeys.modifiers == UInt32(0x1000 | 0x0800))   // controlKey | optionKey
    }

    @Test func everyBindingHasItsOwnIDAndKeyCombination() {
        let bindings = HotKeys.bindings
        #expect(Set(bindings.map(\.id)).count == bindings.count)
        #expect(Set(bindings.map { "\($0.keyCode)-\($0.modifiers)" }).count == bindings.count)
    }

    @Test func switcherAndPreviousSceneKeys() {
        #expect(HotKeys.action(for: 0) == .scene(0))
        #expect(HotKeys.action(for: 8) == .scene(8))
        let tab = HotKeys.bindings.first { $0.action == .switcher(backwards: false) }
        #expect(tab?.keyCode == 0x30 && tab?.modifiers == 0x1000)            // Tab, controlKey only
        let shiftTab = HotKeys.bindings.first { $0.action == .switcher(backwards: true) }
        #expect(shiftTab?.keyCode == 0x30 && shiftTab?.modifiers == 0x1000 | 0x0200)   // + shiftKey
        let back = HotKeys.bindings.first { $0.action == .previousScene }
        #expect(back?.keyCode == 0x06 && back?.modifiers == HotKeys.modifiers)   // Z with ⌃⌥
        #expect(HotKeys.action(for: 99) == nil)
    }
}

@Suite("Switcher")
struct SwitcherTests {
    @Test func opensOnTheSceneAfterTheActiveOne() {
        #expect(SwitcherState(count: 4, activeIndex: 1)?.selection == 2)
        #expect(SwitcherState(count: 4, activeIndex: 3)?.selection == 0)           // wraps
        #expect(SwitcherState(count: 4, activeIndex: 0, backwards: true)?.selection == 3)
    }

    @Test func withNoActiveSceneStartsAtAnEnd() {
        #expect(SwitcherState(count: 3, activeIndex: nil)?.selection == 0)
        #expect(SwitcherState(count: 3, activeIndex: nil, backwards: true)?.selection == 2)
        #expect(SwitcherState(count: 3, activeIndex: 7)?.selection == 0)          // stale index
    }

    @Test func tappingTabCyclesAndWraps() throws {
        var state = try #require(SwitcherState(count: 3, activeIndex: 0))
        #expect(state.selection == 1)
        state.step(backwards: false); #expect(state.selection == 2)
        state.step(backwards: false); #expect(state.selection == 0)
        state.step(backwards: true);  #expect(state.selection == 2)
    }

    @Test func oneSceneStaysOnIt_noScenesNoSwitcher() {
        #expect(SwitcherState(count: 1, activeIndex: 0)?.selection == 0)
        #expect(SwitcherState(count: 0, activeIndex: nil) == nil)
    }

    @Test func releasingControlIsDetectedFromModifierFlags() {
        #expect(SceneSwitcher.isControlHeld([.maskControl, .maskShift]))
        #expect(!SceneSwitcher.isControlHeld([.maskShift]))
        #expect(!SceneSwitcher.isControlHeld([]))
    }
}

@Suite("Previous scene")
struct SceneHistoryTests {
    let a = UUID(), b = UUID(), c = UUID()

    @Test func enteringANewSceneRemembersTheOldOne() {
        var h = SceneHistory()
        h.enter(a); #expect(h.current == a && h.previous == nil)
        h.enter(b); #expect(h.current == b && h.previous == a)
        h.enter(c); #expect(h.current == c && h.previous == b)
    }

    @Test func goingBackTwiceReturnsToWhereYouStarted() {
        var h = SceneHistory(current: b, previous: a)
        h.enter(h.previousScene(among: [a, b])!)
        #expect(h.current == a && h.previous == b)
        h.enter(h.previousScene(among: [a, b])!)
        #expect(h.current == b && h.previous == a)
    }

    @Test func restoringTheActiveSceneAgainKeepsPrevious() {
        var h = SceneHistory(current: b, previous: a)
        h.enter(b)
        #expect(h.current == b && h.previous == a)
    }

    @Test func aDeletedPreviousSceneIsIgnored() {
        let h = SceneHistory(current: b, previous: a)
        #expect(h.previousScene(among: [b, c]) == nil)
        #expect(SceneHistory().previousScene(among: [a]) == nil)
    }
}

@Suite("Normalized frames")
struct NormalizationTests {
    @Test func roundTripsOnTheSameDisplay() {
        let visible = CGRect(x: 1440, y: 25, width: 2560, height: 1415)   // a second display to the right
        let frame = CGRect(x: 1640, y: 125, width: 1200, height: 800)
        #expect(frame.normalized(in: visible).denormalized(in: visible) == frame)
    }

    @Test func scalesWithResolution() {
        let n = CGRect(x: 0.5, y: 0, width: 0.5, height: 1)
        let restored = n.denormalized(in: CGRect(x: 0, y: 25, width: 1920, height: 1055))
        #expect(restored == CGRect(x: 960, y: 25, width: 960, height: 1055))
    }

    @Test func layoutRoundTripsThroughJSON() throws {
        var scene = SavedScene(name: "Coding", bundleIDs: ["com.apple.dt.Xcode"])
        scene.layouts["A+B"] = Layout(windows: [snapshot(title: "Scenes", number: 5)],
                                      capturedAt: Date(timeIntervalSince1970: 0))
        let data = try JSONEncoder().encode(scene)
        #expect(try JSONDecoder().decode(SavedScene.self, from: data) == scene)
    }
}

@Suite("Scene icons")
struct SceneIconTests {
    @Test func iconRoundTripsThroughJSON() throws {
        var scene = SavedScene(name: "Coding", bundleIDs: [])
        scene.symbol = "terminal"
        let data = try JSONEncoder().encode(scene)
        #expect(try JSONDecoder().decode(SavedScene.self, from: data).symbol == "terminal")
    }

    @Test func scenesSavedBeforeIconsDecodeWithNone() throws {
        let json = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"Old","bundleIDs":[],"layouts":{}}"#
        #expect(try JSONDecoder().decode(SavedScene.self, from: Data(json.utf8)).symbol == nil)
    }

    @Test func offeredIconsAreDistinctSystemSymbols() {
        let symbols = SceneIcons.all.map(\.symbol)
        #expect(Set(symbols).count == symbols.count)
        for symbol in symbols {
            #expect(NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil, "\(symbol)")
        }
    }
}

private struct TabbedWindow: MatchCandidate {
    var title = ""
    var documentURL: URL? = nil
    var frame = CGRect(x: 100, y: 100, width: 800, height: 600)
    var windowNumber: CGWindowID? = nil
    var tabURLs: [String]?
}

private func browserSnapshot(_ urls: [String], active: Int = 0, index: Int = 0, title: String = "") -> WindowSnapshot {
    WindowSnapshot(bundleID: "com.apple.Safari", title: title, documentURL: nil, displayID: "D",
                   normalizedFrame: CGRect(x: 0, y: 0, width: 0.5, height: 0.5), appIndex: index,
                   windowNumber: nil, tabs: BrowserTabs(urls: urls, activeIndex: active))
}

@Suite("Browser tabs")
struct BrowserTabTests {
    @Test func parsesOneLinePerWindow() {
        let out = "4711\t0,25,1280,800\t2\thttps://a.com/\thttps://b.com/x\n12\t-1440,0,0,900\t1\t\n"
        let windows = BrowserScripts.parse(out)
        #expect(windows.count == 2)
        #expect(windows[0] == ScriptWindow(id: 4711, bounds: CGRect(x: 0, y: 25, width: 1280, height: 775),
                                           activeTab: 2, urls: ["https://a.com/", "https://b.com/x"]))
        #expect(windows[1].bounds == CGRect(x: -1440, y: 0, width: 1440, height: 900))   // second display, left
        #expect(windows[1].urls == [""])                                                 // a blank new tab
        #expect(BrowserScripts.parse("garbage\n\n").isEmpty)
    }

    @Test func blankTabsAreNotSavedAndTheActiveTabFollows() {
        #expect(BrowserScripts.savedTabs(urls: ["https://a", "", "https://c"], activeTab: 3)
                == BrowserTabs(urls: ["https://a", "https://c"], activeIndex: 1))
        // The showing tab was blank: fall back to the first.
        #expect(BrowserScripts.savedTabs(urls: ["https://a", ""], activeTab: 2)?.activeIndex == 0)
        #expect(BrowserScripts.savedTabs(urls: [""], activeTab: 1) == nil)
    }

    @Test func urlsAreQuotedForAppleScript() {
        #expect(BrowserScripts.quoted(#"https://x.com/?q="a"\b"#) == #""https://x.com/?q=\"a\"\\b""#)
        let script = BrowserScripts.openWindow(.chrome, tabs: BrowserTabs(urls: ["https://a", "https://b"], activeIndex: 1),
                                               frame: CGRect(x: 10.4, y: 20, width: 800, height: 600))
        #expect(script.contains(#"set URL of active tab of w to "https://a""#))
        #expect(script.contains(#"make new tab at end of tabs with properties {URL:"https://b"}"#))
        #expect(script.contains("set active tab index of w to 2"))
        #expect(script.contains("set bounds of w to {10, 20, 811, 620}"))
        #expect(BrowserScripts.openWindow(.safari, tabs: BrowserTabs(urls: ["https://a"], activeIndex: 0), frame: .zero)
            .contains("set current tab of w to tab 1 of w"))
    }

    @Test func fragmentsAndTrailingSlashesDontMakeADifferentTab() {
        #expect(TabMatching.normalized("https://a.com/docs/#intro") == "https://a.com/docs")
        #expect(TabMatching.overlap(["https://a.com/"], ["https://a.com#top"]) == 1)
    }

    @Test func picksTheWindowSharingTheMostTabs() {
        let saved = ["https://a", "https://b", "https://c", "https://d"]
        let live: [[String]?] = [["https://a", "https://x"],                 // 1 of 2 = 0.5
                                 nil,                                         // not a tab window
                                 ["https://a", "https://b", "https://c"],    // 3 of 3
                                 ["https://z"]]
        #expect(TabMatching.best(for: saved, among: live) == 2)
        #expect(TabMatching.best(for: ["https://q"], among: live) == nil)
    }

    @Test func fillAddsOnlyMissingTabsAndSelectsTheSavedOne() {
        let saved = BrowserTabs(urls: ["https://a", "https://b", "https://c"], activeIndex: 2)
        // c is missing: it's added at the end (tab 4) and selected.
        #expect(TabMatching.fill(saved: saved, live: ["https://a", "https://b", "https://x"], liveActive: 1)
                == .init(missing: ["https://c"], select: 4))
        // Everything open and c already showing: nothing to do.
        #expect(TabMatching.fill(saved: saved, live: ["https://c", "https://a", "https://b"], liveActive: 1).isEmpty)
        // Everything open but another tab showing: just select c.
        #expect(TabMatching.fill(saved: saved, live: ["https://c", "https://a", "https://b"], liveActive: 2)
                == .init(missing: [], select: 1))
    }

    @Test func matcherPrefersTabsAndOpensRatherThanHijacking() {
        let candidates = [TabbedWindow(title: "News", tabURLs: ["https://news"]),
                          TabbedWindow(title: "Docs", tabURLs: ["https://docs", "https://api"])]
        let docs = browserSnapshot(["https://docs", "https://api"], index: 0, title: "News")
        // Tabs win over a title that happens to match another window.
        #expect(WindowMatcher.choose(for: docs, among: candidates, displays: screen, tabsKnown: true) == 1)
        #expect(WindowMatcher.reason(for: docs, matched: candidates[1]) == "tabs")
        // No window has these tabs: nil, so restore opens a window instead of taking one over.
        let mail = browserSnapshot(["https://mail"], index: 0)
        #expect(WindowMatcher.choose(for: mail, among: candidates, displays: screen, tabsKnown: true) == nil)
        // Tabs couldn't be read (no Automation permission): the old rules still place it.
        #expect(WindowMatcher.choose(for: mail, among: candidates, displays: screen, tabsKnown: false) == 0)
    }

    @Test func scenesSavedBeforeTabsStillDecode() throws {
        let json = #"{"bundleID":"com.apple.Safari","title":"","displayID":"D","normalizedFrame":[[0,0],[1,1]],"appIndex":0}"#
        #expect(try JSONDecoder().decode(WindowSnapshot.self, from: Data(json.utf8)).tabs == nil)
    }

    @Test func onlySafariAndChrome() {
        #expect(BrowserKind(bundleID: "com.apple.Safari") == .safari)
        #expect(BrowserKind(bundleID: "com.google.Chrome") == .chrome)
        #expect(BrowserKind(bundleID: "com.google.Chrome.app.agimnkijcaahngcdmfeangaknmldooml") == nil)   // installed web app
    }
}

@Suite("Sleep and wake")
struct SleepTests {
    private func app(_ id: String, regular: Bool = true) -> HidePolicy.RunningApp {
        .init(bundleID: id, isRegular: regular, isHidden: false)
    }
    private func window(_ app: String, _ title: String = "") -> WindowSnapshot {
        WindowSnapshot(bundleID: app, title: title, documentURL: nil, displayID: "D",
                       normalizedFrame: .zero, appIndex: 0, windowNumber: nil)
    }
    private let running = [HidePolicy.RunningApp(bundleID: "com.apple.Safari", isRegular: true, isHidden: false),
                           .init(bundleID: "md.obsidian", isRegular: true, isHidden: false),
                           .init(bundleID: "com.apple.Notes", isRegular: true, isHidden: true),
                           .init(bundleID: "com.apple.Notes", isRegular: true, isHidden: false),     // second instance
                           .init(bundleID: "com.example.agent", isRegular: false, isHidden: false),
                           .init(bundleID: "dev.layoutkeeper.LayoutKeeper", isRegular: true, isHidden: false)]

    @Test func quitsTheScenesOpenRegularAppsOnce() {
        let quit = SleepPolicy.appsToQuit(
            scene: ["com.apple.Safari", "com.apple.Notes", "com.example.agent", "dev.layoutkeeper.LayoutKeeper", "com.apple.Mail"],
            running: running, activeSceneApps: [], sleepingActiveScene: false, own: "dev.layoutkeeper.LayoutKeeper")
        // Hidden apps quit too; background agents, Setpiece and apps that aren't open don't.
        #expect(quit == ["com.apple.Safari", "com.apple.Notes"])
    }

    @Test func appsTheActiveSceneUsesStayOpen() {
        let other = SleepPolicy.appsToQuit(scene: ["com.apple.Safari", "md.obsidian"], running: running,
                                           activeSceneApps: ["com.apple.Safari"], sleepingActiveScene: false, own: nil)
        #expect(other == ["md.obsidian"])
        // Sleeping the active scene itself quits all of its apps.
        let itself = SleepPolicy.appsToQuit(scene: ["com.apple.Safari", "md.obsidian"], running: running,
                                            activeSceneApps: ["com.apple.Safari", "md.obsidian"], sleepingActiveScene: true, own: nil)
        #expect(itself == ["com.apple.Safari", "md.obsidian"])
    }

    @Test func wakeUsesWhatWasOpenAtSleepPlusSavedWindowsOfOtherApps() {
        var scene = SavedScene(name: "Work", bundleIDs: ["com.apple.Safari", "md.obsidian"])
        scene.layouts["desk"] = Layout(windows: [window("com.apple.Safari", "saved"), window("md.obsidian", "saved")],
                                       capturedAt: .distantPast, frontmostBundleID: "md.obsidian")
        // Awake: the saved layout.
        #expect(SleepPolicy.layoutToRestore(scene, displayKey: "desk")?.windows.map(\.title) == ["saved", "saved"])
        // Asleep: Safari's windows as they were at sleep; Obsidian (hidden then, no windows read) from the saved layout.
        scene.sleep = SleepState(since: .now, runningBundleIDs: ["com.apple.Safari", "md.obsidian"], displayKey: "desk",
                                 layout: Layout(windows: [window("com.apple.Safari", "at sleep 1"), window("com.apple.Safari", "at sleep 2")],
                                                capturedAt: .now))
        let wake = SleepPolicy.layoutToRestore(scene, displayKey: "desk")
        #expect(wake?.windows.map(\.title) == ["at sleep 1", "at sleep 2", "saved"])
        #expect(wake?.frontmostBundleID == "md.obsidian")
        // Asleep since another display setup: the saved layout for this one.
        #expect(SleepPolicy.layoutToRestore(scene, displayKey: "laptop") == nil)
    }

    @Test func wakeRelaunchesAppsThatHadNoWindow() {
        var scene = SavedScene(name: "Chat", bundleIDs: ["ru.keepcoder.Telegram", "com.apple.Safari"])
        #expect(SleepPolicy.appsToRelaunch(scene, windows: []) == [])    // awake: nothing extra
        scene.sleep = SleepState(since: .now, runningBundleIDs: ["ru.keepcoder.Telegram", "com.apple.Safari"],
                                 displayKey: "desk", layout: Layout(windows: [], capturedAt: .now))
        #expect(SleepPolicy.appsToRelaunch(scene, windows: [window("com.apple.Safari")]) == ["ru.keepcoder.Telegram"])
    }

    @Test func memoryCountsAnAppsChildProcesses() {
        // 100 = Chrome, 101/102 its helpers, 103 a helper's child, 200 unrelated, 1 launchd.
        let parents: [pid_t: pid_t] = [100: 1, 101: 100, 102: 100, 103: 101, 200: 1, 1: 1]
        let footprint: [pid_t: UInt64] = [100: 500, 101: 200, 102: 100, 103: 50, 200: 999, 1: 7]
        #expect(SleepPolicy.treeFootprint(root: 100, parents: parents, footprint: footprint) == 850)
        #expect(SleepPolicy.treeFootprint(root: 200, parents: parents, footprint: footprint) == 999)
    }

    @Test func countdownReachesZeroOnce() {
        var c = SleepCountdown()
        #expect(c.remaining == SleepCountdown.seconds)
        for _ in 1..<SleepCountdown.seconds {
            let done = c.tick()
            #expect(!done)
        }
        let done = c.tick()
        #expect(done && c.remaining == 0)
        let again = c.tick()
        #expect(again && c.remaining == 0)    // stays at zero
    }

    @Test func scenesSavedBeforeSleepStillDecode() throws {
        let json = #"{"id":"6B1C9B3E-5A4E-4F1B-9D7C-1F2E3D4C5B6A","name":"Old","bundleIDs":[],"layouts":{}}"#
        #expect(try JSONDecoder().decode(SavedScene.self, from: Data(json.utf8)).sleep == nil)
    }
}

@Suite("Notes")
struct NoteTests {
    let work = UUID(), home = UUID()

    @Test func blankTextIsNoNoteAndTextIsTrimmed() {
        #expect(SceneNote(text: "  \n ") == nil)
        #expect(SceneNote(text: "\n  Finish the RunCheck report  \n")?.text == "Finish the RunCheck report")
    }

    @Test func showsWhenComingBackFromAnotherScene() {
        let note = SceneNote(text: "Reply to the review")
        #expect(NotePolicy.shouldShow(note: note, scene: work, activeBefore: home, woke: false))
        #expect(NotePolicy.shouldShow(note: note, scene: work, activeBefore: nil, woke: false))   // first restore
    }

    @Test func notShownWhenReTidyingTheSceneYoureIn() {
        let note = SceneNote(text: "Reply to the review")
        #expect(!NotePolicy.shouldShow(note: note, scene: work, activeBefore: work, woke: false))
        // ... unless it was asleep: waking it is coming back.
        #expect(NotePolicy.shouldShow(note: note, scene: work, activeBefore: work, woke: true))
    }

    @Test func noNoteNothingToShow() {
        #expect(!NotePolicy.shouldShow(note: nil, scene: work, activeBefore: home, woke: true))
    }

    @Test func ageReadsAsWhenItWasLeft() {
        let note = SceneNote(text: "x", createdAt: Date(timeIntervalSince1970: 0))!
        let age = NotePolicy.age(of: note, now: Date(timeIntervalSince1970: 2 * 3600))
        #expect(age.hasPrefix("Left ") && age.contains("2") && age.contains("ago"))
    }

    @Test func notesRoundTripAndOlderScenesDecode() throws {
        var scene = SavedScene(name: "Work", bundleIDs: [])
        scene.note = SceneNote(text: "Pick up at step 3", createdAt: Date(timeIntervalSince1970: 1_000))
        let decoded = try JSONDecoder().decode(SavedScene.self, from: JSONEncoder().encode(scene))
        #expect(decoded.note == scene.note)
        let old = #"{"id":"6B1C9B3E-5A4E-4F1B-9D7C-1F2E3D4C5B6A","name":"Old","bundleIDs":[],"layouts":{}}"#
        #expect(try JSONDecoder().decode(SavedScene.self, from: Data(old.utf8)).note == nil)
    }
}

@Suite("Wallpaper")
struct WallpaperTests {
    private let picture = URL(fileURLWithPath: "/Users/me/Pictures/desk.jpg")
    private let solid = URL(fileURLWithPath: "/System/Library/Desktop Pictures/Solid Colors/Cyan.png")

    @Test func picturesAreSavedButMacOSAerialsAreNot() {
        #expect(WallpaperPolicy.classify(picture, resolved: picture) == .file(picture))
        // A picture from macOS's Desktop Pictures folder is a real file: saved.
        #expect(WallpaperPolicy.classify(solid, resolved: solid) == .file(solid))
        // While an aerial shows, macOS reports this stand-in, which links into /System/Library/Wallpapers.
        let standIn = URL(fileURLWithPath: "/System/Library/CoreServices/DefaultDesktop.heic")
        #expect(WallpaperPolicy.classify(standIn, resolved: URL(fileURLWithPath: "/System/Library/Wallpapers/.default/DefaultAerial.heic")) == .systemOwn)
        #expect(WallpaperPolicy.classify(URL(fileURLWithPath: "/System/Library/Wallpapers/Sequoia.heic"), resolved: nil) == .systemOwn)
        #expect(WallpaperPolicy.classify(nil, resolved: nil) == .none)
    }

    @Test func captureKeepsWallpapersOfDisplaysNotAttached() {
        let desk = DisplayWallpaper(url: picture), laptopOld = DisplayWallpaper(url: solid)
        let laptopNew = DisplayWallpaper(url: URL(fileURLWithPath: "/Users/me/Pictures/beach.jpg"))
        let merged = WallpaperPolicy.merged(saved: ["DESK": desk, "LAPTOP": laptopOld],
                                            captured: ["LAPTOP": laptopNew], capturedDisplays: ["LAPTOP"])
        #expect(merged == ["DESK": desk, "LAPTOP": laptopNew])
        // An attached display showing an aerial (nothing captured) drops its old picture: it isn't what's on screen.
        #expect(WallpaperPolicy.merged(saved: ["LAPTOP": laptopOld], captured: [:], capturedDisplays: ["LAPTOP"]) == [:])
    }

    @Test func restoreSwitchesOnlyDisplaysShowingSomethingElse() {
        let saved = ["A": DisplayWallpaper(url: picture, scaling: 3), "B": DisplayWallpaper(url: solid), "C": DisplayWallpaper(url: solid)]
        let current: [String: DisplayWallpaper?] = [
            "A": DisplayWallpaper(url: picture, scaling: 3),   // already showing
            "B": nil,                                           // showing an aerial
            "D": DisplayWallpaper(url: picture),                // nothing saved for D: left alone
        ]
        let plan = WallpaperPolicy.plan(saved: saved, current: current) { _ in true }
        #expect(plan.set == ["B": DisplayWallpaper(url: solid)])   // C isn't attached
        #expect(plan.missing.isEmpty)
    }

    @Test func aDifferentScalingIsAChange_aDeletedPictureIsReported() {
        let saved = ["A": DisplayWallpaper(url: picture, scaling: 3)]
        let fitted: [String: DisplayWallpaper?] = ["A": DisplayWallpaper(url: picture, scaling: 1)]
        #expect(WallpaperPolicy.plan(saved: saved, current: fitted) { _ in true }.set.keys.sorted() == ["A"])
        let gone = WallpaperPolicy.plan(saved: saved, current: ["A": nil]) { _ in false }
        #expect(gone.set.isEmpty && gone.missing == ["A"])
    }

    @Test func optionsRoundTrip() {
        let w = DisplayWallpaper(url: solid, scaling: 3, allowClipping: true, fillColor: [0.2, 0.4, 0.6, 1])
        #expect(Wallpapers.wallpaper(solid, options: Wallpapers.options(w)) == w)
    }

    @Test func wallpaperIsOnUnlessTurnedOff_olderScenesDecode() throws {
        var scene = SavedScene(name: "Work", bundleIDs: [])
        #expect(scene.wallpaperEnabled)
        scene.changesWallpaper = false
        #expect(!scene.wallpaperEnabled)
        let old = #"{"id":"6B1C9B3E-5A4E-4F1B-9D7C-1F2E3D4C5B6A","name":"Old","bundleIDs":[],"layouts":{}}"#
        let decoded = try JSONDecoder().decode(SavedScene.self, from: Data(old.utf8))
        #expect(decoded.wallpapers == nil && decoded.wallpaperEnabled)
    }
}

@Suite("On the way in")
struct OnTheWayInTests {
    let work = UUID(), home = UUID()

    @Test func runsOnlyWhenComingBack() {
        #expect(ComingBack.isComingBack(scene: work, activeBefore: home, woke: false))
        #expect(ComingBack.isComingBack(scene: work, activeBefore: nil, woke: false))
        #expect(ComingBack.isComingBack(scene: work, activeBefore: work, woke: true))     // waking it
        #expect(!ComingBack.isComingBack(scene: work, activeBefore: work, woke: false))   // re-tidying
    }

    @Test func runsTheNamedShortcutAsOneArgument() {
        #expect(ShortcutRunner.runArguments("夜晚模式") == ["run", "夜晚模式"])
        #expect(ShortcutRunner.runArguments("Focus: Deep Work") == ["run", "Focus: Deep Work"])   // no shell, no quoting
        #expect(ShortcutRunner.tool.path == "/usr/bin/shortcuts")
    }

    @Test func parsesTheShortcutsList() {
        #expect(ShortcutRunner.parseList("白天模式\n夜晚模式\n\n  Start Playlist  \n夜晚模式\n") == ["白天模式", "夜晚模式", "Start Playlist"])
        #expect(ShortcutRunner.parseList("").isEmpty)
    }

    @Test func reportsFailuresWithTheToolsMessage() {
        let ok = ShortcutRunner.result(name: "Focus", exitCode: 0, stderr: "", seconds: 0.4321)
        #expect(ok.succeeded && ok.error == nil && ok.seconds == 0.43)
        let missing = ShortcutRunner.result(name: "Nope", exitCode: 1, stderr: "Error: The operation couldn’t be completed.\n", seconds: 1)
        #expect(!missing.succeeded && missing.error == "Error: The operation couldn’t be completed.")
        #expect(ShortcutRunner.result(name: "Nope", exitCode: 3, stderr: " ", seconds: 1).error == "exited with 3")
    }

    @Test func olderScenesHaveNoShortcut() throws {
        let old = #"{"id":"6B1C9B3E-5A4E-4F1B-9D7C-1F2E3D4C5B6A","name":"Old","bundleIDs":[],"layouts":{}}"#
        #expect(try JSONDecoder().decode(SavedScene.self, from: Data(old.utf8)).shortcutName == nil)
    }
}

@Suite("Shortcuts actions")
struct SceneIntentTests {
    private let work = SavedScene(name: "Work", bundleIDs: [])
    private let writing = SavedScene(name: "Écriture", bundleIDs: [])
    private let workshop = SavedScene(name: "Workshop", bundleIDs: [])
    private var all: [SavedScene] { [workshop, work, writing] }

    @Test func entityCarriesTheScenesStableID() {
        var asleep = work
        asleep.symbol = "hammer"
        asleep.note = SceneNote(text: "Back at step 3")
        asleep.sleep = SleepState(since: .now, runningBundleIDs: [], displayKey: "D", layout: Layout(windows: [], capturedAt: .now))
        let entity = SceneEntity(scene: asleep)
        #expect(entity.id == work.id && entity.name == "Work" && entity.isAsleep && entity.note == "Back at step 3")
        #expect(entity.symbol == "hammer")
    }

    @Test func idsResolveInOrderAndDeletedOnesDrop() {
        let gone = UUID()
        #expect(SceneLookup.scenes(all, withIDs: [writing.id, gone, work.id]).map(\.name) == ["Écriture", "Work"])
    }

    @Test func searchIgnoresCaseAndAccentsAndPutsExactMatchesFirst() {
        #expect(SceneLookup.scenes(all, matching: "work").map(\.name) == ["Work", "Workshop"])
        #expect(SceneLookup.scenes(all, matching: "ecri").map(\.name) == ["Écriture"])
        #expect(SceneLookup.scenes(all, matching: "  ").count == 3)     // blank: everything
        #expect(SceneLookup.scenes(all, matching: "zzz").isEmpty)
    }

    @Test func sleepWithNoSceneChosenSleepsTheCurrentOne() {
        #expect(SceneLookup.sleepTarget(requested: nil, current: work.id, scenes: all)?.name == "Work")
        #expect(SceneLookup.sleepTarget(requested: writing.id, current: work.id, scenes: all)?.name == "Écriture")
        #expect(SceneLookup.sleepTarget(requested: nil, current: nil, scenes: all) == nil)
        #expect(SceneLookup.sleepTarget(requested: UUID(), current: work.id, scenes: all) == nil)   // deleted
    }

    @Test func stickySwitcherKeys() {
        #expect(SwitcherKey.action(keyCode: 48, shift: false) == .step(backwards: false))   // Tab
        #expect(SwitcherKey.action(keyCode: 48, shift: true) == .step(backwards: true))     // ⇧Tab
        #expect(SwitcherKey.action(keyCode: 123, shift: false) == .step(backwards: true))   // ←
        #expect(SwitcherKey.action(keyCode: 36, shift: false) == .commit)                   // Return
        #expect(SwitcherKey.action(keyCode: 53, shift: false) == .cancel)                   // Esc
        #expect(SwitcherKey.action(keyCode: 0, shift: false) == nil)                        // A: ignored
    }

    @Test func clickingATileSelectsIt() {
        #expect(SwitcherState(count: 4, selecting: 0)?.selection == 0)
        #expect(SwitcherState(count: 4, selecting: 3)?.selection == 3)
        #expect(SwitcherState(count: 4, selecting: 4) == nil)
    }

    @Test func errorsSayWhatToDo() {
        #expect(String(localized: SceneIntentError.noPreviousScene.localizedStringResource).contains("switch between two scenes"))
        #expect(String(localized: SceneIntentError.noAccess.localizedStringResource).contains("Accessibility"))
    }
}

@Suite("Finder folders")
struct FinderFolderTests {
    private func w(_ id: Int, _ x: Double, _ path: String) -> ScriptWindow {
        ScriptWindow(id: id, bounds: CGRect(x: x, y: 40, width: 900, height: 600), activeTab: 1, urls: [path])
    }

    @Test func finderTabsFoldIntoTheirWindow() {
        // Finder lists every tab as a window, front to back: two tabs share x=100, one window at x=600.
        let scripted = [w(11, 100, "/Users/me/Projects/"), w(12, 600, "/Users/me/Downloads/"),
                        w(13, 100, "/Users/me/Projects/Setpiece/")]
        let ax = [CGRect(x: 600, y: 40, width: 900, height: 600), CGRect(x: 100, y: 40, width: 900, height: 600)]
        let paired = BrowserScripts.pairFinder(scripted: scripted, axFrames: ax)
        #expect(paired[1]?.urls == ["/Users/me/Projects/", "/Users/me/Projects/Setpiece/"])   // one AX window: tabs
        #expect(paired[1]?.id == 11 && paired[1]?.activeTab == 1)                                // frontmost tab shows
        #expect(paired[0]?.urls == ["/Users/me/Downloads/"])
    }

    @Test func stackedWindowsAtOneFrameStaySeparate() {
        // Two separate windows exactly on top of each other: two AX windows, so not tabs.
        let scripted = [w(21, 100, "/Users/me/A/"), w(22, 100, "/Users/me/B/")]
        let frame = CGRect(x: 100, y: 40, width: 900, height: 600)
        let paired = BrowserScripts.pairFinder(scripted: scripted, axFrames: [frame, frame])
        #expect(paired[0]?.urls == ["/Users/me/A/"] && paired[1]?.urls == ["/Users/me/B/"])
        // A window Finder's script couldn't read (Recents, AirDrop) gets nothing.
        #expect(BrowserScripts.pairFinder(scripted: [], axFrames: [frame]).isEmpty)
    }

    @Test func readsFolderPathsOfFinderWindowsOnly() {
        let script = BrowserScripts.readTabs(.finder)
        #expect(script.contains(#"tell application id "com.apple.finder""#))
        #expect(script.contains("repeat with wid in (get id of every Finder window)") && script.contains("set w to Finder window id wid"))
        #expect(script.contains("set t to (get target of w)") && script.contains("POSIX path of (t as alias)"))
        // The same line format as the browsers', so one parser reads both.
        #expect(BrowserScripts.parse("7\t0,25,900,625\t1\t/Users/me/Notes #2/\n").first?.urls == ["/Users/me/Notes #2/"])
    }

    @Test func reopensTheFolderThatWasShowing() {
        let tabs = BrowserTabs(urls: ["/Users/me/A/", "/Users/me/B \"quoted\"/"], activeIndex: 1)
        #expect(BrowserScripts.finderFolderToOpen(tabs) == "/Users/me/B \"quoted\"/")
        let script = BrowserScripts.openWindow(.finder, tabs: tabs, frame: CGRect(x: 10, y: 20, width: 800, height: 500))
        #expect(script.contains(#"make new Finder window to (POSIX file "/Users/me/B \"quoted\"/")"#))
        #expect(script.contains("set bounds of w to {10, 20, 810, 520}"))
        #expect(!script.contains("make new tab"))    // Finder's AppleScript has no tabs to make
    }

    @Test func folderPathsKeepHashesAndMatchWithOrWithoutTheTrailingSlash() {
        #expect(TabMatching.normalized("/Users/me/Notes #2/") == "/Users/me/Notes #2")
        #expect(TabMatching.normalized("https://a.com/x#top") == "https://a.com/x")
        #expect(TabMatching.overlap(["/Users/me/Notes #2/"], ["/Users/me/Notes #2"]) == 1)
        #expect(TabMatching.overlap(["/Users/me/Notes #2/"], ["/Users/me/Notes #3/"]) == 0)
    }

    @Test func finderIsReadButCannotHaveTabsAdded() {
        #expect(BrowserKind(bundleID: "com.apple.finder") == .finder)
        #expect(BrowserKind.finder.itemName == "folders" && BrowserKind.safari.itemName == "tabs")
        #expect(!BrowserKind.finder.canAddTabs && BrowserKind.chrome.canAddTabs)
    }

    @Test func matcherPairsFinderWindowsByFolder() {
        let saved = WindowSnapshot(bundleID: "com.apple.finder", title: "Downloads", documentURL: nil, displayID: "D",
                                   normalizedFrame: .zero, appIndex: 0, windowNumber: nil,
                                   tabs: BrowserTabs(urls: ["/Users/me/Projects/"], activeIndex: 0))
        let live = [TabbedWindow(title: "Downloads", tabURLs: ["/Users/me/Downloads/"]),
                    TabbedWindow(title: "Projects", tabURLs: ["/Users/me/Projects"])]
        #expect(WindowMatcher.choose(for: saved, among: live, displays: screen, tabsKnown: true) == 1)
    }
}

@Suite("Finder windows stay with their scene")
@MainActor
struct FinderPinOwnershipTests {
    private let finder = "com.apple.finder"

    private func scene(_ name: String, apps: [String] = [], saved: [String] = [], pinned: [String] = []) -> SavedScene {
        var s = SavedScene(name: name, bundleIDs: apps)
        if !saved.isEmpty {
            s.layouts["k"] = Layout(windows: saved.map {
                WindowSnapshot(bundleID: "com.apple.finder", title: "", documentURL: nil, displayID: "D",
                               normalizedFrame: .zero, appIndex: 0, windowNumber: nil,
                               tabs: BrowserTabs(urls: [$0], activeIndex: 0))
            }, capturedAt: .now)
        }
        for p in pinned { s = ScenePins.adding(URL(filePath: p, directoryHint: .isDirectory), to: s) }
        return s
    }

    @Test func pinnedFoldersAreTheScenes() {
        let a = scene("A", saved: ["/Users/me/Saved/"], pinned: ["/Users/me/Pinned"])
        #expect(FinderTidy.savedFolders(of: a) == ["/Users/me/Saved"])
        #expect(FinderTidy.pinnedFolders(of: a) == ["/Users/me/Pinned"])
        #expect(FinderTidy.folders(of: a) == ["/Users/me/Saved", "/Users/me/Pinned"])
        // Sites pinned to a scene aren't folders.
        let withSite = ScenePins.adding(URL(string: "https://figma.com")!, to: a)
        #expect(FinderTidy.pinnedFolders(of: withSite) == ["/Users/me/Pinned"])
        let b = scene("B", pinned: ["/Users/me/B"])
        #expect(FinderTidy.folders(ofScenesOtherThan: a.id, in: [a, b]) == ["/Users/me/B"])
    }

    @Test func ownersBySavedOrPinnedFolder() {
        let a = scene("A", saved: ["/a/saved"], pinned: ["/a/pin"])
        let b = scene("B", pinned: ["/b/pin"])
        let scenes = [a, b]
        #expect(FinderTidy.owners(of: ["/a/pin/"], in: scenes) == [a.id])
        #expect(FinderTidy.owners(of: ["/a/saved"], in: scenes) == [a.id])
        #expect(FinderTidy.owners(of: ["/b/pin"], in: scenes) == [b.id])
        #expect(FinderTidy.owners(of: ["/nobody"], in: scenes).isEmpty)
        // A window with tabs from both scenes is both scenes'.
        #expect(FinderTidy.owners(of: ["/a/pin", "/b/pin"], in: scenes) == [a.id, b.id])
        #expect(FinderTidy.owner(of: ["/nobody"], active: a.id, in: scenes) == nil)
    }

    @Test func aFolderBothSavedAndPinnedCountsOnce() {
        let a = scene("A", saved: ["/Users/me/Work/"], pinned: ["/Users/me/Work"])
        #expect(FinderTidy.folders(of: a) == ["/Users/me/Work"])
        let p = FinderTidy.plan([.init(folders: ["/Users/me/Work/"], isMinimized: true)],
                                sceneFolders: FinderTidy.folders(of: a), otherFolders: [])
        #expect(p.unminimize == [0])
        #expect(p.owned == [0])
    }

    @Test func switchingAwayMinimizesAPinnedFolderAndSwitchingBackBringsItBack() {
        let a = scene("A", apps: [finder], pinned: ["/Users/me/Pinned"])
        let b = scene("B", apps: [finder], saved: ["/Users/me/B"])
        let scenes = [a, b]
        let open: [FinderTidy.Window] = [.init(folders: ["/Users/me/Pinned/"], isMinimized: false)]
        // Into B: A's pinned folder is another scene's, so it's minimized.
        let intoB = FinderTidy.plan(open, sceneFolders: FinderTidy.folders(of: b),
                                    otherFolders: FinderTidy.folders(ofScenesOtherThan: b.id, in: scenes))
        #expect(intoB.minimize == [0])
        #expect(intoB.owned.isEmpty)
        // Back into A: it comes back.
        let minimized: [FinderTidy.Window] = [.init(folders: ["/Users/me/Pinned/"], isMinimized: true)]
        let intoA = FinderTidy.plan(minimized, sceneFolders: FinderTidy.folders(of: a),
                                    otherFolders: FinderTidy.folders(ofScenesOtherThan: a.id, in: scenes))
        #expect(intoA.unminimize == [0])
        #expect(intoA.owned == [0])
    }

    @Test func aSharedFolderGoesWithTheActiveSceneAndIsNeverMinimized() {
        let a = scene("A", apps: [finder], pinned: ["/Shared"])
        let b = scene("B", apps: [finder], saved: ["/Shared/"])
        let scenes = [a, b]
        let windows: [FinderTidy.Window] = [.init(folders: ["/Shared"], isMinimized: false),
                                            .init(folders: ["/Shared"], isMinimized: true)]
        for active in scenes {
            #expect(FinderTidy.owner(of: ["/Shared"], active: active.id, in: scenes) == active.id)
            let p = FinderTidy.plan(windows, sceneFolders: FinderTidy.folders(of: active),
                                    otherFolders: FinderTidy.folders(ofScenesOtherThan: active.id, in: scenes))
            #expect(p.minimize.isEmpty)
            #expect(p.unminimize == [1])
            #expect(p.owned == [0, 1])
        }
        // With neither active, the first scene in order has it.
        let c = scene("C")
        #expect(FinderTidy.owner(of: ["/Shared"], active: c.id, in: scenes + [c]) == a.id)
        // And a third scene's switch minimizes it like any other scene's window.
        let intoC = FinderTidy.plan(windows, sceneFolders: FinderTidy.folders(of: c),
                                    otherFolders: FinderTidy.folders(ofScenesOtherThan: c.id, in: scenes + [c]))
        #expect(intoC.minimize == [0])
    }

    @Test func leaveAloneAndFinderOutsideTheScene() {
        let pinnedOnly = scene("A", apps: ["com.apple.Safari"], pinned: ["/p"])
        let apps = FinderTidy.tidyApps(of: pinnedOnly)
        #expect(apps.contains(finder))
        // Pins make Finder's windows the scene's, but Leave Alone still turns tidying off.
        #expect(!FinderTidy.shouldRun(policy: .leave, sceneApps: apps, neverHide: [],
                                      sceneFolders: FinderTidy.folders(of: pinnedOnly), otherFolders: ["/x"]))
        #expect(FinderTidy.shouldRun(policy: .hide, sceneApps: apps, neverHide: [],
                                     sceneFolders: FinderTidy.folders(of: pinnedOnly), otherFolders: []))
        // No pinned folders: Finder isn't added.
        #expect(!FinderTidy.tidyApps(of: scene("B", apps: ["x"])).contains(finder))
        // Finder stays unhidden only while the scene has a window of its own.
        #expect(FinderTidy.hiding([finder, "com.apple.Mail"], sceneOwnsWindow: true) == ["com.apple.Mail"])
        #expect(FinderTidy.hiding([finder, "com.apple.Mail"], sceneOwnsWindow: false) == [finder, "com.apple.Mail"])
    }

    @Test func folderPathsCompareInOneForm() {
        let home = "/Users/me"
        #expect(FinderTidy.normalizedFolder("/Users/me/Work/", home: home) == "/Users/me/Work")
        #expect(FinderTidy.normalizedFolder("~/Work", home: home) == "/Users/me/Work")
        #expect(FinderTidy.normalizedFolder("~/Work/", home: home) == "/Users/me/Work")
        #expect(FinderTidy.normalizedFolder("~", home: home) == "/Users/me")
        #expect(FinderTidy.normalizedFolder("file:///Users/me/Work/", home: home) == "/Users/me/Work")
        #expect(FinderTidy.normalizedFolder("/Users/me/./Old/../Work", home: home) == "/Users/me/Work")
        #expect(FinderTidy.normalizedFolder("/Users/me/A #1/", home: home) == "/Users/me/A #1")
        #expect(FinderTidy.normalizedFolder("/", home: home) == "/")
        // "~user" isn't this user's home: left as written.
        #expect(FinderTidy.normalizedFolder("~other/x", home: home) == "~other/x")
        // A pin's path matches the trailing-slash form Finder's AppleScript reports.
        let a = scene("A", pinned: ["/Users/me/Work/"])
        #expect(FinderTidy.owners(of: ["/Users/me/Work/"], in: [a]) == [a.id])
        let home2 = NSHomeDirectory()
        #expect(FinderTidy.owners(of: ["~/LKTestFolder"], in: [scene("H", pinned: [home2 + "/LKTestFolder"])]).count == 1)
    }

    @Test func openingAPinReusesTheWindowShowingIt() {
        let windows: [FinderTidy.Window] = [
            .init(folders: ["/other/"], isMinimized: false),            // 0
            .init(folders: ["/other", "/pin/"], isMinimized: false),    // 1: a back tab only
            .init(folders: ["/pin/"], isMinimized: true),               // 2: minimized
            .init(folders: ["/pin"], isMinimized: false),               // 3: open: this one
            .init(folders: nil, isMinimized: false),                    // 4: unreadable
        ]
        #expect(FinderTidy.windowToReuse(for: "/pin", among: windows) == 3)
        #expect(FinderTidy.windowToReuse(for: "/pin/", among: Array(windows.prefix(3))) == 2)
        // Shown only in a back tab: bringing the window forward wouldn't show it, so open a new one.
        #expect(FinderTidy.windowToReuse(for: "/pin", among: Array(windows.prefix(2))) == nil)
        #expect(FinderTidy.windowToReuse(for: "/pin", among: []) == nil)
        #expect(FinderTidy.windowToReuse(for: "/nowhere", among: windows) == nil)
    }

    @Test func theOpenDotFollowsTheLastRead() {
        let windows: [FinderTidy.Window] = [.init(folders: ["/a/", "/b"], isMinimized: false),
                                            .init(folders: ["/c"], isMinimized: true),
                                            .init(folders: nil, isMinimized: false)]
        #expect(FinderTidy.openFolders(windows) == ["/a", "/b", "/c"])
        let dots = OpenFinderFolders()
        dots.update(windows)
        #expect(dots.isOpen(URL(filePath: "/a/", directoryHint: .isDirectory)))
        #expect(dots.isOpen(URL(filePath: "/c")))
        #expect(!dots.isOpen(URL(filePath: "/d")))
        dots.insert("/d/")
        #expect(dots.isOpen(URL(filePath: "/d", directoryHint: .isDirectory)))
        dots.update([])
        #expect(!dots.isOpen(URL(filePath: "/a")))
    }
}

@Suite("Chromium browsers")
struct ChromiumTests {
    @Test func braveAndEdgeAreChromium() {
        #expect(BrowserKind(bundleID: "com.brave.Browser") == .brave)
        #expect(BrowserKind(bundleID: "com.microsoft.edgemac") == .edge)
        #expect([BrowserKind.chrome, .brave, .edge].allSatisfy { $0.isChromium && $0.canAddTabs && $0.itemName == "tabs" })
        #expect(!BrowserKind.safari.isChromium && !BrowserKind.finder.isChromium)
        #expect(BrowserKind(bundleID: "com.microsoft.edgemac.Beta") == nil)   // channels aren't added yet
    }

    @Test func theyUseChromesScriptsAddressedToThemselves() {
        for kind in [BrowserKind.brave, .edge] {
            let read = BrowserScripts.readTabs(kind)
            #expect(read.contains("tell application id \"\(kind.rawValue)\""))
            #expect(read.contains("active tab index of w"))
            #expect(read.contains("if mode of w is not \"incognito\" then"))   // private / InPrivate windows aren't saved
            let open = BrowserScripts.openWindow(kind, tabs: BrowserTabs(urls: ["https://a", "https://b"], activeIndex: 1),
                                                 frame: CGRect(x: 0, y: 0, width: 800, height: 600))
            #expect(open.contains("tell application id \"\(kind.rawValue)\""))
            #expect(open.contains("set w to make new window") && open.contains("set active tab index of w to 2"))
            #expect(!open.contains("com.google.Chrome"))
            let fill = BrowserScripts.fillWindow(kind, id: 5, missing: ["https://c"], active: 3)
            #expect(fill.contains("window id 5") && fill.contains("set active tab index of w to 3"))
        }
    }

    @Test func safariStillUsesItsOwnDictionary() {
        #expect(BrowserScripts.readTabs(.safari).contains("index of current tab of w"))
        #expect(!BrowserScripts.readTabs(.safari).contains("incognito"))
    }
}

@Suite("Display triggers")
struct DisplayTriggerTests {
    private let desk = "AAAA-DESK", tv = "BBBB-TV", laptop = "CCCC-LAPTOP"
    private func scene(_ name: String, _ trigger: DisplayTrigger?) -> SavedScene {
        var s = SavedScene(name: name, bundleIDs: [])
        s.displayTrigger = trigger
        return s
    }
    private func on(_ id: String, _ name: String, disconnect: Bool = false) -> DisplayTrigger {
        DisplayTrigger(displayID: id, displayName: name, onDisconnect: disconnect)
    }

    @Test func changeIsWhatCameAndWent() {
        let c = DisplayChange(before: [laptop, tv], after: [laptop, desk])
        #expect(c.connected == [desk] && c.disconnected == [tv])
        // A resolution or arrangement change keeps the same displays: nothing to do.
        #expect(DisplayChange(before: [laptop, desk], after: [desk, laptop]).isEmpty)
    }

    @Test func connectAndDisconnectTriggersFireOnTheirOwnDirection() {
        let scenes = [scene("Work", on(desk, "Studio Display")), scene("Laptop", on(desk, "Studio Display", disconnect: true))]
        #expect(DisplayTriggerPolicy.scene(for: DisplayChange(connected: [desk]), among: scenes)?.0.name == "Work")
        #expect(DisplayTriggerPolicy.scene(for: DisplayChange(disconnected: [desk]), among: scenes)?.0.name == "Laptop")
        #expect(DisplayTriggerPolicy.scene(for: DisplayChange(connected: [tv]), among: scenes) == nil)
    }

    @Test func oneSwitchPerChangeInMenuOrder() {
        // Undocking a desk and plugging in a TV at once: the first matching scene wins.
        let scenes = [scene("None", nil), scene("Movie", on(tv, "LG TV")), scene("Laptop", on(desk, "Studio", disconnect: true))]
        let hit = DisplayTriggerPolicy.scene(for: DisplayChange(connected: [tv], disconnected: [desk]), among: scenes)
        #expect(hit?.0.name == "Movie" && hit?.1.displayID == tv)
    }

    @Test func settingATriggerTakesTheSameOneOffOtherScenes() {
        let work = scene("Work", on(desk, "Studio")), home = scene("Home", on(desk, "Studio", disconnect: true)),
            new = scene("New", nil)
        let updated = DisplayTriggerPolicy.setting(on(desk, "Studio"), on: new.id, in: [work, home, new])
        #expect(updated[0].displayTrigger == nil)                       // same display and direction: moved
        #expect(updated[1].displayTrigger?.onDisconnect == true)          // other direction: kept
        #expect(updated[2].displayTrigger == on(desk, "Studio"))
        // Clearing touches only that scene.
        let cleared = DisplayTriggerPolicy.setting(nil, on: home.id, in: updated)
        #expect(cleared[1].displayTrigger == nil && cleared[2].displayTrigger != nil)
    }

    @Test func choicesListAttachedDisplaysThenUnpluggedSavedOnes() {
        let list = TriggerDisplay.choices(attached: [(id: laptop, name: "Built-in Retina Display"), (id: desk, name: "Studio Display")],
                                          saved: [on(tv, "LG TV"), on(desk, "Studio Display")])
        #expect(list.map(\.name) == ["Built-in Retina Display", "Studio Display", "LG TV"])
        #expect(list.map(\.attached) == [true, true, false])
    }

    @Test func triggersSurviveSavingAndOlderScenesDecode() throws {
        let s = scene("Work", on(desk, "Studio Display", disconnect: true))
        let back = try JSONDecoder().decode(SavedScene.self, from: JSONEncoder().encode(s))
        #expect(back.displayTrigger == s.displayTrigger)
        let old = try JSONDecoder().decode(SavedScene.self, from: Data(#"{"id":"\#(UUID().uuidString)","name":"Old","bundleIDs":[],"layouts":{}}"#.utf8))
        #expect(old.displayTrigger == nil)
        #expect(DisplayTriggerPolicy.reason(on(tv, "LG TV")) == "display connected: LG TV")
        #expect(on(tv, "LG TV", disconnect: true).summary == "Disconnecting LG TV")
    }
}

@Suite("Add Link prompt")
struct AddLinkPromptTests {
    @Test func itNamesTheSceneAndWhenTheLinkOpens() {
        #expect(AddLinkPrompt.title(sceneName: "Work") == "Add a Link to Work")
        #expect(AddLinkPrompt.message(sceneName: "Work") == "It opens the first time you come into Work each day.")
        #expect(AddLinkPrompt.confirmTitle == "Add")
        #expect(AddLinkPrompt.placeholder == "https://example.com")
    }

    @Test func linksAndPathsAreAccepted() {
        for text in ["https://example.com", "example.com", "  example.com/path  ", "localhost:3000",
                     "mailto:a@b.com", "/Users/me/Notes.md", "~/Documents", "file:///tmp/a.txt"] {
            #expect(AddLinkPrompt.error(for: text, home: "/Users/me") == nil, "\(text)")
        }
    }

    @Test func anythingElseKeepsThePromptOpenWithAnError() {
        // The old alert closed, and only the menu's status line said why.
        for text in ["", "   ", "not a link", "setpiece://restore?name=Work"] {
            #expect(AddLinkPrompt.error(for: text, home: "/Users/me") == AddLinkPrompt.invalid, "\(text)")
        }
    }

    @Test func whatItAcceptsIsWhatGetsAdded() {
        // The prompt validates with the same rule that turns the text into the item.
        #expect(AddLinkPrompt.error(for: "example.com") == nil)
        #expect(OpenItemsPolicy.item(from: "example.com") == URL(string: "https://example.com"))
    }
}

@Suite("Links quitting apps")
@MainActor
struct LinksQuittingAppsTests {
    /// A throwaway domain, never the app's own.
    private func withSettings(test: String = #function,
                              _ body: (AppSettings, UserDefaults) -> Void) {
        let throwaway = ThrowawayDefaults(Self.self, test)
        let defaults = throwaway.defaults
        defer { throwaway.remove() }
        body(AppSettings(defaults: defaults), defaults)
    }

    @Test func onlyLinksAreHeldBack() {
        #expect(!LinkQuitPolicy.mayQuitApps(source: .link, linksMayQuitApps: false))
        #expect(LinkQuitPolicy.mayQuitApps(source: .link, linksMayQuitApps: true))
        // The menu, scene bar, hotkeys, switcher and Shortcuts actions quit either way.
        for source in [ActionSource.app, .shortcuts] {
            #expect(LinkQuitPolicy.mayQuitApps(source: source, linksMayQuitApps: false))
            #expect(LinkQuitPolicy.mayQuitApps(source: source, linksMayQuitApps: true))
        }
    }

    @Test func offByDefault() {
        #expect(!AppSettings.defaultLinksMayQuitApps)
        withSettings { settings, _ in
            #expect(!settings.linksMayQuitApps)
            #expect(!LinkQuitPolicy.mayQuitApps(source: .link, linksMayQuitApps: settings.linksMayQuitApps))
        }
    }

    @Test func settingIsSavedUnderItsKey() {
        withSettings { settings, defaults in
            settings.linksMayQuitApps = true
            #expect(defaults.object(forKey: "linksMayQuitApps") as? Bool == true)
            #expect(AppSettings(defaults: defaults).linksMayQuitApps)
            // What `defaults write … linksMayQuitApps -bool NO` leaves behind.
            defaults.set(false, forKey: "linksMayQuitApps")
            #expect(!settings.linksMayQuitApps)
        }
    }

    @Test func noteSaysWhereToTurnItOn() {
        let note = LinkQuitPolicy.leftRunningNote(2)
        #expect(note.hasPrefix("2 apps left running"))
        #expect(note.contains("links may not quit apps"))
        #expect(note.contains("Settings › General › Let links quit apps"))
        #expect(LinkQuitPolicy.leftRunningNote(1).hasPrefix("1 app left running"))
    }
}

@Suite("Open items")
struct OpenItemsTests {
    let work = UUID(), home = UUID()

    private func calendar(_ zone: String) -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: zone)!
        return c
    }

    private func date(_ s: String) -> Date { try! Date(s, strategy: .iso8601) }

    private func due(comingBack: Bool = true, last: Date?, now: Date, zone: String = "Europe/Berlin", items: Bool = true) -> Bool {
        OpenItemsPolicy.shouldOpen(hasItems: items, comingBack: comingBack, lastOpened: last, now: now, calendar: calendar(zone))
    }

    @Test func opensOnTheFirstSwitchInToday() {
        let now = date("2026-11-28T09:00:00Z")
        #expect(due(last: nil, now: now))                                   // never opened
        #expect(due(last: date("2026-11-27T17:00:00Z"), now: now))          // yesterday
        #expect(!due(last: date("2026-11-28T08:00:00Z"), now: now))         // already today
        #expect(!due(last: nil, now: now, items: false))                    // nothing to open
        #expect(OpenItemsPolicy.skipReason(hasItems: true, comingBack: true, lastOpened: date("2026-11-28T08:00:00Z"),
                                           now: now, calendar: calendar("Europe/Berlin")) == "already opened today")
    }

    @Test func reTidyingTheSceneYoureInDoesntCount() {
        let now = date("2026-11-28T09:00:00Z")
        let back = ComingBack.isComingBack(scene: work, activeBefore: work, woke: false)
        #expect(!due(comingBack: back, last: nil, now: now))
        #expect(due(comingBack: ComingBack.isComingBack(scene: work, activeBefore: home, woke: false), last: nil, now: now))
        #expect(due(comingBack: ComingBack.isComingBack(scene: work, activeBefore: work, woke: true), last: nil, now: now))  // waking
        #expect(OpenItemsPolicy.skipReason(hasItems: true, comingBack: false, lastOpened: nil, now: now)?.hasPrefix("not coming back") == true)
    }

    @Test func theDayTurnsAtLocalMidnight() {
        // 23:59 and 00:01 Berlin time are two days, though only two minutes apart.
        #expect(due(last: date("2026-11-28T22:59:00Z"), now: date("2026-11-28T23:01:00Z")))
        // 00:01 and 23:59 the same Berlin day: once only, though almost 24 h apart.
        #expect(!due(last: date("2026-11-27T23:01:00Z"), now: date("2026-11-28T22:59:00Z")))
    }

    @Test func theDayIsTheCurrentTimeZones() {
        let last = date("2026-11-28T06:00:00Z"), now = date("2026-11-28T10:00:00Z")
        // Same day in Berlin (07:00, 11:00); in Los Angeles that's 22:00 the day before and 02:00.
        #expect(!due(last: last, now: now, zone: "Europe/Berlin"))
        #expect(due(last: last, now: now, zone: "America/Los_Angeles"))
    }

    @Test func aLastOpenedDayInTheFutureIsNotToday() {
        // The clock was set back: that day isn't today, so the items open (and the date resets).
        #expect(due(last: date("2026-12-01T09:00:00Z"), now: date("2026-11-28T09:00:00Z")))
    }

    @Test func missingFilesAreReportedNotOpened() {
        let here = URL(filePath: "/tmp/here.txt"), gone = URL(filePath: "/tmp/gone.txt")
        let web = URL(string: "https://example.com/board")!
        let (open, missing) = OpenItemsPolicy.partition([here, gone, web]) { $0 == "/tmp/here.txt" }
        #expect(open == [here, web])
        #expect(missing == [gone])
        // A path with spaces is checked unencoded.
        let spaced = URL(filePath: "/tmp/My Notes.md")
        #expect(OpenItemsPolicy.partition([spaced]) { $0 == "/tmp/My Notes.md" }.missing.isEmpty)
    }

    @Test func parsesPathsAndLinks() {
        #expect(OpenItemsPolicy.item(from: "/Users/me/Plan.pdf") == URL(filePath: "/Users/me/Plan.pdf"))
        #expect(OpenItemsPolicy.item(from: "~/Plan.pdf", home: "/Users/me")?.path() == "/Users/me/Plan.pdf")
        #expect(OpenItemsPolicy.item(from: "file:///tmp/a%20b.txt")?.path(percentEncoded: false) == "/tmp/a b.txt")
        #expect(OpenItemsPolicy.item(from: " https://example.com/x?y=1 ")?.absoluteString == "https://example.com/x?y=1")
        #expect(OpenItemsPolicy.item(from: "example.com/board")?.absoluteString == "https://example.com/board")
        #expect(OpenItemsPolicy.item(from: "localhost:3000")?.absoluteString == "http://localhost:3000")
        #expect(OpenItemsPolicy.item(from: "obsidian://open?vault=Work")?.scheme == "obsidian")
        #expect(OpenItemsPolicy.item(from: "mailto:a@example.com")?.scheme == "mailto")
        #expect(OpenItemsPolicy.item(from: "") == nil)
        #expect(OpenItemsPolicy.item(from: "just words") == nil)
        #expect(OpenItemsPolicy.item(from: "setpiece://restore?name=Work") == nil)   // would start another action
        #expect(OpenItemsPolicy.item(from: "layoutkeeper://restore?name=Work") == nil)   // the old scheme too
    }

    @Test func addingSkipsDuplicatesAndRemovingMatchesTheSameItem() {
        let a = URL(filePath: "/tmp/a.txt"), web = URL(string: "https://example.com")!
        let list = OpenItemsPolicy.adding([a, web, URL(filePath: "/tmp/./a.txt")], to: [])
        #expect(list == [a, web])
        #expect(OpenItemsPolicy.adding([web], to: list) == list)
        #expect(OpenItemsPolicy.removing(OpenItemsPolicy.item(from: "/tmp/a.txt")!, from: list) == [web])
        #expect(OpenItemsPolicy.removing(URL(string: "https://other.example")!, from: list) == list)
    }

    @Test func labels() {
        #expect(OpenItemsPolicy.label(URL(filePath: "/Users/me/Docs/Plan.pdf"), home: "/Users/me") == "~/Docs/Plan.pdf")
        #expect(OpenItemsPolicy.label(URL(filePath: "/tmp/a.txt"), home: "/Users/me") == "/tmp/a.txt")
        #expect(OpenItemsPolicy.label(URL(string: "https://example.com/b")!) == "https://example.com/b")
        #expect(OpenItemsPolicy.shortLabel(URL(filePath: "/Users/me/Docs/Plan.pdf")) == "Plan.pdf")
        #expect(OpenItemsPolicy.shortLabel(URL(string: "https://example.com/")!) == "example.com")
        #expect(OpenItemsPolicy.shortLabel(URL(string: "https://example.com/board")!) == "example.com/board")
    }

    @Test func itemsSurviveSavingAndOlderScenesDecode() throws {
        var s = SavedScene(name: "Work", bundleIDs: [])
        s.openItems = [URL(filePath: "/tmp/My Notes.md"), URL(string: "https://example.com/board")!]
        s.openItemsOpenedAt = Date(timeIntervalSince1970: 1_000_000)
        let back = try JSONDecoder().decode(SavedScene.self, from: JSONEncoder().encode(s))
        #expect(back.openItems == s.openItems && back.openItemsOpenedAt == s.openItemsOpenedAt)
        let old = try JSONDecoder().decode(SavedScene.self, from: Data(#"{"id":"\#(UUID().uuidString)","name":"Old","bundleIDs":[],"layouts":{}}"#.utf8))
        #expect(old.openItems == nil && old.openItemURLs.isEmpty && old.openItemsOpenedAt == nil)
    }

    @Test func reportEncodesWhatOpened() throws {
        var r = LayoutEngine.Report()
        r.openItems = OpenItemsRun(at: Date(timeIntervalSince1970: 0), opened: ["~/a.txt"], missing: ["/tmp/gone.txt"])
        let json = String(decoding: try JSONEncoder().encode(r), as: UTF8.self)
        #expect(json.contains("\"openItems\"") && json.contains("gone.txt"))
    }
}

@Suite("Schedule")
struct ScheduleTests {
    private func calendar(_ zone: String = "America/New_York") -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: zone)!
        return c
    }
    private func at(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }
    private func scene(_ name: String, _ schedule: SceneSchedule?) -> SavedScene {
        var s = SavedScene(name: name, bundleIDs: [])
        s.schedule = schedule
        return s
    }
    private func on(_ days: Set<Weekday>, _ hour: Int, _ minute: Int = 0) -> SceneSchedule {
        SceneSchedule(days: days, hour: hour, minute: minute)
    }

    @Test func nextFireIsLaterTodayOrTheNextChosenDay() {
        let ny = calendar()
        // Monday 30 Nov 2026, 08:00 in New York (13:00Z).
        let s = on([.mon, .wed], 9)
        #expect(s.nextFire(after: at("2026-11-30T13:00:00Z"), calendar: ny) == at("2026-11-30T14:00:00Z"))
        #expect(s.nextFire(after: at("2026-11-30T15:00:00Z"), calendar: ny) == at("2026-12-02T14:00:00Z"))
        // Strictly after: firing at 09:00 sets the next one, not the same minute again.
        #expect(s.nextFire(after: at("2026-11-30T14:00:00Z"), calendar: ny) == at("2026-12-02T14:00:00Z"))
    }

    @Test func crossesWeekAndYearBoundaries() {
        let ny = calendar()
        // Saturday evening to Monday morning.
        #expect(on([.mon], 9).nextFire(after: at("2026-12-05T23:00:00Z"), calendar: ny) == at("2026-12-07T14:00:00Z"))
        // Monday after its time: a week later.
        #expect(on([.mon], 9).nextFire(after: at("2026-11-30T15:00:00Z"), calendar: ny) == at("2026-12-07T14:00:00Z"))
        // Thursday 31 Dec to Friday 1 Jan 2027, then on past Saturday to Sunday night.
        #expect(on([.fri], 7, 30).nextFire(after: at("2026-12-31T20:00:00Z"), calendar: ny) == at("2027-01-01T12:30:00Z"))
        #expect(on([.sun], 23, 30).nextFire(after: at("2027-01-01T12:00:00Z"), calendar: ny) == at("2027-01-04T04:30:00Z"))
    }

    @Test func wallClockTimeHoldsAcrossDSTChanges() {
        let ny = calendar()
        // Clocks go forward on Sunday 8 Mar 2026: 09:00 is 14:00Z on Saturday, 13:00Z on Sunday.
        let daily = on(Set(Weekday.allCases), 9)
        #expect(daily.nextFire(after: at("2026-03-07T15:00:00Z"), calendar: ny) == at("2026-03-08T13:00:00Z"))
        // 02:30 doesn't exist that Sunday: it fires as the clocks reach 03:00 EDT.
        #expect(on([.sun], 2, 30).nextFire(after: at("2026-03-07T12:00:00Z"), calendar: ny) == at("2026-03-08T07:00:00Z"))
        // Clocks go back on Sunday 1 Nov 2026: 01:30 happens twice and fires once, the first time.
        let early = on([.sun], 1, 30)
        let first = early.nextFire(after: at("2026-10-31T12:00:00Z"), calendar: ny)
        #expect(first == at("2026-11-01T05:30:00Z"))
        #expect(early.nextFire(after: first!, calendar: ny) == at("2026-11-08T06:30:00Z"))
        // 09:00 after the change is 14:00Z again.
        #expect(daily.nextFire(after: at("2026-10-31T14:00:00Z"), calendar: ny) == at("2026-11-01T14:00:00Z"))
    }

    @Test func timeIsLocalToTheCalendarsTimeZone() {
        let monday9 = on([.mon], 9)
        let from = at("2026-11-29T00:00:00Z")
        #expect(monday9.nextFire(after: from, calendar: calendar("Asia/Tokyo")) == at("2026-11-30T00:00:00Z"))
        #expect(monday9.nextFire(after: from, calendar: calendar("Europe/London")) == at("2026-11-30T09:00:00Z"))
    }

    @Test func noDaysNeverFires() {
        let none = on([], 9)
        #expect(none.nextFire(after: .now, calendar: calendar()) == nil)
        #expect(none.summary == "Never")
        #expect(SchedulePolicy.next(after: .now, among: [scene("A", none), scene("B", nil)], calendar: calendar()) == nil)
        #expect(SchedulePolicy.due(at: at("2026-11-30T14:00:00Z"), among: [scene("A", none)], calendar: calendar()) == nil)
    }

    @Test func scenesDueTheSameMinuteStartTheFirstInMenuOrder() {
        let ny = calendar()
        let scenes = [scene("Off", nil), scene("Late", on([.mon], 9, 30)), scene("Work", on(Weekday.weekdays, 9)),
                      scene("Also", on([.mon], 9)), scene("Daily", on(Set(Weekday.allCases), 9))]
        let next = SchedulePolicy.next(after: at("2026-11-30T13:00:00Z"), among: scenes, calendar: ny)
        #expect(next?.date == at("2026-11-30T14:00:00Z") && next?.scene.name == "Work")
        let due = SchedulePolicy.due(at: at("2026-11-30T14:00:00Z"), among: scenes, calendar: ny)
        #expect(due?.0.name == "Work" && due?.1 == on(Weekday.weekdays, 9))
        // On Saturday only Daily is due at 09:00; at 09:01 nothing is.
        #expect(SchedulePolicy.due(at: at("2026-12-05T14:00:00Z"), among: scenes, calendar: ny)?.0.name == "Daily")
        #expect(SchedulePolicy.due(at: at("2026-12-05T14:01:00Z"), among: scenes, calendar: ny) == nil)
        // After 09:00 the next one is Late at 09:30.
        #expect(SchedulePolicy.next(after: at("2026-11-30T14:00:00Z"), among: scenes, calendar: ny)?.scene.name == "Late")
    }

    @Test func missedTimesDontFireLate() {
        let fire = at("2026-11-30T14:00:00Z")
        #expect(SchedulePolicy.isOnTime(fire: fire, now: fire))
        #expect(SchedulePolicy.isOnTime(fire: fire, now: fire.addingTimeInterval(30)))
        #expect(!SchedulePolicy.isOnTime(fire: fire, now: fire.addingTimeInterval(61)))     // woke after it
        #expect(!SchedulePolicy.isOnTime(fire: fire, now: fire.addingTimeInterval(-3600)))  // clock set back
    }

    @Test func parsesDaysAndTimes() {
        #expect(Weekday.parse("mon,tue,fri") == [.mon, .tue, .fri])
        #expect(Weekday.parse("Monday, sun") == [.mon, .sun])
        #expect(Weekday.parse("weekdays") == Weekday.weekdays)
        #expect(Weekday.parse("weekends,mon") == [.sat, .sun, .mon])
        #expect(Weekday.parse("daily")?.count == 7)
        #expect(Weekday.parse("mo") == nil && Weekday.parse("funday") == nil)
        #expect(SceneSchedule.parseTime("09:00")! == (9, 0) && SceneSchedule.parseTime("7:05")! == (7, 5))
        #expect(SceneSchedule.parseTime("24:00") == nil && SceneSchedule.parseTime("9") == nil
                && SceneSchedule.parseTime("9:5") == nil)
        #expect(SchedulePolicy.parseDate("2026-11-30T09:00", calendar: calendar()) == at("2026-11-30T14:00:00Z"))
        #expect(SchedulePolicy.parseDate("2026-11-30T09:00:00+09:00", calendar: calendar()) == at("2026-11-30T00:00:00Z"))
    }

    @Test func summariesAndReason() {
        #expect(on(Weekday.weekdays, 9).summary == "Weekdays at 09:00")
        #expect(on(Weekday.weekend, 10, 30).summary == "Weekends at 10:30")
        #expect(on(Set(Weekday.allCases), 7).summary == "Every day at 07:00")
        #expect(on([.fri, .mon, .wed], 17, 45).summary == "Mon, Wed, Fri at 17:45")
        #expect(SchedulePolicy.reason(on([.mon], 9)) == "schedule: Mon at 09:00")
    }

    @Test func schedulesSurviveSavingAndOlderScenesDecode() throws {
        var s = scene("Work", on([.fri, .mon], 9))
        s.displayTrigger = DisplayTrigger(displayID: "D", displayName: "Studio", onDisconnect: false)   // both at once
        let data = try JSONEncoder().encode(s)
        let back = try JSONDecoder().decode(SavedScene.self, from: data)
        #expect(back.schedule == s.schedule && back.displayTrigger == s.displayTrigger)
        #expect(String(decoding: data, as: UTF8.self).contains(#""days":["mon","fri"]"#))
        let old = try JSONDecoder().decode(SavedScene.self, from: Data(#"{"id":"\#(UUID().uuidString)","name":"Old","bundleIDs":[],"layouts":{}}"#.utf8))
        #expect(old.schedule == nil)
    }
}

@Suite("Holding notifications")
struct HoldNotificationTests {
    private func scene(_ name: String, apps: [String], windows: [String] = []) -> SavedScene {
        var s = SavedScene(name: name, bundleIDs: apps)
        if !windows.isEmpty {
            s.layouts["desk"] = Layout(windows: windows.map { id in
                WindowSnapshot(bundleID: id, title: "", displayID: "D", normalizedFrame: .zero, appIndex: 0)
            }, capturedAt: .now)
        }
        return s
    }

    private func held(_ app: String = "com.tinyspeck.slackmacgap", at date: Date = .now) -> HeldNotification {
        HeldNotification(bundleID: app, appName: "Slack", title: "Ana", body: "lunch?", receivedAt: date)
    }

    @Test func holdsAnotherScenesAppForThatScene() {
        let work = scene("Work", apps: ["com.tinyspeck.slackmacgap", "com.apple.dt.Xcode"])
        let home = scene("Home", apps: ["com.apple.Music"])
        #expect(HoldPolicy.scenesToHold(for: "com.tinyspeck.slackmacgap", active: home.id, scenes: [work, home], own: nil) == [work.id])
        // An app with only saved windows (not listed) counts as the scene's too.
        let play = scene("Play", apps: [], windows: ["com.valvesoftware.steam"])
        #expect(HoldPolicy.scenesToHold(for: "com.valvesoftware.steam", active: home.id, scenes: [work, home, play], own: nil) == [play.id])
    }

    @Test func letsThroughActiveSceneAppsAndAppsInNoScene() {
        let work = scene("Work", apps: ["com.tinyspeck.slackmacgap"])
        let home = scene("Home", apps: ["com.apple.Music", "com.tinyspeck.slackmacgap"])
        // In the active scene, even if also in another: through.
        #expect(HoldPolicy.scenesToHold(for: "com.tinyspeck.slackmacgap", active: home.id, scenes: [work, home], own: nil).isEmpty)
        // In no scene: never held.
        #expect(HoldPolicy.scenesToHold(for: "com.apple.mail", active: home.id, scenes: [work, home], own: nil).isEmpty)
        // No scene active (or it was deleted): nothing held.
        #expect(HoldPolicy.scenesToHold(for: "com.apple.Music", active: nil, scenes: [work, home], own: nil).isEmpty)
        #expect(HoldPolicy.scenesToHold(for: "com.apple.Music", active: UUID(), scenes: [work, home], own: nil).isEmpty)
        // Setpiece's own: through.
        let own = scene("Own", apps: ["dev.layoutkeeper.LayoutKeeper"])
        #expect(HoldPolicy.scenesToHold(for: "dev.layoutkeeper.LayoutKeeper", active: work.id, scenes: [work, own],
                                        own: "dev.layoutkeeper.LayoutKeeper").isEmpty)
    }

    @Test func anAppInTwoOtherScenesWaitsInBothAndShowsOnce() {
        let a = UUID(), b = UUID()
        var store = HeldNotifications()
        store.hold(held(), for: [a, b])
        #expect(store.count == 1)
        let shown = store.take(for: a, existing: [a, b])
        #expect(shown.map(\.title) == ["Ana"])
        #expect(store.isEmpty)                                   // gone from b too
        #expect(store.take(for: b, existing: [a, b]).isEmpty)
    }

    @Test func switchingInShowsOnlyThatScenesOldestFirst() {
        let a = UUID(), b = UUID()
        var store = HeldNotifications()
        let first = held(at: Date(timeIntervalSinceNow: -60)), second = held(at: .now)
        store.hold(first, for: [a])
        store.hold(second, for: [a])
        store.hold(held("com.apple.Music"), for: [b])
        #expect(store.take(for: a, existing: [a, b]).map(\.id) == [first.id, second.id])
        #expect(store.byScene[b]?.count == 1)
    }

    @Test func capKeepsTheNewestAndCountsWhatItDropped() {
        let a = UUID()
        var store = HeldNotifications()
        var dropped = 0
        let notes = (0..<5).map { held(at: Date(timeIntervalSinceNow: Double($0))) }
        for n in notes { dropped += store.hold(n, for: [a], cap: 3) }
        #expect(dropped == 2)
        #expect(store.byScene[a]?.map(\.id) == notes.suffix(3).map(\.id))
        #expect(HoldPolicy.perSceneCap == 30)
    }

    @Test func deletedScenesLoseTheirsAndStaleOnesAreDropped() {
        let a = UUID(), gone = UUID()
        var store = HeldNotifications()
        store.hold(held(), for: [gone])
        store.hold(held(at: Date(timeIntervalSinceNow: -8 * 24 * 3600)), for: [a])
        #expect(store.take(for: a, existing: [a]).isEmpty)       // older than a week
        #expect(store.isEmpty)                                    // and the deleted scene's went too
    }

    @Test func countsByNameAndRoundTrips() throws {
        let a = UUID(), b = UUID()
        var store = HeldNotifications()
        store.hold(held(), for: [a, b])
        store.hold(held(), for: [a])
        #expect(store.counts(names: [a: "Work", b: "Home"]) == ["Work": 2, "Home": 1])
        let back = try JSONDecoder().decode(HeldNotifications.self, from: JSONEncoder().encode(store))
        #expect(back == store)
        #expect(held().summary == "Slack: Ana — lunch?")
    }

    @Test func neverHoldsWhileNotificationCenterIsOpen() {
        #expect(HoldPolicy.canHold(newBanners: 1, centerFrontmost: false, showsWidgets: false))
        #expect(!HoldPolicy.canHold(newBanners: 1, centerFrontmost: true, showsWidgets: false))
        #expect(!HoldPolicy.canHold(newBanners: 1, centerFrontmost: false, showsWidgets: true))
        #expect(!HoldPolicy.canHold(newBanners: 4, centerFrontmost: false, showsWidgets: false))   // the list, not banners
    }

    @Test func closesWithTheCloseActionNeverPress() {
        let names = ["AXPress", "Name:Show Details\nTarget:0x0\nSelector:(null)", "Name:Close\nTarget:0x0\nSelector:(null)"]
        #expect(BannerParser.closeAction(names: names, descriptions: ["press", "Show Details", "Close"]) == names[2])
        // Descriptions missing: the name still says Close.
        #expect(BannerParser.closeAction(names: names, descriptions: []) == names[2])
        // Localized description, name in English.
        #expect(BannerParser.closeAction(names: names, descriptions: ["按下", "顯示詳細資訊", "關閉"]) == names[2])
        #expect(BannerParser.closeAction(names: ["AXPress", "Name:Options\nTarget:0x0"], descriptions: ["Close", "Options"]) == nil)
    }

    @Test func readsAppTitleAndBodyFromIdentifiedTexts() {
        let apps = ["com.tinyspeck.slackmacgap": ["Slack"], "com.apple.MobileSMS": ["Messages"]]
        let c = BannerParser.content(description: "Slack, Ana, lunch?",
                                     texts: [("title", "Ana"), ("subtitle", "#general"), ("body", "lunch?")], apps: apps)
        #expect(c == BannerContent(bundleID: "com.tinyspeck.slackmacgap", appName: "Slack", title: "Ana", body: "#general\nlunch?"))
    }

    @Test func readsUnidentifiedTextsAndDescriptionOnly() {
        let apps = ["com.microsoft.teams2": ["Microsoft Teams"], "com.example.teams": ["Teams"]]
        let c = BannerParser.content(description: "Microsoft Teams, Standup, starting now",
                                     texts: [(nil, "Microsoft Teams"), (nil, "Standup"), (nil, "starting now")], apps: apps)
        #expect(c?.bundleID == "com.microsoft.teams2")                 // longest name wins
        #expect(c?.title == "Standup" && c?.body == "starting now")
        let d = BannerParser.content(description: "Teams, Standup, starting now, room 4", texts: [], apps: apps)
        #expect(d == BannerContent(bundleID: "com.example.teams", appName: "Teams", title: "Standup", body: "starting now, room 4"))
    }

    @Test func bannersFromAppsInNoSceneAreNotRecognized() {
        let apps = ["com.tinyspeck.slackmacgap": ["Slack"]]
        #expect(BannerParser.content(description: "Mail, Invoice, due today", texts: [], apps: apps) == nil)
        // A name that's only a prefix of another word doesn't match.
        #expect(BannerParser.content(description: "Slackers Weekly, hi", texts: [], apps: apps) == nil)
    }

    @Test func reportsShowUpInLastRun() throws {
        var run = AppModel.LastRun(action: "notifications", scene: "Work")
        run.notifications = NotificationHoldReport(enabled: true, watching: true, shown: ["Slack: Ana — lunch?"], held: ["Home": 2])
        let json = String(decoding: try JSONEncoder().encode(run), as: UTF8.self)
        #expect(json.contains("\"enabled\":true") && json.contains("Slack: Ana"))
    }
}

/// Answers with a fixed string, or throws; counts the questions.
private final class FakeClassifier: SceneClassifier, @unchecked Sendable {
    var reply: String
    var available: ClassifierAvailability
    var fails = false
    private(set) var asked: [ActivityDescription] = []

    init(reply: String = "none", available: ClassifierAvailability = .available) {
        self.reply = reply
        self.available = available
    }

    func availability() -> ClassifierAvailability { available }

    func answer(for item: ActivityDescription, scenes: [SceneSummary]) async throws -> String {
        asked.append(item)
        if fails { throw CancellationError() }
        return reply
    }
}

@Suite("Scene bar add menu")
struct SceneBarAddMenuTests {
    private let now = Date(timeIntervalSince1970: 1_000_000)
    private let own = "dev.layoutkeeper.LayoutKeeper"

    @Test func bothWaysToMakeASceneSitAtTheBottom() {
        // New Scene first (one click to an empty scene), then New Scene with Apps….
        #expect(SceneBarAddMenu.NewSceneItem.allCases.map(\.rawValue) == ["New Scene", "New Scene with Apps…"])
    }

    private func running(_ ids: [String], regular: Bool = true) -> [AddApp.Running] {
        ids.map { AddApp.Running(bundleID: $0, name: $0.split(separator: ".").last.map(String.init) ?? $0, isRegular: regular) }
    }

    private func window(_ app: String) -> WindowSnapshot {
        WindowSnapshot(bundleID: app, title: "", displayID: "D", normalizedFrame: .zero, appIndex: 0)
    }

    /// Xcode in the app list, Safari known only from saved windows.
    private func codeScene() -> SavedScene {
        var scene = SavedScene(name: "Code", bundleIDs: ["com.apple.dt.Xcode"])
        scene.layouts["desk"] = Layout(windows: [window("com.apple.Safari")], capturedAt: now)
        return scene
    }

    private func sections(suggested: [String] = [], recent: [String] = [], running ids: [String],
                          installed: Set<String>? = nil, cap: Int = SceneBarAddMenu.maxSuggested) -> SceneBarAddMenu.Sections {
        SceneBarAddMenu.sections(for: codeScene(), suggested: suggested, recent: recent,
                                 running: running(ids), own: own,
                                 isInstalled: { installed?.contains($0) ?? true },
                                 name: { $0 == "com.figma.Desktop" ? "Figma" : nil }, cap: cap)
    }

    @Test func suggestionsComeFirstAndLeaveRunningApps() {
        let s = sections(suggested: ["com.tinyspeck.slackmacgap", "com.figma.Desktop"],
                         running: ["com.tinyspeck.slackmacgap", "com.apple.Notes", "com.apple.Music"])
        #expect(s.source == .suggestions)
        // A suggested app that's running uses its running name; a quit one its installed name.
        #expect(s.suggested == [AddApp.Choice(bundleID: "com.tinyspeck.slackmacgap", name: "slackmacgap"),
                                AddApp.Choice(bundleID: "com.figma.Desktop", name: "Figma")])
        // No duplicates: Slack is under Suggested only. Running Apps stays sorted by name.
        #expect(s.running.map(\.bundleID) == ["com.apple.Music", "com.apple.Notes"])
    }

    @Test func leavesOutAppsInTheSceneSetpieceAndUninstalledSuggestions() {
        let s = sections(suggested: ["com.apple.dt.Xcode", "com.apple.Safari", own, "gone.app",
                                     "com.apple.finder", "com.apple.Notes", "com.apple.Notes"],
                         running: ["com.apple.dt.Xcode", "com.apple.Safari", own, "com.apple.finder", "com.apple.Notes"],
                         installed: ["com.apple.dt.Xcode", "com.apple.Safari", own, "com.apple.finder", "com.apple.Notes"])
        // Xcode (app list), Safari (saved windows), Setpiece, an app that's gone and
        // Finder (never suggested) are out; Notes once.
        #expect(s.suggested.map(\.bundleID) == ["com.apple.Notes"])
        // Finder can still be added from Running Apps; the scene's apps and Setpiece can't.
        #expect(s.running.map(\.bundleID) == ["com.apple.finder"])
    }

    @Test func capsTheSuggestions() {
        let ids = (0..<8).map { "app\($0)" }
        let s = sections(suggested: ids, running: ids)
        #expect(s.suggested.map(\.bundleID) == Array(ids.prefix(5)))
        #expect(s.running.map(\.bundleID) == Array(ids.suffix(3)))
        #expect(sections(suggested: ids, running: ids, cap: 2).suggested.count == 2)
        #expect(sections(suggested: ids, running: ids, cap: 0).source == nil)
    }

    @Test func fallsBackToRecentlyUsedRunningApps() {
        // Nothing suggested: running apps front to back, regular ones not in the scene.
        let s = sections(recent: [own, "com.apple.dt.Xcode", "com.apple.Notes", "agent.app", "com.apple.Music"],
                         running: ["com.apple.Notes", "com.apple.Music", "com.apple.Mail"])
        #expect(s.source == .recent)
        #expect(s.suggested.map(\.bundleID) == ["com.apple.Notes", "com.apple.Music"])
        #expect(s.running.map(\.bundleID) == ["com.apple.Mail"])
        // Suggestions that all drop out fall back too.
        #expect(sections(suggested: ["com.apple.dt.Xcode"], recent: ["com.apple.Mail"],
                         running: ["com.apple.Mail"]).source == .recent)
    }

    @Test func nothingToSuggest() {
        let s = sections(running: ["com.apple.Mail"])
        #expect(s.source == nil)
        #expect(s.suggested.isEmpty)
        #expect(s.running.map(\.bundleID) == ["com.apple.Mail"])
        #expect(SceneBarAddMenu.Source.suggestions.title == "Suggested")
        #expect(SceneBarAddMenu.Source.recent.title == "Recently Used")
        #expect(SceneBarAddMenu.help(sceneName: "Code") == "Add an app, site or folder to Code")
    }

    @Test func notesAppsUsedWhileASceneIsActive() {
        var memory = SuggestionMemory()
        let scene = codeScene()
        func note(_ id: String, for scene: SavedScene, own: String?, now: Date) -> Bool {
            memory.noteSceneApp(id, for: scene, own: own, now: now)
        }
        #expect(note("com.apple.Notes", for: scene, own: own, now: now))
        #expect(note("com.apple.Music", for: scene, own: own, now: now.addingTimeInterval(60)))
        // Already in the scene, Setpiece and system apps aren't noted.
        #expect(!note("com.apple.dt.Xcode", for: scene, own: own, now: now))
        #expect(!note("com.apple.Safari", for: scene, own: own, now: now))
        #expect(!note(own, for: scene, own: own, now: now))
        #expect(!note("com.apple.finder", for: scene, own: own, now: now))
        // Noting again soon isn't worth a save; an hour later it is.
        #expect(!note("com.apple.Notes", for: scene, own: own, now: now.addingTimeInterval(120)))
        #expect(memory.suggestedApps(for: scene.id, now: now.addingTimeInterval(200)) == ["com.apple.Notes", "com.apple.Music"])
        #expect(note("com.apple.Music", for: scene, own: own, now: now.addingTimeInterval(4000)))
        #expect(memory.suggestedApps(for: scene.id, now: now.addingTimeInterval(4000)) == ["com.apple.Music", "com.apple.Notes"])
        // Other scenes have their own.
        #expect(memory.suggestedApps(for: UUID(), now: now).isEmpty)
        // Never leaves it out.
        memory.never.insert("app:com.apple.Music")
        #expect(memory.suggestedApps(for: scene.id, now: now.addingTimeInterval(4000)) == ["com.apple.Notes"])
    }

    @Test func sceneAppsAgeOutAndAreCapped() {
        var memory = SuggestionMemory()
        let scene = codeScene()
        for i in 0..<(SuggestionMemory.maxSceneApps + 3) {
            memory.noteSceneApp("app\(i)", for: scene, own: own, now: now.addingTimeInterval(Double(i)))
        }
        let apps = memory.suggestedApps(for: scene.id, now: now.addingTimeInterval(100))
        #expect(apps.count == SuggestionMemory.maxSceneApps)
        #expect(apps.first == "app\(SuggestionMemory.maxSceneApps + 2)")
        #expect(!apps.contains("app0") && !apps.contains("app2"))
        let later = now.addingTimeInterval(SuggestionMemory.sceneAppsFor + 1000)
        #expect(memory.suggestedApps(for: scene.id, now: later).isEmpty)
        memory.prune(now: later)
        #expect(memory.sceneApps == nil)
    }

    @Test func memoryReadsBackWhatItSaves() throws {
        var memory = SuggestionMemory()
        memory.never = ["app:x"]
        memory.lastCardAt = now
        memory.noteSceneApp("com.apple.Notes", for: codeScene(), own: own, now: now)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601   // as ActivityWatcher saves it
        #expect(try SuggestionMemory.decode(encoder.encode(memory)) == memory)
        // A file from before scene apps still reads.
        let old = #"{"never":["app:y"],"snoozedUntil":{},"lastCardAt":"1970-01-12T13:46:40Z"}"#
        let decoded = try SuggestionMemory.decode(Data(old.utf8))
        #expect(decoded.never == ["app:y"] && decoded.sceneApps == nil && decoded.lastCardAt == now)
    }

    @Test func anUninstalledAppIsListedByLastKnownNameOrBundleID() {
        let byID = SceneBarApps.missingEntry("com.old.Tool", name: nil)
        #expect(byID.name == "com.old.Tool")
        #expect(byID.title == "com.old.Tool (not installed)")
        #expect(byID.note == "com.old.Tool isn't on this Mac any more")
        #expect(SceneBarApps.missingEntry("com.old.Tool", name: "").name == "com.old.Tool")
        #expect(SceneBarApps.missingEntry("com.old.Tool", name: "Old Tool").title == "Old Tool (not installed)")
    }

    @Test func anUninstalledAppCanBeRemovedFromTheBar() {
        var scene = SavedScene(name: "Code", bundleIDs: ["com.apple.dt.Xcode", "com.old.Tool"])
        scene.layouts["desk"] = Layout(windows: [window("gone.windows")], capturedAt: now)
        let installed: (String) -> Bool = { $0 == "com.apple.dt.Xcode" }
        let row = SceneBarApps.row(in: scene, running: ["com.apple.dt.Xcode"], isInstalled: installed, maxIcons: 8)
        #expect(row.icons == ["com.apple.dt.Xcode"])
        #expect(row.quit.isEmpty)
        // Both the deleted app in the list and one known only from saved windows.
        #expect(row.missing == ["com.old.Tool", "gone.windows"])
        #expect(row.moreCount == 2)   // so the +N button shows
        for id in row.missing {
            #expect(RemoveApp.barMenuItem(for: id, in: scene) == .init(title: "Remove from Code", isEnabled: true))
            #expect(!RemoveApp.removing(id, from: scene).bundleIDs.contains(id))
        }
        #expect(SceneBarApps.moreHelp(more: 0, quit: row.quit.count + row.missing.count) == "2 not running")
    }
}

@Suite("Activity suggestions")
struct ActivitySuggestionTests {
    private let figma = Activity.app(bundleID: "com.figma.Desktop", name: "Figma")
    private let now = Date(timeIntervalSince1970: 1_000_000)
    private let sceneList: [SavedScene]

    init() {
        var design = SavedScene(name: "Design", bundleIDs: ["com.bohemiancoding.sketch3"])
        design.sites = ["dribbble.com"]
        var code = SavedScene(name: "Coding", bundleIDs: ["com.apple.dt.Xcode", "com.apple.Safari"])
        code.layouts["D"] = Layout(windows: [WindowSnapshot(
            bundleID: "com.apple.Safari", title: "", displayID: "D", normalizedFrame: .zero, appIndex: 0,
            tabs: BrowserTabs(urls: ["https://www.github.com/me/repo", "about:blank"], activeIndex: 0))],
            capturedAt: Date(timeIntervalSince1970: 0))
        sceneList = [design, code]
    }

    private func decide(_ a: Activity, active: UUID? = nil, memory: SuggestionMemory = .init(),
                        ignore: Bool = false) -> ActivityPolicy.Decision {
        ActivityPolicy.decide(a, scenes: sceneList, activeSceneID: active, memory: memory, now: now,
                              own: "dev.layoutkeeper.LayoutKeeper", ignoreMemory: ignore)
    }

    @Test func domainsComeFromHTTPURLsWithoutWWW() {
        #expect(SiteDomain.domain(from: "https://www.Figma.com/file/abc?x=1") == "figma.com")
        #expect(SiteDomain.domain(from: "figma.com") == "figma.com")
        #expect(SiteDomain.domain(from: "http://app.figma.com.") == "app.figma.com")
        #expect(SiteDomain.domain(from: "about:blank") == nil)
        #expect(SiteDomain.domain(from: "file:///Users/me/a.html") == nil)
        #expect(SiteDomain.domain(from: "chrome://newtab") == nil)
        #expect(SiteDomain.domain(from: "localhost") == nil)
        #expect(SiteDomain.matches("app.figma.com", site: "figma.com"))
        #expect(!SiteDomain.matches("notfigma.com", site: "figma.com"))
    }

    @Test func scenesKnowAddedSitesAndSavedTabs() {
        let s = sceneList
        #expect(s[1].knownSites == ["github.com"])
        #expect(s[1].contains(.site(domain: "gist.github.com")))
        #expect(s[0].contains(.site(domain: "dribbble.com")))
        #expect(!s[0].contains(.site(domain: "github.com")))
        #expect(s[1].contains(.app(bundleID: "com.apple.dt.Xcode", name: "Xcode")))
    }

    @Test func anAppInNoSceneAsksTheModel() {
        #expect(decide(figma) == .askModel)
        #expect(decide(.site(domain: "figma.com")) == .askModel)
    }

    @Test func anAppInAnotherSceneSuggestsSwitching() {
        let s = sceneList
        let xcode = Activity.app(bundleID: "com.apple.dt.Xcode", name: "Xcode")
        #expect(decide(xcode, active: s[0].id) == .suggestSwitch(sceneID: s[1].id, sceneName: "Coding"))
        #expect(decide(.site(domain: "github.com"), active: s[0].id) == .suggestSwitch(sceneID: s[1].id, sceneName: "Coding"))
        // Already in the active scene: nothing to say.
        #expect(decide(xcode, active: s[1].id) == .skip("already in the active scene"))
    }

    @Test func browsersAndSystemAppsAreLeftAlone() {
        let s = sceneList
        #expect(decide(.app(bundleID: "com.apple.Safari", name: "Safari"), active: s[0].id) == .skip("a browser: its sites decide"))
        #expect(decide(.app(bundleID: "com.apple.finder", name: "Finder")) == .skip("not an app Setpiece suggests"))
        #expect(decide(.app(bundleID: "dev.layoutkeeper.LayoutKeeper", name: "Setpiece")) == .skip("not an app Setpiece suggests"))
        #expect(ActivityPolicy.decide(figma, scenes: [], activeSceneID: nil, memory: .init(), now: now, own: nil) == .skip("no scenes yet"))
    }

    @Test func appsInSeveralScenesAreSkipped() {
        var s = sceneList
        s[0].bundleIDs.append("com.apple.dt.Xcode")
        let d = ActivityPolicy.decide(.app(bundleID: "com.apple.dt.Xcode", name: "Xcode"), scenes: s,
                                      activeSceneID: nil, memory: .init(), now: now, own: nil)
        #expect(d == .skip("in several scenes"))
    }

    @Test func neverMeansNeverAndNotNowWaitsADay() {
        let suggestion = Suggestion.add(figma, sceneID: UUID(), sceneName: "Design")
        var memory = SuggestionMemory()
        ActivityPolicy.record(.notNow, for: suggestion, in: &memory, now: now)
        #expect(decide(figma, memory: memory) == .skip("not now"))
        let tomorrow = now.addingTimeInterval(ActivityPolicy.notNowFor + 1)
        #expect(ActivityPolicy.decide(figma, scenes: sceneList, activeSceneID: nil, memory: memory, now: tomorrow, own: nil) == .askModel)

        ActivityPolicy.record(.never, for: suggestion, in: &memory, now: now)
        let nextYear = now.addingTimeInterval(365 * 24 * 3600)
        #expect(ActivityPolicy.decide(figma, scenes: sceneList, activeSceneID: nil, memory: memory, now: nextYear, own: nil)
                == .skip("you said Never"))
        // The suggest URL asks anyway.
        #expect(decide(figma, memory: memory, ignore: true) == .askModel)
        // Snoozes run out and are pruned; Never stays.
        memory.prune(now: tomorrow)
        #expect(memory.snoozedUntil.isEmpty && memory.never == [figma.key])
    }

    @Test func cardsAreRateLimited() {
        var memory = SuggestionMemory()
        #expect(ActivityPolicy.canShowCard(memory: memory, now: now))
        memory.lastCardAt = now
        #expect(!ActivityPolicy.canShowCard(memory: memory, now: now.addingTimeInterval(60)))
        #expect(decide(figma, memory: memory) == .skip("a card showed recently"))
        #expect(ActivityPolicy.canShowCard(memory: memory, now: now.addingTimeInterval(ActivityPolicy.minimumCardInterval)))
    }

    @Test func memorySurvivesSaving() throws {
        var memory = SuggestionMemory(never: ["app:x"], lastCardAt: now)
        memory.snooze("site:y.com", until: now)
        memory.snooze("site:y.com", until: now.addingTimeInterval(-10))   // an earlier date never shortens a snooze
        let back = try JSONDecoder().decode(SuggestionMemory.self, from: JSONEncoder().encode(memory))
        #expect(back == memory && back.snoozedUntil["site:y.com"] == now)
    }

    @Test func answersMatchOnlyRealScenes() {
        let s = sceneList
        #expect(ScenePrompt.scene(from: "Design", among: s)?.id == s[0].id)
        #expect(ScenePrompt.scene(from: "  \"design\". ", among: s)?.id == s[0].id)
        #expect(ScenePrompt.scene(from: "Scene: Coding", among: s)?.id == s[1].id)
        #expect(ScenePrompt.scene(from: "The Coding scene", among: s)?.id == s[1].id)
        #expect(ScenePrompt.scene(from: "none", among: s) == nil)
        #expect(ScenePrompt.scene(from: "None.", among: s) == nil)
        #expect(ScenePrompt.scene(from: "", among: s) == nil)
        #expect(ScenePrompt.scene(from: "Marketing", among: s) == nil)
        #expect(ScenePrompt.scene(from: "Design or Coding", among: s) == nil)   // two scenes: not a clear answer
    }

    @Test func promptListsScenesAndTheNewItem() {
        let p = ScenePrompt.prompt(for: ActivityDescription(activity: figma, category: "graphics design"),
                                   scenes: [SceneSummary(name: "Design", apps: ["Sketch"], sites: ["dribbble.com"]),
                                            SceneSummary(name: "Empty", apps: [], sites: [])])
        #expect(p.contains("- Design (apps: Sketch; websites: dribbble.com)"))
        #expect(p.contains("- Empty\n"))
        #expect(p.contains("New app: Figma (com.figma.Desktop), category graphics design"))
        #expect(ScenePrompt.prompt(for: ActivityDescription(activity: .site(domain: "figma.com")), scenes: []).contains("New website: figma.com"))
    }

    @Test func addPutsTheAppOrSiteInTheSceneOnce() {
        let design = sceneList[0]
        let once = ActivityPolicy.adding(figma, to: design, windows: [], setupKey: "D", now: now)
        let withApp = ActivityPolicy.adding(figma, to: once, windows: [], setupKey: "D", now: now)
        #expect(withApp.bundleIDs == ["com.bohemiancoding.sketch3", "com.figma.Desktop"])
        #expect(withApp.contains(figma))
        let withSite = ActivityPolicy.adding(.site(domain: "figma.com"), to: design, windows: [], setupKey: "D", now: now)
        #expect(withSite.sites == ["dribbble.com", "figma.com"])
        #expect(withSite.contains(.site(domain: "app.figma.com")))
    }

    @Test func addingASuggestedAppSavesItsWindowsLikeAddApp() {
        let code = sceneList[1]
        let figmaWindow = WindowSnapshot(bundleID: "com.figma.Desktop", title: "Board", displayID: "D",
                                         normalizedFrame: CGRect(x: 0.5, y: 0, width: 0.5, height: 1), appIndex: 0)
        let added = ActivityPolicy.adding(figma, to: code, windows: [figmaWindow], setupKey: "D", now: now)

        #expect(added == AddApp.adding("com.figma.Desktop", windows: [figmaWindow], setupKey: "D", to: code, now: now))
        #expect(added.bundleIDs == ["com.apple.dt.Xcode", "com.apple.Safari", "com.figma.Desktop"])   // order kept
        #expect(added.layouts["D"]?.windows == code.layouts["D"]!.windows + [figmaWindow])   // Safari's saved window kept
        // The app now has a saved window, so the next Save Current Layout keeps it.
        #expect(added.appsWithSavedWindows.contains("com.figma.Desktop"))

        // A site ignores windows: nothing is saved for it.
        let site = ActivityPolicy.adding(.site(domain: "figma.com"), to: code, windows: [figmaWindow], setupKey: "D", now: now)
        #expect(site.layouts == code.layouts)
        #expect(site.bundleIDs == code.bundleIDs)
    }

    @Test func cardTitles() {
        let id = UUID()
        #expect(Suggestion.add(figma, sceneID: id, sceneName: "Design").title == "Add Figma to Design?")
        #expect(Suggestion.switchTo(figma, sceneID: id, sceneName: "Design").title == "Switch to Design?")
        #expect(Suggestion.add(.site(domain: "figma.com"), sceneID: id, sceneName: "Design").title == "Add figma.com to Design?")
    }

    @Test func suggesterValidatesTheModelsAnswer() async {
        let s = sceneList
        let item = ActivityDescription(activity: figma)
        let good = await SceneSuggester.suggest(for: item, scenes: s, summaries: [], classifier: FakeClassifier(reply: "Design"))
        #expect(good.suggestion == .add(figma, sceneID: s[0].id, sceneName: "Design"))
        #expect(good.rawAnswer == "Design")
        let madeUp = await SceneSuggester.suggest(for: item, scenes: s, summaries: [], classifier: FakeClassifier(reply: "Art"))
        #expect(madeUp.suggestion == nil && madeUp.error == nil && madeUp.rawAnswer == "Art")
        let none = await SceneSuggester.suggest(for: item, scenes: s, summaries: [], classifier: FakeClassifier(reply: "none"))
        #expect(none.suggestion == nil)
        // Already in the scene it names (the scene changed meanwhile): nothing to add.
        let xcode = ActivityDescription(activity: .app(bundleID: "com.apple.dt.Xcode", name: "Xcode"))
        let already = await SceneSuggester.suggest(for: xcode, scenes: s, summaries: [], classifier: FakeClassifier(reply: "Coding"))
        #expect(already.suggestion == nil)
    }

    @Test func unavailableModelIsNeverAsked() async {
        let fake = FakeClassifier(reply: "Design", available: .unavailable("Apple Intelligence is off"))
        let out = await SceneSuggester.suggest(for: ActivityDescription(activity: figma), scenes: sceneList, summaries: [], classifier: fake)
        #expect(out.suggestion == nil && out.error == "Apple Intelligence is off")
        #expect(fake.asked.isEmpty)
        let failing = FakeClassifier(reply: "Design")
        failing.fails = true
        let failed = await SceneSuggester.suggest(for: ActivityDescription(activity: figma), scenes: sceneList, summaries: [], classifier: failing)
        #expect(failed.suggestion == nil && failed.error != nil)
    }

    @Test func sitesAreOptionalSoOlderScenesDecode() throws {
        let old = try JSONDecoder().decode(SavedScene.self, from: Data(#"{"id":"\#(UUID().uuidString)","name":"Old","bundleIDs":[],"layouts":{}}"#.utf8))
        #expect(old.sites == nil && old.knownSites.isEmpty)
        var s = old
        s.sites = ["figma.com"]
        #expect(try JSONDecoder().decode(SavedScene.self, from: JSONEncoder().encode(s)).sites == ["figma.com"])
    }
}

private struct ProfiledWindow: MatchCandidate {
    var title = ""
    var documentURL: URL? = nil
    var frame = CGRect(x: 100, y: 100, width: 800, height: 600)
    var windowNumber: CGWindowID? = nil
    var tabURLs: [String]?
    var tabProfile: String? = nil
    var tabSpace: String? = nil
}

@Suite("Browser windows per scene")
struct BrowserWindowsPerSceneTests {
    private typealias W = SceneBrowserWindows.Window
    private let chrome = BrowserKind.chrome.rawValue

    @Test func otherProfilesWindowsAreMinimizedAndTheScenesComeBack() {
        let windows = [
            W(profile: "Profile 1", isMinimized: false, isSaved: false),   // the scene's, out already
            W(profile: "Default", isMinimized: false, isSaved: false),     // another profile: minimized
            W(profile: "Profile 1", isMinimized: true, isSaved: false),    // the scene's, minimized: back
            W(profile: "Profile 2", isMinimized: true, isSaved: false),    // already minimized: left
        ]
        let plan = SceneBrowserWindows.plan(windows, profile: "Profile 1")
        #expect(plan == .init(minimize: [1], unminimize: [2], openWindow: false))
    }

    @Test func savedWindowsComeBackWhateverTheirProfile() {
        let windows = [
            W(profile: "Default", isMinimized: false, isSaved: true),     // saved, other profile: kept
            W(profile: "Profile 2", isMinimized: true, isSaved: true),    // saved and minimized: back
            W(profile: "Profile 2", isMinimized: false, isSaved: false),  // not saved: minimized
            W(profile: "Profile 1", isMinimized: false, isSaved: false),
        ]
        let plan = SceneBrowserWindows.plan(windows, profile: "Profile 1")
        #expect(plan.minimize == [2])
        #expect(plan.unminimize == [1])
        #expect(!plan.openWindow)
    }

    @Test func windowsWhoseProfileIsUnknownAreLeftAlone() {
        let windows = [
            W(profile: nil, isMinimized: false, isSaved: false),
            W(profile: nil, isMinimized: true, isSaved: false),
            W(profile: "Default", isMinimized: false, isSaved: false),
        ]
        let plan = SceneBrowserWindows.plan(windows, profile: "Profile 1")
        #expect(plan.minimize == [2])
        #expect(plan.unminimize.isEmpty)
        // A window might be on the profile: none opens, so a switch never stacks up windows.
        #expect(!plan.openWindow)
    }

    @Test func aWindowOpensWhenNoneIsOnTheProfile() {
        // No windows at all, or only other profiles' (saved ones too): one opens.
        #expect(SceneBrowserWindows.plan([], profile: "Profile 1").openWindow)
        let others = [W(profile: "Default", isMinimized: false, isSaved: true),
                      W(profile: "Profile 2", isMinimized: false, isSaved: false)]
        let plan = SceneBrowserWindows.plan(others, profile: "Profile 1")
        #expect(plan.openWindow && plan.minimize == [1])
        #expect(SceneBrowserWindows.showsWindows(others, plan: plan, profile: "Profile 1"))
        // A minimized window on the profile comes back instead.
        let minimized = [W(profile: "Profile 1", isMinimized: true, isSaved: false)]
        #expect(SceneBrowserWindows.plan(minimized, profile: "Profile 1") == .init(unminimize: [0], openWindow: false))
        #expect(SceneBrowserWindows.newWindowArguments(.chrome, profile: "Profile 1")
                == ["-g", "-n", "-b", chrome, "--args", "--profile-directory=Profile 1", "--new-window"])
    }

    @Test func runsOnlyWhenTheBrowserStaysOutAndNotUnderLeaveAlone() {
        func runs(_ policy: ExitPolicy, apps: Set<String>, neverHide: Set<String> = []) -> Bool {
            SceneBrowserWindows.shouldRun(policy: policy, browser: chrome, sceneApps: apps, neverHide: neverHide)
        }
        #expect(runs(.hide, apps: [chrome]))
        #expect(runs(.quit, apps: [chrome]))
        #expect(!runs(.leave, apps: [chrome]))
        // Not the scene's: the exit policy hides the whole browser instead.
        #expect(!runs(.hide, apps: ["com.apple.Notes"]))
        #expect(runs(.hide, apps: [], neverHide: [chrome]))
        #expect(!runs(.leave, apps: [], neverHide: [chrome]))
    }

    @Test func windowProfilesComeFromTheirTitles() {
        let profiles = [BrowserProfile(directory: "Default", names: ["Personal"]),
                        BrowserProfile(directory: "Profile 1", names: ["Work"])]
        let titles = ["Inbox - Google Chrome - Work", "News - Google Chrome - Personal", "Untitled"]
        let windows = titles.map { t in
            W(profile: ChromiumProfiles.profile(forTitle: t, among: profiles, appName: "Google Chrome"),
              isMinimized: false, isSaved: false)
        }
        #expect(windows.map(\.profile) == ["Profile 1", "Default", nil])
        #expect(SceneBrowserWindows.plan(windows, profile: "Profile 1").minimize == [1])
    }

    @Test func summaryLine() {
        #expect(SceneBrowserWindows.summary(minimized: 0, restored: 0, opened: false, profile: "Profile 1") == nil)
        #expect(SceneBrowserWindows.summary(minimized: 2, restored: 1, opened: false, profile: "Profile 1")
                == "profile Profile 1: 1 window brought back, 2 windows of other profiles minimized")
        #expect(SceneBrowserWindows.summary(minimized: 0, restored: 0, opened: true, profile: "Default")
                == "profile Default: a window opened")
    }

    // MARK: Arc space per scene

    private let spaces = [ArcSpace(id: "S1", title: "Work", urls: []),
                          ArcSpace(id: "S2", title: "Home", urls: [])]

    @Test func spacesParseFromTheScript() {
        let out = "S1\tWork\nS2\tHome\tand more\n\nbroken\n\tNo id\nS3\t\n"
        let parsed = SceneArcSpaces.parse(out)
        #expect(parsed.map(\.id) == ["S1", "S2", "S3"])
        #expect(parsed.map(\.title) == ["Work", "Home\tand more", ""])
        #expect(SceneArcSpaces.parse("").isEmpty)
        // Read from one window, two Apple Events, never incognito.
        #expect(SceneArcSpaces.read.contains("id of spaces of w"))
        #expect(SceneArcSpaces.read.contains("incognito of x"))
        #expect(!SceneArcSpaces.read.contains("make new window"))
    }

    @Test func theScenesSpaceIsFoundByIdThenTitle() {
        #expect(SceneArcSpaces.live(.init(id: "S2", title: "Old name"), among: spaces)?.title == "Home")
        // Made again: a new id, the same title.
        #expect(SceneArcSpaces.live(.init(id: "S9", title: "Work"), among: spaces)?.id == "S1")
        #expect(SceneArcSpaces.live(.init(id: "S9", title: "Gone"), among: spaces) == nil)
        #expect(SceneArcSpaces.selection(.init(id: "S9", title: "Work"), among: spaces) == "S1")
        #expect(SceneArcSpaces.selection(.init(id: "S9", title: "Gone"), among: spaces) == "S9")
        #expect(SceneArcSpaces.selection(nil, among: spaces) == nil)
    }

    @Test func aGoneSpaceStaysInTheMenuWithScenesWords() {
        let gone = SceneArcSpace(id: "S9", title: "Trip")
        #expect(SceneArcSpaces.choices(spaces, chosen: gone).map(\.title) == ["Work", "Home", "Trip"])
        #expect(SceneArcSpaces.choices(spaces, chosen: .init(id: "S1", title: "Work")).count == 2)
        #expect(SceneArcSpaces.choices([], chosen: nil).isEmpty)
        #expect(SceneArcSpaces.goneMessage("Trip") == "Arc has no space called Trip now. Pick another, or Any Space.")
    }

    @Test func focusingAndOpeningScripts() {
        let space = SceneArcSpace(id: "S\"1", title: "Wo\\rk")
        let focus = SceneArcSpaces.focusScript(space)
        #expect(focus.contains(#"space id "S\"1" of w"#))
        #expect(focus.contains(#"whose title is "Wo\\rk""#))
        #expect(focus.contains("focus sp"))
        #expect(focus.contains("make new window"))
        #expect(focus.contains("return found"))
        let open = SceneArcSpaces.openScript("https://example.com/a?b=\"c\"", in: space)
        #expect(open.contains(#"make new tab with properties {URL:"https://example.com/a?b=\"c\""}"#))
        #expect(open.contains("activate"))
        // The tab is made after the space is focused.
        let focusAt = open.range(of: "focus sp")!.lowerBound
        #expect(focusAt < open.range(of: "make new tab")!.lowerBound)
        #expect(SceneArcSpaces.found("ok\n"))
        #expect(!SceneArcSpaces.found("gone"))
    }

    @Test func spacesAreReadAgainOnlyAfterAWhile() {
        let t = Date(timeIntervalSince1970: 1_000_000)
        #expect(SceneArcSpaces.isFresh(readAt: t, now: t.addingTimeInterval(5)))
        #expect(!SceneArcSpaces.isFresh(readAt: t, now: t.addingTimeInterval(SceneArcSpaces.freshFor)))
        // The clock went back: read again.
        #expect(!SceneArcSpaces.isFresh(readAt: t, now: t.addingTimeInterval(-1)))
    }

    @Test func scenesDecodeWithAndWithoutASpace() throws {
        let old = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"Work","bundleIDs":["company.thebrowser.Browser"],"layouts":{},"browserProfiles":{"com.google.Chrome":"Profile 1"}}"#
        let decoded = try JSONDecoder().decode(SavedScene.self, from: Data(old.utf8))
        #expect(decoded.arcSpace == nil)
        #expect(decoded.browserProfiles == [chrome: "Profile 1"])
        var scene = decoded
        scene.arcSpace = .init(id: "S1", title: "Work")
        let again = try JSONDecoder().decode(SavedScene.self, from: JSONEncoder().encode(scene))
        #expect(again.arcSpace == .init(id: "S1", title: "Work"))
        #expect(again == scene)
    }
}

@Suite("Chrome profiles and Arc spaces")
struct ProfilesAndSpacesTests {
    private let localState = #"""
    {"browser":{},"profile":{"profiles_order":["Profile 1","Default"],"info_cache":{
      "Default":{"name":"Person 1","gaia_given_name":"Ho","is_using_default_name":true},
      "Profile 1":{"name":"Work","gaia_name":"Ho Yang"},
      "Profile 3":{"name":"Home Work"},
      "Broken":"not a dict"}}}
    """#

    private var profiles: [BrowserProfile] { ChromiumProfiles.parse(localState: Data(localState.utf8)) }

    @Test func localStateListsProfilesInMenuOrder() {
        #expect(profiles.map(\.directory) == ["Profile 1", "Default", "Profile 3"])
        #expect(profiles[1].names == ["Person 1", "Ho"])
        #expect(ChromiumProfiles.parse(localState: Data("{}".utf8)).isEmpty)
        #expect(ChromiumProfiles.parse(localState: Data("not json".utf8)).isEmpty)
        #expect(ChromiumProfiles.localStatePath(.chrome) == "Google/Chrome/Local State")
        #expect(ChromiumProfiles.localStatePath(.brave) == "BraveSoftware/Brave-Browser/Local State")
        #expect(ChromiumProfiles.localStatePath(.safari) == nil)
    }

    @Test func windowTitleNamesTheProfile() {
        let p = profiles
        func dir(_ title: String) -> String? { ChromiumProfiles.profile(forTitle: title, among: p, appName: "Google Chrome") }
        #expect(dir("Inbox - Google Chrome - Work") == "Profile 1")
        #expect(dir("Inbox - Work") == "Profile 1")
        #expect(dir("Inbox - Work - Google Chrome") == "Profile 1")
        #expect(dir("Plans – Home Work") == "Profile 3")              // not taken for "Work"
        #expect(dir("New Tab - Google Chrome - Ho") == "Default")     // shown under the account's name
        #expect(dir("Inbox - Google Chrome") == nil)                  // no profile in the title
        #expect(dir("Homework") == nil)
        // One profile: Chrome adds no name, and there's only one answer.
        let one = [BrowserProfile(directory: "Default", names: ["Person 1"])]
        #expect(ChromiumProfiles.profile(forTitle: "Inbox", among: one, appName: "Google Chrome") == "Default")
        // Two profiles with the same name: no guess.
        let twins = [BrowserProfile(directory: "A", names: ["Me"]), BrowserProfile(directory: "B", names: ["Me"])]
        #expect(ChromiumProfiles.profile(forTitle: "x - Me", among: twins, appName: "Google Chrome") == nil)
        // Edge puts a zero-width space in its name.
        #expect(ChromiumProfiles.profile(forTitle: "Bing - Work - Microsoft\u{200B} Edge", among: p,
                                         appName: "Microsoft Edge") == "Profile 1")
    }

    @Test func openCommandPicksTheProfile() {
        #expect(ChromiumProfiles.openArguments(.chrome, profile: "Profile 1", urls: ["https://a", "https://b"])
                == ["-n", "-b", "com.google.Chrome", "--args", "--profile-directory=Profile 1", "--new-window",
                    "https://a", "https://b"])
        #expect(ChromiumProfiles.openArguments(.edge, profile: "Default", urls: [])[2] == "com.microsoft.edgemac")
    }

    @Test func matchingPrefersTheSameProfileAndSkipsOthers() {
        let tabs = ["https://a", "https://b"]
        // Same tabs in Personal and in Work: the Work window, though it's further back.
        #expect(TabMatching.best(for: tabs, profile: "Profile 1", among: [tabs, tabs],
                                 profiles: ["Default", "Profile 1"]) == 1)
        // Same profile beats unknown even with fewer shared tabs.
        #expect(TabMatching.best(for: tabs, profile: "Profile 1", among: [tabs, ["https://a", "https://q"]],
                                 profiles: [nil, "Profile 1"]) == 1)
        // Only another profile has them: no match, so restore opens one in the right profile.
        #expect(TabMatching.best(for: tabs, profile: "Profile 1", among: [tabs], profiles: ["Default"]) == nil)
        // Unknown profile on either side still matches by tabs.
        #expect(TabMatching.best(for: tabs, profile: nil, among: [tabs], profiles: ["Default"]) == 0)
        #expect(TabMatching.best(for: tabs, profile: "Profile 1", among: [tabs], profiles: [nil]) == 0)

        var saved = browserSnapshot(tabs)
        saved.tabs?.profile = "Profile 1"
        let live = [ProfiledWindow(tabURLs: tabs, tabProfile: "Default"), ProfiledWindow(tabURLs: tabs, tabProfile: "Profile 1")]
        #expect(WindowMatcher.choose(for: saved, among: live, displays: screen, tabsKnown: true) == 1)
    }

    @Test func savedTabsKeepProfileAndSpace() throws {
        var w = LiveWindow.BrowserWindow(id: 1, urls: ["https://a"], activeTab: 1)
        w.profile = "Profile 1"
        #expect(BrowserScripts.savedTabs(w) == BrowserTabs(urls: ["https://a"], activeIndex: 0, profile: "Profile 1"))
        let arc = LiveWindow.BrowserWindow(id: 0, urls: [], activeTab: 0,
                                           arc: .init(windowID: "W", activeSpace: "S2",
                                                      spaces: [ArcSpace(id: "S1", title: "Home", urls: []),
                                                               ArcSpace(id: "S2", title: "Work", urls: [])]))
        // An empty space is still worth saving.
        #expect(BrowserScripts.savedTabs(arc) == BrowserTabs(urls: [], activeIndex: 0, space: "S2", spaceTitle: "Work"))
        // Round trip, and tabs saved before these fields still decode.
        let tabs = BrowserTabs(urls: ["https://a"], activeIndex: 0, profile: "Default", space: "S", spaceTitle: "T")
        #expect(try JSONDecoder().decode(BrowserTabs.self, from: JSONEncoder().encode(tabs)) == tabs)
        let old = try JSONDecoder().decode(BrowserTabs.self, from: Data(#"{"urls":["https://a"],"activeIndex":0}"#.utf8))
        #expect(old.profile == nil && old.space == nil && old.spaceTitle == nil)
    }

    private let arcOutput = [
        "W\tWIN-1\tSP-B\tT2\tDocs\twith a tab",
        "S\tSP-A\tHome\tT0\u{1F}topApp\u{1F}https://mail\tT1\u{1F}pinned\u{1F}https://a",
        "S\tSP-B\tWork\tT2\u{1F}unpinned\u{1F}https://b\tT3\u{1F}unpinned\u{1F}https://c",
        "W\tWIN-2\tSP-A\t\tHome",
        "S\tSP-A\tHome\tT1\u{1F}pinned\u{1F}https://a",
        "garbage",
    ].joined(separator: "\n")

    @Test func arcOutputParses() {
        let windows = ArcScripts.parse(arcOutput)
        #expect(windows.count == 2)
        #expect(windows[0].id == "WIN-1" && windows[0].title == "Docs\twith a tab")
        #expect(windows[0].spaces.map(\.title) == ["Home", "Work"])
        #expect(windows[0].spaces[0].urls == ["https://a"])        // favorites are left out
        #expect(windows[0].activeTab == 1)                          // T2 is the first tab of Work
        #expect(windows[1].activeTab == 0)                          // no active tab reported
        let live = ArcScripts.browserWindow(windows[0])
        #expect(live.urls == ["https://b", "https://c"] && live.arc?.activeSpace == "SP-B")
        #expect(BrowserKind(bundleID: "company.thebrowser.Browser") == .arc)
        #expect(!BrowserKind.arc.isChromium && BrowserKind.arc.canAddTabs)
        #expect(BrowserScripts.readTabs(.arc) == ArcScripts.read)
    }

    @Test func arcWindowsPairByTitleThenOrder() {
        // Unique titles pair; the leftover pair goes in order.
        #expect(ArcScripts.pair(scriptTitles: ["A", "B", "C"], axTitles: ["C", "X", "A"]) == [0: 2, 1: 1, 2: 0])
        // Two windows titled alike: by order.
        #expect(ArcScripts.pair(scriptTitles: ["A", "A"], axTitles: ["A", "A"]) == [0: 0, 1: 1])
        // Counts differ and titles don't help: nothing is guessed.
        #expect(ArcScripts.pair(scriptTitles: ["A", "B"], axTitles: ["X"]) == [:])
    }

    @Test func arcPlanSwitchesSpaceAndAddsTabs() {
        let state = LiveWindow.ArcState(windowID: "W", activeSpace: "SP-A",
                                        spaces: [ArcSpace(id: "SP-A", title: "Home", urls: ["https://a"]),
                                                 ArcSpace(id: "SP-B", title: "Work", urls: ["https://b"])])
        let work = BrowserTabs(urls: ["https://b", "https://c"], activeIndex: 1, space: "SP-B", spaceTitle: "Work")
        #expect(ArcScripts.plan(saved: work, live: state, liveActive: 1)
                == .init(focus: "SP-B", missing: ["https://c"], select: "https://c", spaceGone: false))
        // A space made again has a new id: found by title.
        var remade = work
        remade.space = "OLD"
        #expect(ArcScripts.plan(saved: remade, live: state, liveActive: 1).focus == "SP-B")
        // Already showing, nothing missing, the saved tab showing: nothing to do.
        let home = BrowserTabs(urls: ["https://a"], activeIndex: 0, space: "SP-A", spaceTitle: "Home")
        #expect(ArcScripts.plan(saved: home, live: state, liveActive: 1).isEmpty)
        // The space is gone: tabs go to the space showing.
        let gone = BrowserTabs(urls: ["https://z"], activeIndex: 0, space: "X", spaceTitle: "Gone")
        let plan = ArcScripts.plan(saved: gone, live: state, liveActive: 1)
        #expect(plan.spaceGone && plan.focus == nil && plan.missing == ["https://z"])

        let script = ArcScripts.fill(windowID: "W", plan: ArcScripts.plan(saved: work, live: state, liveActive: 1))
        #expect(script.contains(#"set w to window id "W""#))
        #expect(script.contains(#"focus (space id "SP-B" of w)"#))
        #expect(script.contains(#"make new tab with properties {URL:"https://c"}"#))
        #expect(script.contains(#"if u is "https://c" or u is "https://c/" then"#))
        let open = ArcScripts.openWindow(work)
        #expect(open.contains("make new window") && open.contains(#"space id "SP-B" of w"#))
        #expect(open.contains(#"whose title is "Work""#) && open.contains(#"{"https://b", "https://c"}"#))
        #expect(BrowserScripts.openWindow(.arc, tabs: work, frame: .zero) == open)
    }

    @Test func arcMatchingFindsTheSpaceThenAnyArcWindow() {
        var saved = browserSnapshot(["https://b"])
        saved.tabs?.space = "SP-B"
        let live = [ProfiledWindow(title: "Home", tabURLs: ["https://a"], tabSpace: "SP-A"),
                    ProfiledWindow(title: "Work", tabURLs: ["https://x"], tabSpace: "SP-B")]
        #expect(WindowMatcher.choose(for: saved, among: live, displays: screen, tabsKnown: true) == 1)
        #expect(WindowMatcher.reason(for: saved, matched: live[1]) == "space")
        // No window shows the space: any Arc window can switch to it.
        saved.tabs?.space = "SP-C"
        #expect(WindowMatcher.choose(for: saved, among: live, displays: screen, tabsKnown: true) == 0)
        #expect(WindowMatcher.reason(for: saved, matched: live[0]) == "arcWindow")
    }
}

@Suite("Dia profiles")
struct DiaProfileTests {
    @Test func readsProfileNamesInDiaOrder() {
        // As `DiaScripts.read` prints them: one name per line.
        let out = "Personal\nWork\n\nWork\nSide \"Project\"\n"
        #expect(DiaScripts.parse(out) == ["Personal", "Work", "Side \"Project\""])
        #expect(DiaScripts.parse("").isEmpty)
        #expect(DiaScripts.read.contains("tell application id \"company.thebrowser.dia\""))
        #expect(DiaScripts.read.contains("name of every profile of window 1"))
        #expect(!DiaScripts.read.contains("make new"))
    }

    @Test func outcomesFromScriptOutput() {
        #expect(DiaScripts.Outcome("ok\n") == .ok)
        #expect(DiaScripts.Outcome("gone") == .gone)
        #expect(DiaScripts.Outcome(" nowindow ") == .noWindow)
        #expect(DiaScripts.Outcome("huh") == .other("huh"))
    }

    @Test func focusScriptSwitchesTheFrontWindowByName() {
        let s = DiaScripts.focusScript(profile: "Work \"A\"")
        #expect(s.contains(#"if (name of every profile of w) does not contain "Work \"A\"" then return "gone""#))
        #expect(s.contains(#"if current is not "Work \"A\"" then focus profile "Work \"A\"" of w"#))
        #expect(s.contains(#"return "nowindow""#))
        #expect(!s.contains("make new"))
    }

    @Test func openScriptAddsATabInTheProfile() throws {
        let s = DiaScripts.openScript("https://example.com/?q=\"x\"", profile: "Work")
        #expect(s.contains(#"focus profile "Work" of w"#))
        #expect(s.contains(#"make new tab at end of tabs of profile "Work" of w with properties {URL:"https://example.com/?q=\"x\""}"#))
        #expect(s.contains("activate"))
        // A gone profile or no window opens nothing; the caller opens the site as usual.
        let gone = try #require(s.range(of: #"return "gone""#))
        let make = try #require(s.range(of: "make new tab"))
        #expect(gone.lowerBound < make.lowerBound)
    }

    @Test func menuChoicesKeepAGoneProfile() {
        #expect(SceneDiaProfiles.choices(["Personal", "Work"], chosen: nil) == ["Personal", "Work"])
        #expect(SceneDiaProfiles.choices(["Personal", "Work"], chosen: "Work") == ["Personal", "Work"])
        #expect(SceneDiaProfiles.choices(["Personal"], chosen: "Old") == ["Personal", "Old"])
        // Dia not running: the scene's profile alone, so it stays ticked.
        #expect(SceneDiaProfiles.choices([], chosen: "Work") == ["Work"])
        #expect(SceneDiaProfiles.showsMenu(installed: true, chosen: nil))
        #expect(SceneDiaProfiles.showsMenu(installed: false, chosen: "Work"))
        #expect(!SceneDiaProfiles.showsMenu(installed: false, chosen: nil))
        #expect(SceneDiaProfiles.goneMessage("Old") == "Dia has no profile called Old now. Pick another, or Any Profile.")
    }

    @Test func switchReportLines() {
        let ok = SceneDiaProfiles.report(.ok, profile: "Work")
        #expect(ok.shown == "showing profile Work")
        #expect(ok.note == nil)
        #expect(SceneDiaProfiles.report(.gone, profile: "Old").note == SceneDiaProfiles.goneMessage("Old"))
        #expect(SceneDiaProfiles.report(.noWindow, profile: "Work").note == "Dia has no window open, profile Work not shown")
        #expect(SceneDiaProfiles.report(.other(""), profile: "Work").note == "couldn't show profile Work")
        #expect(SceneDiaProfiles.report(.other("x"), profile: "Work").shown == nil)
    }

    @Test func scenesDecodeWithAndWithoutADiaProfile() throws {
        let old = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"Work","bundleIDs":[],"layouts":{}}"#
        var scene = try JSONDecoder().decode(SavedScene.self, from: Data(old.utf8))
        #expect(scene.diaProfile == nil)
        scene.diaProfile = "Work"
        let again = try JSONDecoder().decode(SavedScene.self, from: JSONEncoder().encode(scene))
        #expect(again.diaProfile == "Work")
        #expect(again == scene)
    }

    /// Dia isn't a `BrowserKind`: its tabs aren't read with Chrome's script, and it
    /// isn't offered a Chromium Local State profile menu.
    @Test func diaStaysOutOfTheChromiumPaths() {
        #expect(BrowserKind(bundleID: DiaScripts.bundleID) == nil)
        #expect(!SceneBrowserProfiles.browsers.map(\.rawValue).contains(DiaScripts.bundleID))
    }
}

@Suite("Arrangements")
struct ArrangementTests {
    /// A 1440×900 display under a 25 pt menu bar; with the 8 pt gap the tiles use (8, 33)–(1432, 892).
    private let visible = CGRect(x: 0, y: 25, width: 1440, height: 875)
    private let area = CGRect(x: 8, y: 33, width: 1424, height: 859)
    private func frames(_ style: Arrangement.Style, _ n: Int, in r: CGRect? = nil, ratio: Double = 0.6, gap: Double = 8) -> [CGRect] {
        ArrangementGeometry.frames(Arrangement(style: style, mainRatio: ratio, gap: gap), count: n, in: r ?? visible)
    }

    /// Inside the area, on whole points, and no two tiles overlap.
    private func tiles(_ f: [CGRect], in area: CGRect) -> Bool {
        let inside = f.allSatisfy { area.contains($0) && $0 == $0.integral && $0.width > 0 && $0.height > 0 }
        let apart = f.indices.allSatisfy { i in f.indices.allSatisfy { j in i == j || f[i].intersection(f[j]).isEmpty } }
        return inside && apart
    }

    @Test func noWindowsNoFrames() {
        for style in Arrangement.Style.allCases { #expect(frames(style, 0).isEmpty) }
        #expect(frames(.columns, 3, in: .zero).isEmpty)
    }

    @Test func oneWindowFillsTheAreaExceptCenterStage() {
        #expect(frames(.columns, 1) == [area])
        #expect(frames(.mainStack, 1) == [area])
        #expect(frames(.quarters, 1) == [area])
        // Centre stage keeps it centred at the ratio: 0.6 × 1424 = 854 wide.
        #expect(frames(.center, 1) == [CGRect(x: 293, y: 33, width: 854, height: 859)])
    }

    @Test func twoWindows() {
        let halves = [CGRect(x: 8, y: 33, width: 708, height: 859), CGRect(x: 724, y: 33, width: 708, height: 859)]
        #expect(frames(.columns, 2) == halves)
        #expect(frames(.quarters, 2) == halves)
        let ms = frames(.mainStack, 2)
        #expect(ms[0] == CGRect(x: 8, y: 33, width: 850, height: 859))   // round(1416 × 0.6)
        #expect(ms[1] == CGRect(x: 866, y: 33, width: 566, height: 859))
        let c = frames(.center, 2)
        #expect(abs(c[0].midX - area.midX) <= 1 && c[1].minX == area.minX && c[1].maxX + 8 <= c[0].minX)
    }

    @Test func threeWindowsSplitUnevenWidthsExactly() {
        let cols = frames(.columns, 3)
        #expect(cols.map(\.width) == [469, 469, 470])
        #expect(cols[0].minX == 8 && cols.last?.maxX == 1432)
        #expect(cols[1].minX - cols[0].maxX == 8 && cols[2].minX - cols[1].maxX == 8)
        let ms = frames(.mainStack, 3)
        #expect(ms[1] == CGRect(x: 866, y: 33, width: 566, height: 425))
        #expect(ms[2] == CGRect(x: 866, y: 466, width: 566, height: 426))
        // Quarters with three: a left half at full height and two right quarters.
        let q = frames(.quarters, 3)
        #expect(q[0] == CGRect(x: 8, y: 33, width: 708, height: 859))
        #expect(q[1] == CGRect(x: 724, y: 33, width: 708, height: 425) && q[2].minY == 466)
        let c = frames(.center, 3)
        #expect(c[1].minX == area.minX && c[2].maxX == area.maxX && c[1].width == c[2].width)
        for style in Arrangement.Style.allCases { #expect(tiles(frames(style, 3), in: area), "\(style)") }
    }

    @Test func fourWindows() {
        let q = frames(.quarters, 4)
        // Column by column: top-left, bottom-left, top-right, bottom-right.
        #expect(q == [CGRect(x: 8, y: 33, width: 708, height: 425), CGRect(x: 8, y: 466, width: 708, height: 426),
                      CGRect(x: 724, y: 33, width: 708, height: 425), CGRect(x: 724, y: 466, width: 708, height: 426)])
        let c = frames(.center, 4)
        // Others alternate left, right, left: the left side stacks two.
        #expect(c[1].minX == 8 && c[3].minX == 8 && c[1].maxY < c[3].minY && c[2].maxX == 1432 && c[2].height == 859)
        for style in Arrangement.Style.allCases { #expect(tiles(frames(style, 4), in: area), "\(style)") }
    }

    @Test func fiveAndMoreWindows() {
        let q5 = frames(.quarters, 5)
        #expect(q5.count == 5 && q5[0].height == 859 && Set(q5.map(\.minX)).count == 3)
        let q6 = frames(.quarters, 6)
        #expect(q6.count == 6 && q6.allSatisfy { $0.height < 430 })
        let ms = frames(.mainStack, 5)
        #expect(ms[1...].allSatisfy { $0.minX == 866 } && ms.last?.maxY == 892)
        for style in Arrangement.Style.allCases {
            for n in [5, 6, 7] {
                let f = frames(style, n)
                #expect(f.count == n && f.allSatisfy { area.contains($0) }, "\(style) \(n)")
            }
            #expect(tiles(frames(style, 5), in: area), "\(style)")
        }
        // Six columns would be 230 pt wide, under the 240 pt minimum: they overlap instead.
        #expect(!tiles(frames(.columns, 6), in: area) && tiles(frames(.quarters, 7), in: area))
    }

    @Test func tooManyWindowsOverlapAtTheMinimumSizeInsteadOfShrinking() {
        let cols = frames(.columns, 10)
        #expect(cols.allSatisfy { $0.width == ArrangementGeometry.minimumSize.width })
        #expect(cols.first?.minX == 8 && cols.last?.maxX == 1432)
        #expect(cols.allSatisfy { area.contains($0) })
        // A stack too tall for its windows fans out the same way.
        let ms = frames(.mainStack, 9)
        #expect(ms[1...].allSatisfy { $0.height == ArrangementGeometry.minimumSize.height } && ms.last?.maxY == 892)
        // A display smaller than the minimum: tiles shrink to what's there.
        let tiny = CGRect(x: 0, y: 0, width: 200, height: 120)
        let t = frames(.columns, 3, in: tiny)
        #expect(t.count == 3 && t.allSatisfy { tiny.contains($0) && $0.width <= 184 })
        // Centre stage on a narrow display: the sides keep the minimum width under the centre.
        let narrow = frames(.center, 3, in: CGRect(x: 0, y: 0, width: 700, height: 500))
        #expect(narrow[1].width == 240 && narrow[2].width == 240 && narrow[0].width >= 240)
    }

    @Test func oddVisibleFramesGiveWholePointTiles() {
        let odd = CGRect(x: 0.5, y: 25.3, width: 1001.7, height: 700.9)
        for style in Arrangement.Style.allCases {
            for n in 1...5 {
                let f = frames(style, n, in: odd)
                #expect(f.count == n && f.allSatisfy { $0 == $0.integral && odd.contains($0) }, "\(style) \(n)")
            }
        }
        // A secondary display left of and above the main one has negative coordinates.
        let left = CGRect(x: -1920, y: -200, width: 1920, height: 1080)
        #expect(tiles(frames(.quarters, 4, in: left), in: left.insetBy(dx: 8, dy: 8)))
    }

    @Test func ratioAndGapAreClampedAndEditable() {
        #expect(Arrangement(style: .mainStack, mainRatio: 0.95, gap: -3).clamped == Arrangement(style: .mainStack, mainRatio: 0.8, gap: 0))
        let wide = frames(.mainStack, 2, ratio: 0.95)
        #expect(wide[0].width == (1416 * 0.8).rounded())
        let noGap = frames(.columns, 2, gap: 0)
        #expect(noGap == [CGRect(x: 0, y: 25, width: 720, height: 875), CGRect(x: 720, y: 25, width: 720, height: 875)])
        let big = frames(.columns, 2, gap: 40)
        #expect(big[0].minX == 40 && big[1].minX - big[0].maxX == 40)
    }

    @Test func orderKeepsPreviousSlotsAndAppendsNewWindows() {
        #expect(ArrangementOrder.order(["c", "a", "new", "b"], previous: ["a", "b", "c", "gone"], front: nil) == ["a", "b", "c", "new"])
        #expect(ArrangementOrder.order(["a", "b", "c"], previous: ["a", "b", "c"], front: "c") == ["c", "a", "b"])
        #expect(ArrangementOrder.order(["a"], previous: [], front: "zz") == ["a"])
        // Restore: saved windows left to right, then top to bottom.
        func s(_ x: Double, _ y: Double) -> WindowSnapshot {
            var w = snapshot()
            w.normalizedFrame = CGRect(x: x, y: y, width: 0.3, height: 0.3)
            return w
        }
        #expect(ArrangementOrder.savedOrder([s(0.5, 0), s(0, 0.5), s(0, 0), s(0.5, 0.001)]) == [2, 1, 0, 3])
    }

    private let main = Display(id: "MAIN", bounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
                               visibleFrame: CGRect(x: 0, y: 25, width: 1440, height: 875))
    private let side = Display(id: "SIDE", bounds: CGRect(x: 1440, y: 0, width: 1920, height: 1080),
                               visibleFrame: CGRect(x: 1440, y: 0, width: 1920, height: 1080))
    private func item(_ id: String, x: CGFloat, display: String? = nil) -> ArrangeItem<String> {
        ArrangeItem(id: id, frame: CGRect(x: x, y: 100, width: 600, height: 400), display: display)
    }

    @Test func eachDisplayIsArrangedOnItsOwn() {
        let items = [item("a", x: 100), item("b", x: 1500), item("c", x: 700), item("off", x: 9000)]
        let plans = ArrangementPlanner.plan(items, displays: [main, side], arrangement: { _ in Arrangement(style: .columns) },
                                            previous: [], frontToBack: [])
        #expect(plans.map(\.displayID) == ["MAIN", "SIDE"])
        #expect(plans[0].slots.map(\.id) == ["a", "c"] && plans[0].slots.allSatisfy { main.visibleFrame.contains($0.frame) })
        #expect(plans[1].slots.map(\.id) == ["b"] && plans[1].slots[0].frame == CGRect(x: 1448, y: 8, width: 1904, height: 1064))
        // Off every display: left alone.
        #expect(!plans.flatMap(\.slots).contains { $0.id == "off" })
        // Only the display that changed, and only displays with an arrangement.
        let one = ArrangementPlanner.plan(items, displays: [main, side], arrangement: { _ in Arrangement(style: .columns) },
                                          previous: [], frontToBack: [], only: ["SIDE"])
        #expect(one.map(\.displayID) == ["SIDE"])
        let none = ArrangementPlanner.plan(items, displays: [main, side], arrangement: { $0 == "MAIN" ? Arrangement(style: .quarters) : nil },
                                           previous: [], frontToBack: [])
        #expect(none.map(\.displayID) == ["MAIN"])
    }

    @Test func restoreAssignsWindowsToTheirSavedDisplay() {
        // "a" is on the main display now but was saved on the side one.
        let items = [item("a", x: 100, display: "SIDE"), item("b", x: 1500), item("c", x: 200, display: "UNPLUGGED")]
        let plans = ArrangementPlanner.plan(items, displays: [main, side], arrangement: { _ in Arrangement(style: .mainStack) },
                                            previous: ["b", "a"], frontToBack: [])
        #expect(plans.first { $0.displayID == "SIDE" }?.slots.map(\.id) == ["b", "a"])
        // A saved display that's gone: the window stays where it is.
        #expect(plans.first { $0.displayID == "MAIN" }?.slots.map(\.id) == ["c"])
    }

    @Test func frontWindowTakesTheMainSlotOnlyInStylesWithOne() {
        let items = [item("a", x: 100), item("b", x: 300), item("c", x: 500)]
        for (style, first) in [(Arrangement.Style.mainStack, "c"), (.center, "c"), (.columns, "a"), (.quarters, "a")] {
            let p = ArrangementPlanner.plan(items, displays: [main], arrangement: { _ in Arrangement(style: style) },
                                            previous: ["a", "b", "c"], frontToBack: ["other", "c", "b"])
            #expect(p[0].slots.first?.id == first, "\(style)")
        }
    }

    @Test func onlyDisplaysWhoseWindowsChangedAreTidied() {
        let before: [String: Set<String>] = ["MAIN": ["a", "b"], "SIDE": ["c"]]
        #expect(ArrangementPlanner.displaysToTidy(before: nil, now: before, arranged: ["MAIN", "SIDE"]).isEmpty)
        #expect(ArrangementPlanner.displaysToTidy(before: before, now: before, arranged: ["MAIN", "SIDE"]).isEmpty)
        // A window opened on the side display; one closed on main.
        #expect(ArrangementPlanner.displaysToTidy(before: before, now: ["MAIN": ["a", "b"], "SIDE": ["c", "d"]], arranged: ["MAIN", "SIDE"]) == ["SIDE"])
        #expect(ArrangementPlanner.displaysToTidy(before: before, now: ["SIDE": ["c"], "MAIN": ["a"]], arranged: ["MAIN", "SIDE"]) == ["MAIN"])
        // Dragged from main to side: both.
        #expect(ArrangementPlanner.displaysToTidy(before: before, now: ["MAIN": ["a"], "SIDE": ["c", "b"]], arranged: ["MAIN", "SIDE"]) == ["MAIN", "SIDE"])
        // A display without an arrangement is never tidied.
        #expect(ArrangementPlanner.displaysToTidy(before: before, now: ["MAIN": ["a"], "SIDE": ["c"]], arranged: ["SIDE"]).isEmpty)
        #expect(ArrangementPlanner.change(before: ["a", "b"], now: ["b", "c", "d"]) == "+2 −1 windows")
        let m = ArrangementPlanner.membership([item("a", x: 100), item("b", x: 1500, display: "MAIN"), item("x", x: -5000)], displays: [main, side])
        #expect(m == ["MAIN": ["a", "b"]])
    }

    @Test func burstsDebounce() {
        #expect(TidyDebounce.delay(sinceFirstEvent: .zero) == .milliseconds(400))
        #expect(TidyDebounce.delay(sinceFirstEvent: .milliseconds(1300)) == .milliseconds(200))
        #expect(TidyDebounce.delay(sinceFirstEvent: .seconds(5)) == .zero)
    }

    @Test func arrangementSavesAndOlderScenesDecode() throws {
        var s = SavedScene(name: "Code", bundleIDs: ["com.example"])
        s.arrangement = Arrangement(style: .center, mainRatio: 0.7, gap: 12)
        let back = try JSONDecoder().decode(SavedScene.self, from: JSONEncoder().encode(s))
        #expect(back.arrangement == s.arrangement && back.arrangement(forDisplay: "any") == s.arrangement)
        let old = try JSONDecoder().decode(SavedScene.self, from: Data(#"{"id":"\#(UUID().uuidString)","name":"Old","bundleIDs":[],"layouts":{}}"#.utf8))
        #expect(old.arrangement == nil)
        let bare = try JSONDecoder().decode(Arrangement.self, from: Data(#"{"style":"main-stack"}"#.utf8))
        #expect(bare == Arrangement(style: .mainStack, mainRatio: 0.6, gap: 8))
        #expect(Arrangement.parse(style: "quarters") == .some(.quarters))
        #expect(Arrangement.parse(style: "none") == .some(nil))
        #expect(Arrangement.parse(style: "grid") == nil)
        #expect(Arrangement.Style.allCases.map(\.rawValue) == ["main-stack", "columns", "center", "quarters"])
    }
}

@Suite("Settings")
@MainActor
struct SettingsTests {
    /// A throwaway domain, never the app's own.
    private func withSettings(test: String = #function,
                              _ body: (AppSettings, UserDefaults) -> Void) {
        let throwaway = ThrowawayDefaults(Self.self, test)
        let defaults = throwaway.defaults
        defer { throwaway.remove() }
        body(AppSettings(defaults: defaults), defaults)
    }

    @Test func defaultsWhenNothingIsSaved() {
        withSettings { settings, _ in
            #expect(settings.hideOtherApps)
            #expect(settings.neverHiddenApps.isEmpty)
            #expect(settings.panelAppearance == .system)
        }
    }

    @Test func readsAndWritesTheDocumentedKeys() {
        withSettings { settings, defaults in
            // What `defaults write … hideOtherApps -bool NO` leaves behind.
            defaults.set(false, forKey: "hideOtherApps")
            #expect(!settings.hideOtherApps)
            settings.hideOtherApps = true
            #expect(defaults.object(forKey: "hideOtherApps") as? Bool == true)

            settings.panelAppearance = .dark
            #expect(defaults.string(forKey: "panelAppearance") == "dark")
            defaults.set("purple", forKey: "panelAppearance")
            #expect(settings.panelAppearance == .system)

            settings.addNeverHidden(["com.apple.Music", "com.apple.Music", "", "com.tinyspeck.slackmacgap"])
            #expect(defaults.stringArray(forKey: "neverHiddenApps") == ["com.apple.Music", "com.tinyspeck.slackmacgap"])
            settings.removeNeverHidden(["com.apple.Music"])
            #expect(settings.neverHiddenApps == ["com.tinyspeck.slackmacgap"])
        }
    }

    @Test func keysKeepTheirNames() {
        #expect(SettingsKey.allCases.map(\.rawValue)
                == ["hideOtherApps", "neverHiddenApps", "panelAppearance", "exitPolicy", "linksMayQuitApps", "shortcuts", "activeSceneID", "previousSceneID", "onboardingCompleted",
                    "sceneBarDisplay", "sceneBarDisplayName", "dockOfferDeclined", "learnLayouts", "layoutUpdatedCard",
                    "capsLockHyper", "capsLockHyperApplied", "capsLockHyperHeld"])
    }

    @Test func appearanceNames() {
        #expect(PanelAppearance.system.appearanceName == nil)
        #expect(PanelAppearance.light.appearanceName == .aqua)
        #expect(PanelAppearance.dark.appearanceName == .darkAqua)
    }

    @Test func neverHiddenAppsStayVisible() {
        let running = [HidePolicy.RunningApp(bundleID: "com.apple.Music", isRegular: true, isHidden: false),
                       .init(bundleID: "com.hnc.Discord", isRegular: true, isHidden: false),
                       .init(bundleID: "com.apple.Safari", isRegular: true, isHidden: false)]
        let hide = HidePolicy.bundleIDsToHide(running: running, scene: ["com.apple.Safari"], own: nil,
                                              neverHide: ["com.apple.Music", "com.example.notRunning"])
        #expect(hide == ["com.hnc.Discord"])
    }

    @Test func addableRunningAppsSkipListedOwnAndBackgroundApps() {
        let running: [NeverHiddenPolicy.Candidate] = [
            .init(bundleID: "com.hnc.Discord", name: "discord", isRegular: true),
            .init(bundleID: "com.apple.Music", name: "Music", isRegular: true),
            .init(bundleID: "com.apple.Safari", name: "Safari", isRegular: true),
            .init(bundleID: "dev.layoutkeeper.LayoutKeeper", name: "Setpiece", isRegular: true),
            .init(bundleID: "com.example.agent", name: "Agent", isRegular: false),
            .init(bundleID: "com.apple.Safari", name: "Safari", isRegular: true),
        ]
        let addable = NeverHiddenPolicy.addable(running: running, listed: ["com.apple.Music"],
                                                own: "dev.layoutkeeper.LayoutKeeper")
        #expect(addable.map(\.bundleID) == ["com.hnc.Discord", "com.apple.Safari"])
    }

    @Test func loginItemStatus() {
        #expect(LoginItemPolicy.isOn(.enabled))
        #expect(LoginItemPolicy.isOn(.requiresApproval))
        #expect(!LoginItemPolicy.isOn(.notRegistered))
        #expect(!LoginItemPolicy.isOn(.notFound))
        #expect(LoginItemPolicy.note(.enabled) == nil)
        #expect(LoginItemPolicy.note(.notRegistered) == nil)
        #expect(LoginItemPolicy.note(.requiresApproval) != nil)
        #expect(LoginItemPolicy.needsApproval(.requiresApproval))
        #expect(!LoginItemPolicy.needsApproval(.enabled))
    }
}

@Suite("Exit policy")
@MainActor
struct ExitPolicyTests {
    private let own = "dev.layoutkeeper.LayoutKeeper"
    private let finder = "com.apple.finder"
    private func app(_ id: String, regular: Bool = true, hidden: Bool = false) -> HidePolicy.RunningApp {
        .init(bundleID: id, isRegular: regular, isHidden: hidden)
    }
    private var running: [HidePolicy.RunningApp] {
        [app("com.apple.Safari"), app("com.apple.Mail"), app("com.apple.Music"), app("md.obsidian", hidden: true),
         app("com.hnc.Discord"), app("com.hnc.Discord"), app(finder), app(own), app("com.example.agent", regular: false)]
    }
    private func plan(_ policy: ExitPolicy) -> ExitPlanner.Plan {
        ExitPlanner.plan(policy: policy, running: running, scene: ["com.apple.Safari"],
                         otherScenesApps: ["com.apple.Mail", "md.obsidian", "com.hnc.Discord", finder, own, "com.apple.Music"],
                         own: own, neverHide: ["com.apple.Music"])
    }
    private func folderWindow(_ folders: [String]) -> WindowSnapshot {
        WindowSnapshot(bundleID: "com.apple.finder", title: "", documentURL: nil, displayID: "D",
                       normalizedFrame: .zero, appIndex: 0, windowNumber: nil,
                       tabs: BrowserTabs(urls: folders, activeIndex: 0))
    }
    private func scene(_ name: String, apps: [String], folders: [String] = []) -> SavedScene {
        var s = SavedScene(name: name, bundleIDs: apps)
        if !folders.isEmpty {
            s.layouts["k"] = Layout(windows: folders.map { folderWindow([$0]) }, capturedAt: .now)
        }
        return s
    }

    @Test func leaveAloneTouchesNothing() {
        #expect(plan(.leave) == ExitPlanner.Plan())
    }

    @Test func hideMatchesTheOldHiding() {
        let hide = plan(.hide)
        #expect(hide.quit.isEmpty)
        #expect(hide.hide == HidePolicy.bundleIDsToHide(running: running, scene: ["com.apple.Safari"], own: own,
                                                        neverHide: ["com.apple.Music"]))
        #expect(!hide.hide.contains("com.apple.Music"))
        #expect(!hide.hide.contains(own))
    }

    @Test func quitOnlyQuitsOtherScenesAppsAndNeverFinderOwnOrNeverHidden() {
        let p = plan(.quit)
        // Hidden apps of other scenes quit too; each app once.
        #expect(p.quit == ["com.apple.Mail", "md.obsidian", "com.hnc.Discord"])
        // Finder can't be quit, so it's hidden; Never Hidden (Music) is neither.
        #expect(p.hide == [finder])
    }

    @Test func quitHidesAppsInNoScene() {
        let p = ExitPlanner.plan(policy: .quit, running: [app("com.apple.Mail"), app("com.example.Loose")],
                                 scene: [], otherScenesApps: ["com.apple.Mail"], own: own, neverHide: [])
        #expect(p.quit == ["com.apple.Mail"])
        #expect(p.hide == ["com.example.Loose"])
    }

    @Test func otherScenesAppsLeaveOutTheTarget() {
        let a = scene("A", apps: ["x", "y"]), b = scene("B", apps: ["y", "z"])
        #expect(ExitPlanner.otherScenesApps([a, b], target: a.id) == ["y", "z"])
    }

    @Test func quitAppsPutTheirScenesToSleepButNotAsleepOrTargetScenes() {
        let target = scene("T", apps: ["mail"])
        let a = scene("A", apps: ["mail", "notes", "music"])
        var asleep = scene("Z", apps: ["notes"])
        asleep.sleep = SleepState(since: .now, runningBundleIDs: [], displayKey: "k", layout: Layout(windows: [], capturedAt: .now))
        let none = scene("N", apps: ["other"])
        let result = ExitPlanner.scenesToPutToSleep(quit: ["notes", "music", "mail"], scenes: [target, a, asleep, none],
                                                    target: target.id)
        #expect(result.map(\.id) == [a.id])
        #expect(result.first?.apps == ["notes", "music", "mail"])
    }

    @Test func defaultFollowsTheOlderHideSetting() {
        #expect(ExitPolicy.resolve(stored: nil, hideOtherApps: nil) == .hide)
        #expect(ExitPolicy.resolve(stored: nil, hideOtherApps: true) == .hide)
        #expect(ExitPolicy.resolve(stored: nil, hideOtherApps: false) == .leave)
        #expect(ExitPolicy.resolve(stored: "quit", hideOtherApps: false) == .quit)
        #expect(ExitPolicy.resolve(stored: "explode", hideOtherApps: false) == .leave)
        #expect(ExitPolicy.effective(scene: nil, default: .quit) == .quit)
        #expect(ExitPolicy.effective(scene: .leave, default: .quit) == .leave)
    }

    @Test func urlValues() {
        #expect(ExitPolicy.urlValue("hide") == .set(.hide))
        #expect(ExitPolicy.urlValue("Quit") == .set(.quit))
        #expect(ExitPolicy.urlValue("leave") == .set(.leave))
        #expect(ExitPolicy.urlValue("default") == .useDefault)
        #expect(ExitPolicy.urlValue("default")?.policy == nil)
        #expect(ExitPolicy.urlValue("close") == nil)
        #expect(ExitPolicy.urlValue(nil) == nil)
    }

    @Test func settingWritesBothKeysInAThrowawayDomain() {
        let throwaway = ThrowawayDefaults(Self.self)
        let defaults = throwaway.defaults
        defer { throwaway.remove() }
        let settings = AppSettings(defaults: defaults)
        #expect(settings.exitPolicy == .hide)
        defaults.set(false, forKey: "hideOtherApps")
        #expect(settings.exitPolicy == .leave)
        settings.exitPolicy = .quit
        #expect(defaults.string(forKey: "exitPolicy") == "quit")
        #expect(defaults.object(forKey: "hideOtherApps") as? Bool == true)
        settings.exitPolicy = .leave
        #expect(defaults.object(forKey: "hideOtherApps") as? Bool == false)
        #expect(settings.exitPolicy == .leave)
    }

    @Test func scenesDecodeWithAndWithoutAPolicy() throws {
        let old = try JSONDecoder().decode(SavedScene.self, from: Data(#"{"id":"\#(UUID().uuidString)","name":"Old","bundleIDs":[],"layouts":{}}"#.utf8))
        #expect(old.exitPolicy == nil)
        var s = SavedScene(name: "S", bundleIDs: [])
        s.exitPolicy = .quit
        let back = try JSONDecoder().decode(SavedScene.self, from: JSONEncoder().encode(s))
        #expect(back.exitPolicy == .quit)
    }

    // MARK: Finder windows of other scenes

    @Test func finderFoldersComeFromEveryLayoutNormalized() {
        var s = scene("A", apps: [finder], folders: ["/Users/me/Work/"])
        s.layouts["other"] = Layout(windows: [folderWindow(["/Users/me/Notes", "/tmp/x/"])], capturedAt: .now)
        #expect(FinderTidy.folders(of: s) == ["/Users/me/Work", "/Users/me/Notes", "/tmp/x"])
        let b = scene("B", apps: [finder], folders: ["/b"])
        #expect(FinderTidy.folders(ofScenesOtherThan: s.id, in: [s, b]) == ["/b"])
    }

    @Test func minimizesOtherScenesFoldersAndBringsBackThisScenes() {
        let windows: [FinderTidy.Window] = [
            .init(folders: ["/mine/"], isMinimized: true),            // 0: this scene's, minimized: back
            .init(folders: ["/mine"], isMinimized: false),            // 1: this scene's, open: leave
            .init(folders: ["/theirs"], isMinimized: false),          // 2: another scene's: minimize
            .init(folders: ["/theirs", "/mine"], isMinimized: false), // 3: shows one of mine: keep
            .init(folders: ["/nobody"], isMinimized: false),          // 4: no scene's: leave
            .init(folders: nil, isMinimized: false),                  // 5: unreadable: leave
            .init(folders: ["/theirs"], isMinimized: true),           // 6: already minimized
        ]
        let p = FinderTidy.plan(windows, sceneFolders: ["/mine"], otherFolders: ["/theirs", "/mine"])
        #expect(p.minimize == [2])
        #expect(p.unminimize == [0])
    }

    @Test func finderTidyOnlyWhenFinderStaysVisible() {
        let f: Set<String> = ["/a"]
        #expect(FinderTidy.shouldRun(policy: .hide, sceneApps: [finder], neverHide: [], sceneFolders: f, otherFolders: []))
        #expect(FinderTidy.shouldRun(policy: .quit, sceneApps: [finder], neverHide: [], sceneFolders: [], otherFolders: f))
        #expect(FinderTidy.shouldRun(policy: .hide, sceneApps: [], neverHide: [finder], sceneFolders: [], otherFolders: f))
        // Leave Alone: off.
        #expect(!FinderTidy.shouldRun(policy: .leave, sceneApps: [finder], neverHide: [], sceneFolders: f, otherFolders: f))
        // Finder isn't in the scene: it's hidden as an app instead.
        #expect(!FinderTidy.shouldRun(policy: .hide, sceneApps: ["x"], neverHide: [], sceneFolders: [], otherFolders: f))
        // No scene has Finder folders.
        #expect(!FinderTidy.shouldRun(policy: .hide, sceneApps: [finder], neverHide: [], sceneFolders: [], otherFolders: []))
    }
}

@Suite("Custom shortcuts")
@MainActor
struct CustomShortcutTests {
    let a = UUID(), b = UUID(), c = UUID()
    private let ctrlOpt: KeyCombo.Modifiers = [.control, .option]
    private func digit(_ n: Int) -> KeyCombo { KeyCombo(keyCode: ShortcutMap.digitKeyCodes[n - 1], modifiers: ctrlOpt) }

    /// A throwaway domain, never the app's own.
    private func withSettings(test: String = #function,
                              _ body: (AppSettings, UserDefaults) -> Void) {
        let throwaway = ThrowawayDefaults(Self.self, test)
        let defaults = throwaway.defaults
        defer { throwaway.remove() }
        body(AppSettings(defaults: defaults), defaults)
    }

    @Test func displayStrings() {
        #expect(digit(1).description == "⌃⌥1")
        #expect(ShortcutMap.defaultSwitcher.description == "⌃Tab")
        #expect(ShortcutMap.defaultSwitcher.withShift.description == "⌃⇧Tab")
        #expect(ShortcutMap.defaultPreviousScene.description == "⌃⌥Z")
        #expect(KeyCombo(keyCode: 0x60, modifiers: [.command, .shift, .control, .option]).description == "⌃⌥⇧⌘F5")
        #expect(KeyCombo(keyCode: 0x31, modifiers: .command).description == "⌘Space")
        #expect(KeyCombo(keyCode: 0x7F, modifiers: .command).description == "⌘Key 127")
    }

    @Test func encodingRoundTrips() {
        #expect(digit(1).encoded == "ctrl+opt+18")
        #expect(KeyCombo(encoded: "ctrl+opt+18") == digit(1))
        #expect(KeyCombo(encoded: "OPT+Ctrl+18") == digit(1))                 // any order, any case
        let all = KeyCombo(keyCode: 0x30, modifiers: [.control, .option, .shift, .command])
        #expect(all.encoded == "ctrl+opt+shift+cmd+48")
        #expect(KeyCombo(encoded: all.encoded) == all)
        #expect(KeyCombo(encoded: "96") == KeyCombo(keyCode: 0x60, modifiers: []))
        for bad in ["", "ctrl+", "ctrl+opt", "hyper+18", "ctrl+ctrl+18", "ctrl+x", "ctrl+999", "ctrl++18"] {
            #expect(KeyCombo(encoded: bad) == nil, "\(bad)")
        }
    }

    @Test func modifiersMatchCarbonAndEventFlags() {
        #expect(KeyCombo.Modifiers.control.rawValue == 0x1000)
        #expect(KeyCombo.Modifiers.option.rawValue == 0x0800)
        #expect(KeyCombo.Modifiers.shift.rawValue == 0x0200)
        #expect(KeyCombo.Modifiers.command.rawValue == 0x0100)
        #expect(KeyCombo.Modifiers(rawValue: 0xFFFF_FFFF) == .all)              // stray bits dropped
        let cg: CGEventFlags = [.maskControl, .maskAlternate, .maskAlphaShift]
        #expect(KeyCombo.Modifiers(cg) == [.control, .option])
        let ns: NSEvent.ModifierFlags = [.command, .shift, .capsLock]
        #expect(KeyCombo.Modifiers(ns) == [.command, .shift])
    }

    @Test func whatCanBeAShortcut() {
        #expect(digit(1).problem == nil)
        #expect(KeyCombo(keyCode: 0x00, modifiers: []).problem != nil)            // plain A
        #expect(KeyCombo(keyCode: 0x00, modifiers: .shift).problem != nil)        // ⇧A
        #expect(KeyCombo(keyCode: 0x60, modifiers: []).problem == nil)            // F5 alone is fine
        #expect(KeyCombo(keyCode: 0x3B, modifiers: .control).problem != nil)      // the ⌃ key itself
        #expect(ShortcutMap.defaultSwitcher.switcherProblem == nil)
        #expect(KeyCombo(keyCode: 0x30, modifiers: [.control, .shift]).switcherProblem != nil)
        #expect(KeyCombo(keyCode: 0x60, modifiers: []).switcherProblem != nil)    // nothing to hold
        #expect(KeyCombo(keyCode: 0x32, modifiers: .option).switcherProblem == nil) // ⌥`
    }

    @Test func recorderKeys() {
        #expect(RecorderInput.interpret(keyCode: 53, modifiers: [], forSwitcher: false) == .cancel)
        #expect(RecorderInput.interpret(keyCode: 51, modifiers: [], forSwitcher: false) == .clear)
        #expect(RecorderInput.interpret(keyCode: 117, modifiers: [], forSwitcher: false) == .clear)
        #expect(RecorderInput.interpret(keyCode: 53, modifiers: .command, forSwitcher: false)
                == .record(KeyCombo(keyCode: 53, modifiers: .command)))           // ⌘Esc is a shortcut
        #expect(RecorderInput.interpret(keyCode: 18, modifiers: ctrlOpt, forSwitcher: false) == .record(digit(1)))
        if case .rejected = RecorderInput.interpret(keyCode: 0, modifiers: [], forSwitcher: false) {} else {
            Issue.record("a plain letter should be rejected")
        }
        if case .rejected = RecorderInput.interpret(keyCode: 48, modifiers: [.control, .shift], forSwitcher: true) {} else {
            Issue.record("⇧ in the switcher should be rejected")
        }
    }

    @Test func defaultsAreTodaysKeys() {
        let r = ShortcutMap.resolve([:], sceneIDs: [a, b, c])
        #expect(r[.scene(a)] == digit(1))
        #expect(r[.scene(c)] == digit(3))
        #expect(r[.switcher] == ShortcutMap.defaultSwitcher)
        #expect(r[.previousScene] == ShortcutMap.defaultPreviousScene)
        // Only the first nine scenes get one.
        let many = (0..<11).map { _ in UUID() }
        let rm = ShortcutMap.resolve([:], sceneIDs: many)
        #expect(rm[.scene(many[8])] == digit(9))
        #expect(rm[.scene(many[9])] == nil)
        #expect(ShortcutMap.conflicts(rm).isEmpty)
    }

    @Test func recordedKeysStayWithTheirScene() {
        let f5 = KeyCombo(keyCode: 0x60, modifiers: .command)
        let overrides: ShortcutMap.Overrides = [.scene(b): f5]
        #expect(ShortcutMap.resolve(overrides, sceneIDs: [a, b, c])[.scene(b)] == f5)
        // b moves to the front: it keeps ⌘F5, and the others keep positional defaults.
        let moved = ShortcutMap.resolve(overrides, sceneIDs: [b, c, a])
        #expect(moved[.scene(b)] == f5)
        #expect(moved[.scene(c)] == digit(2))
        #expect(moved[.scene(a)] == digit(3))
    }

    @Test func aDefaultGivesWayToARecordedChoice() {
        // ⌃⌥1 recorded for the third scene: the first scene loses its default.
        let r = ShortcutMap.resolve([.scene(c): digit(1)], sceneIDs: [a, b, c])
        #expect(r[.scene(c)] == digit(1))
        #expect(r[.scene(a)] == nil)
        #expect(r[.scene(b)] == digit(2))
        #expect(ShortcutMap.conflicts(r).isEmpty)
        // ⌃⇧Tab recorded for the previous scene: the switcher's default would clash, so it goes.
        let r2 = ShortcutMap.resolve([.previousScene: ShortcutMap.defaultSwitcher.withShift], sceneIDs: [a])
        #expect(r2[.switcher] == nil)
    }

    @Test func clearedMeansNone() {
        let r = ShortcutMap.resolve([.scene(a): nil, .previousScene: nil], sceneIDs: [a, b])
        #expect(r[.scene(a)] == nil)
        #expect(r[.previousScene] == nil)
        #expect(r[.scene(b)] == digit(2))
    }

    @Test func conflictsBetweenRecordedChoices() {
        let z = ShortcutMap.defaultPreviousScene
        let r = ShortcutMap.resolve([.scene(a): z, .previousScene: z], sceneIDs: [a, b])
        let conflicts = ShortcutMap.conflicts(r)
        #expect(conflicts[.scene(a)] == [.previousScene])
        #expect(conflicts[.previousScene] == [.scene(a)])
        #expect(conflicts[.scene(b)] == nil)
        // The switcher's ⇧ combo counts too.
        let r2 = ShortcutMap.resolve([.scene(b): ShortcutMap.defaultSwitcher.withShift], sceneIDs: [a, b])
        #expect(ShortcutMap.conflicts(r2)[.switcher] == nil)                     // default gave way
        let r3 = ShortcutMap.resolve([.scene(b): ShortcutMap.defaultSwitcher.withShift,
                                      .switcher: ShortcutMap.defaultSwitcher], sceneIDs: [a, b])
        #expect(ShortcutMap.conflicts(r3)[.switcher] == [.scene(b)])
    }

    @Test func conflictWhileRecording() {
        let r = ShortcutMap.resolve([:], sceneIDs: [a, b])
        #expect(ShortcutMap.conflict(recording: digit(2), for: .scene(a), in: r, sceneIDs: [a, b]) == .scene(b))
        #expect(ShortcutMap.conflict(recording: digit(1), for: .scene(a), in: r, sceneIDs: [a, b]) == nil)  // its own
        #expect(ShortcutMap.conflict(recording: ShortcutMap.defaultSwitcher.withShift, for: .previousScene,
                                     in: r, sceneIDs: [a, b]) == .switcher)
        #expect(ShortcutMap.conflict(recording: digit(1), for: .switcher, in: r, sceneIDs: [a, b]) == .scene(a))
    }

    @Test func storedOverridesDecodeLeniently() {
        let stored = ["scene.\(a.uuidString)": "cmd+96", "previousScene": "", "switcher": "ctrl+shift+48",
                      "scene.nope": "ctrl+opt+18", "bogus": "ctrl+opt+18", "scene.\(b.uuidString)": "garbage"]
        let o = ShortcutMap.overrides(from: stored)
        #expect(o[.scene(a)] == .some(KeyCombo(keyCode: 96, modifiers: .command)))
        #expect(o[.previousScene] == .some(nil))
        #expect(o[.switcher] == nil)          // ⇧ isn't allowed in the switcher: default
        #expect(o[.scene(b)] == nil)          // unreadable: default
        #expect(o.count == 2)
        #expect(ShortcutMap.overrides(from: ShortcutMap.encode(o)) == o)
        #expect(ShortcutTarget(storageKey: ShortcutTarget.scene(c).storageKey) == .scene(c))
    }

    @Test func settingsReadAndWriteTheShortcutsKey() {
        withSettings { settings, defaults in
            #expect(settings.shortcutOverrides.isEmpty)
            #expect(settings.shortcuts(sceneIDs: [a])[.scene(a)] == digit(1))
            settings.setShortcut(KeyCombo(keyCode: 0x60, modifiers: .command), for: .scene(a))
            settings.setShortcut(nil, for: .previousScene)
            let stored = defaults.dictionary(forKey: "shortcuts") as? [String: String]
            #expect(stored == ["scene.\(a.uuidString)": "cmd+96", "previousScene": ""])
            #expect(settings.shortcuts(sceneIDs: [a])[.previousScene] == nil)
            // What `defaults write … shortcuts -dict switcher opt+48` leaves behind.
            defaults.set(["switcher": "opt+48"], forKey: "shortcuts")
            #expect(settings.shortcuts(sceneIDs: [a])[.switcher] == KeyCombo(keyCode: 48, modifiers: .option))
            settings.resetShortcuts()
            #expect(defaults.object(forKey: "shortcuts") == nil)
            #expect(settings.shortcuts(sceneIDs: [a])[.previousScene] == ShortcutMap.defaultPreviousScene)
        }
    }

    @Test func bindingsFollowTheResolvedKeys() {
        let opt = KeyCombo(keyCode: 0x32, modifiers: .option)                    // ⌥`
        let r = ShortcutMap.resolve([.switcher: opt, .scene(b): nil], sceneIDs: [a, b, c])
        let (bindings, skipped) = HotKeys.bindings(for: r, sceneIDs: [a, b, c])
        #expect(skipped.isEmpty)
        #expect(bindings.first { $0.action == .switcher(backwards: false) }?.modifiers == opt.modifiers.rawValue)
        #expect(bindings.first { $0.action == .switcher(backwards: true) }?.modifiers == opt.withShift.modifiers.rawValue)
        #expect(bindings.contains { $0.action == .scene(2) && $0.label == "⌃⌥3" })
        #expect(!bindings.contains { $0.action == .scene(1) })
        #expect(Set(bindings.map(\.id)).count == bindings.count)
        #expect(HotKeys.action(for: 2, in: bindings) == .scene(2))
    }

    @Test func clashingRecordedKeysRegisterOnlyTheFirst() {
        let z = ShortcutMap.defaultPreviousScene
        let r = ShortcutMap.resolve([.scene(a): z, .previousScene: z], sceneIDs: [a])
        let (bindings, skipped) = HotKeys.bindings(for: r, sceneIDs: [a])
        #expect(skipped == [.scene(a)])
        #expect(bindings.filter { $0.keyCode == z.keyCode && $0.modifiers == z.modifiers.rawValue }.map(\.action)
                == [.previousScene])
    }

    @Test func holdAndReleaseWithAnyModifiers() {
        var hold = SwitcherHold()
        #expect(hold.update(held: []) == nil)                                     // not open: nothing
        hold.open(holding: [.option, .command])
        #expect(hold.update(held: [.option, .command]) == nil)
        #expect(hold.update(held: [.option, .command, .shift]) == nil)            // ⇧ for stepping back
        #expect(hold.update(held: [.option]) == .commit)                          // ⌘ let go
        #expect(hold.phase == .idle)
        #expect(hold.update(held: []) == nil)                                     // only once

        hold.open(holding: .control)
        #expect(hold.escape() == .cancel)
        #expect(hold.escape() == nil)
        #expect(hold.update(held: []) == nil)

        // ⇧ in the modifiers is ignored (it picks the direction).
        hold.open(holding: [.control, .shift])
        #expect(hold.update(held: .control) == nil)
        #expect(hold.update(held: []) == .commit)
        #expect(!SwitcherHold.isHeld([.control], required: []))                   // nothing to hold
    }
}

/// Stands in for `hidutil`: keeps each keyboard's UserKeyMapping, answers `list`,
/// `--get` and `--set` as hidutil does, and records every command. Nothing real runs.
private final class FakeHIDUtil: HIDUtilRunning {
    struct Board { var keyboard: HyperKey.Keyboard; var mapping: [HyperKey.Mapping]? }
    var boards: [Board]
    private(set) var calls: [[String]] = []
    var sets: [[String]] { calls.filter { $0.contains("--set") } }

    init(_ boards: [Board]) { self.boards = boards }

    func mapping(_ id: String) -> [HyperKey.Mapping]? { boards.first { $0.keyboard.id == id }?.mapping }

    func run(_ arguments: [String]) -> (status: Int32, output: String) {
        calls.append(arguments)
        if arguments == HyperKey.listArguments {
            var out = "Services:\nVendorID ProductID LocationID UsagePage Usage RegistryID  Transport Class Product UserClass Built-In\n"
            for b in boards {
                let k = b.keyboard
                out += String(format: "0x%x 0x%x 0x%x 1 6 0x100000d38 USB Driver %@ (null) 0\n",
                              k.vendorID, k.productID, k.locationID, k.product)
            }
            return (0, out + "\nDevices:\n")
        }
        guard let i = boards.firstIndex(where: { arguments.contains($0.keyboard.matching) }) else {
            return (0, "RegistryID  Key                   Value\n")
        }
        if let last = arguments.last, arguments.dropLast().last == "--set" {
            let json = try! JSONSerialization.jsonObject(with: Data(last.utf8)) as! [String: [[String: UInt64]]]
            boards[i].mapping = json["UserKeyMapping"]!.map {
                HyperKey.Mapping(src: $0["HIDKeyboardModifierMappingSrc"]!, dst: $0["HIDKeyboardModifierMappingDst"]!)
            }
            return (0, "")
        }
        return (0, "RegistryID  Key                   Value\n100000d38   UserKeyMapping   " + Self.describe(boards[i].mapping) + "\n")
    }

    /// As hidutil prints the value: CF's description of the array.
    static func describe(_ mapping: [HyperKey.Mapping]?) -> String {
        guard let mapping else { return "(null)" }
        let entries = mapping.map {
            "        {\n        HIDKeyboardModifierMappingDst = \($0.dst);\n        HIDKeyboardModifierMappingSrc = \($0.src);\n    }"
        }
        return "(\n" + entries.joined(separator: ",\n") + "\n)"
    }
}

/// Records the modifier key events the controller would post, posting nothing.
@MainActor
private final class FakeModifierPoster: HyperModifierPosting {
    private(set) var posted: [[HyperKey.ModifierEvent]] = []
    func post(_ events: [HyperKey.ModifierEvent]) { posted.append(events) }
    /// Whether ⌃⌥⇧⌘ are down after everything posted: the last batch was a press.
    var holding: Bool { posted.last?.allSatisfy(\.down) ?? false }
}

/// Records what the controller tells the watchdog, and how many batches of modifier key
/// events had been posted by then, starting nothing.
@MainActor
private final class FakeModifierGuard: HyperModifierGuarding {
    private(set) var calls: [String] = []
    var postedSoFar: () -> Int = { 0 }
    func start() { calls.append("start") }
    func held(_ held: Bool) { calls.append("held(\(held)) after \(postedSoFar())") }
    func stop() { calls.append("stop") }
}

/// Stands in for the event tap: no test installs a real one.
@MainActor
private final class FakeHyperTap: HyperTapInstalling {
    var works = true
    private(set) var installed = false
    private(set) var installs = 0
    var onHeldChange: (@MainActor (Bool) -> Void)?
    var shortcut: (@MainActor (UInt32) -> HotKeyAction?)?
    var fire: (@MainActor (HotKeyAction) -> Void)?

    func install(onHeldChange: @escaping @MainActor (Bool) -> Void,
                 shortcut: @escaping @MainActor (UInt32) -> HotKeyAction?,
                 fire: @escaping @MainActor (HotKeyAction) -> Void) -> Bool {
        installs += 1
        guard works else { return false }
        installed = true
        self.onHeldChange = onHeldChange
        self.shortcut = shortcut
        self.fire = fire
        return true
    }

    func remove() { installed = false }

    /// What the real tap does for a key down while Hyper is held: look the key up, and
    /// fire Setpiece's own shortcut for it if there is one (`HyperKey.decide`).
    @discardableResult
    func pressWithHyper(_ keyCode: UInt32, autorepeat: Bool = false) -> HyperKey.TapDecision {
        let action = shortcut?(keyCode)
        let decision = HyperKey.decide(.keyDown, keyCode: Int64(keyCode), flags: [], held: true,
                                       ownShortcut: action != nil, autorepeat: autorepeat)
        if decision.fire, let action { fire?(action) }
        return decision
    }
}

@Suite("Caps Lock as Hyper")
@MainActor
struct HyperKeyTests {
    typealias Mapping = HyperKey.Mapping
    let builtIn = HyperKey.Keyboard(vendorID: 0, productID: 0, locationID: 0x6f, product: "Apple Internal Keyboard / Trackpad")
    let external = HyperKey.Keyboard(vendorID: 0x5ac, productID: 0x29c, locationID: 0x1100000, product: "Magic Keyboard")
    /// Like System Settings' Modifier Keys: ⌃ and ⌘ swapped.
    let userSwap = [Mapping(src: 0x7_0000_00E0, dst: 0x7_0000_00E3), Mapping(src: 0x7_0000_00E3, dst: 0x7_0000_00E0)]

    private func withController(test: String = #function, boards: [FakeHIDUtil.Board], enabled: Bool = true,
                                _ body: (HyperKeyController, AppSettings, FakeHIDUtil, FakeHyperTap) -> Void) {
        let throwaway = ThrowawayDefaults(Self.self, test)
        defer { throwaway.remove() }
        let settings = AppSettings(defaults: throwaway.defaults)
        let runner = FakeHIDUtil(boards)
        let tap = FakeHyperTap()
        body(HyperKeyController(settings: settings, runner: runner, tap: tap, enabled: enabled), settings, runner, tap)
    }

    private var applied: String { SettingsKey.capsLockHyperApplied.rawValue }

    @Test func entryIsCapsLockToF18() {
        #expect(HyperKey.ours == Mapping(src: 30064771129, dst: 30064771181))
        #expect(HyperKey.f18KeyCode == 79)
        #expect(HyperKey.hyperFlags == [.maskControl, .maskAlternate, .maskShift, .maskCommand])
    }

    @Test func keyboardsFromList() {
        let output = """
        Services:
        VendorID ProductID LocationID UsagePage Usage RegistryID  Transport Class                         Product                            UserClass Built-In
        0x0      0x0       0x6f       1         6     0x100000d38 FIFO      AppleHIDKeyboardEventDriverV2 Apple Internal Keyboard / Trackpad (null)    1
        0x5ac    0x29c     0x1100000  1         6     0x100000e01 USB       AppleHIDKeyboardEventDriverV2 Magic Keyboard                     (null)    0
        0x5ac    0x29c     0x1100000  12        1     0x100000e02 USB       IOHIDEventDriver              Magic Keyboard                     (null)    0

        Devices:
        VendorID ProductID LocationID UsagePage Usage RegistryID  Transport Class                      Product                            UserClass Built-In
        0x0      0x0       0x6f       1         6     0x100000d26 FIFO      AppleHIDTransportHIDDevice Apple Internal Keyboard / Trackpad (null)    1
        """
        #expect(HyperKey.keyboards(fromList: output) == [builtIn, external])   // consumer-keys service and Devices skipped
        #expect(HyperKey.keyboards(fromList: "") == [])
    }

    @Test func keyboardIDsAndMatching() {
        #expect(builtIn.id == "0-0-111")
        #expect(HyperKey.Keyboard(id: builtIn.id)?.matching == builtIn.matching)
        #expect(builtIn.matching == #"{"VendorID":0,"ProductID":0,"LocationID":111,"PrimaryUsagePage":1,"PrimaryUsage":6}"#)
        for bad in ["", "1-2", "a-b-c", "1-2-3-4"] { #expect(HyperKey.Keyboard(id: bad) == nil, "\(bad)") }
    }

    @Test func commands() {
        #expect(HyperKey.listArguments == ["list", "--matching", "keyboard"])
        #expect(HyperKey.getArguments(builtIn) == ["property", "--matching", builtIn.matching, "--get", "UserKeyMapping"])
        #expect(HyperKey.setArguments(builtIn, [HyperKey.ours])
                == ["property", "--matching", builtIn.matching, "--set",
                    #"{"UserKeyMapping":[{"HIDKeyboardModifierMappingSrc":30064771129,"HIDKeyboardModifierMappingDst":30064771181}]}"#])
        #expect(HyperKey.setValue([]) == #"{"UserKeyMapping":[]}"#)
    }

    @Test func readingTheMapping() {
        let header = "RegistryID  Key                   Value\n"
        #expect(HyperKey.mappings(fromGet: header + "100000d38   UserKeyMapping   (null)\n") == [])
        #expect(HyperKey.mappings(fromGet: header + "100000d38   UserKeyMapping   (\n)\n") == [])
        #expect(HyperKey.mappings(fromGet: header + "100000d38   UserKeyMapping   " + FakeHIDUtil.describe(userSwap)) == userSwap)
        // JSON-style and hex values read too.
        #expect(HyperKey.mappings(fromValue: #"[{"HIDKeyboardModifierMappingSrc":0x700000039,"HIDKeyboardModifierMappingDst":30064771181}]"#)
                == [HyperKey.ours])
        // Can't be sure: leave the keyboard alone.
        #expect(HyperKey.mappings(fromGet: header) == nil)                                          // no service
        #expect(HyperKey.mappings(fromGet: "") == nil)
        #expect(HyperKey.mappings(fromValue: "something else") == nil)
        #expect(HyperKey.mappings(fromValue: "(\n { HIDKeyboardModifierMappingSrc = 1; }\n)") == nil)  // no Dst
        #expect(HyperKey.mappings(fromValue: "(\n surprise,\n)") == nil)
        let two = header + "100000d38   UserKeyMapping   (null)\n100000d39   UserKeyMapping   " + FakeHIDUtil.describe(userSwap)
        #expect(HyperKey.mappings(fromGet: two) == nil)                                             // services disagree
        let same = header + "100000d38   UserKeyMapping   (null)\n100000d39   UserKeyMapping   (null)\n"
        #expect(HyperKey.mappings(fromGet: same) == [])
    }

    @Test func addingKeepsEveryOtherEntry() {
        #expect(HyperKey.adding(to: []) == .set([HyperKey.ours]))
        #expect(HyperKey.adding(to: userSwap) == .set(userSwap + [HyperKey.ours]))
        #expect(HyperKey.adding(to: userSwap + [HyperKey.ours]) == .alreadyThere)
        // Caps Lock already remapped (to Escape): not touched.
        let capsToEscape = Mapping(src: HyperKey.capsLock, dst: 0x7_0000_0029)
        #expect(HyperKey.adding(to: userSwap + [capsToEscape]) == .capsLockTaken(dst: 0x7_0000_0029))
        // Caps Lock → Caps Lock does nothing, so ours takes its place.
        let identity = Mapping(src: HyperKey.capsLock, dst: HyperKey.capsLock)
        #expect(HyperKey.adding(to: [identity] + userSwap) == .set(userSwap + [HyperKey.ours]))
        // F18 already in use.
        #expect(HyperKey.adding(to: [Mapping(src: 0x7_0000_0029, dst: HyperKey.f18)]) == .f18Taken)
        #expect(HyperKey.adding(to: [Mapping(src: HyperKey.f18, dst: 0x7_0000_0029)]) == .f18Taken)
    }

    @Test func removingTakesOnlyOurs() {
        #expect(HyperKey.removing(from: userSwap + [HyperKey.ours]) == userSwap)
        #expect(HyperKey.removing(from: [HyperKey.ours]) == [])
        #expect(HyperKey.removing(from: userSwap) == nil)                                           // nothing to do
        let capsToEscape = Mapping(src: HyperKey.capsLock, dst: 0x7_0000_0029)
        #expect(HyperKey.removing(from: [capsToEscape]) == nil)
    }

    @Test func takenReasonsNameTheKey() {
        let reason = HyperKey.takenReason(.capsLockTaken(dst: 0x7_0000_0029), keyboard: builtIn)
        #expect(reason?.contains("Caps Lock is already set to Escape on Apple Internal Keyboard / Trackpad") == true)
        #expect(HyperKey.takenReason(.f18Taken, keyboard: external)?.contains("F18") == true)
        #expect(HyperKey.takenReason(.alreadyThere, keyboard: builtIn) == nil)
        #expect(HyperKey.keyName(0x7_0000_00E0) == "Control")
        #expect(HyperKey.keyName(0x7_0000_0004) == "key 0x700000004")
    }

    // Live check Y3: other apps' system-wide hotkeys didn't get Hyper either. Holding
    // Caps Lock now presses ⌃⌥⇧⌘ for real, and every way out lets them go.

    private func withPoster(test: String = #function, enabled: Bool = true,
                            _ body: (HyperKeyController, FakeHyperTap, FakeModifierPoster) -> Void) {
        let throwaway = ThrowawayDefaults(Self.self, test)
        defer { throwaway.remove() }
        let tap = FakeHyperTap(), poster = FakeModifierPoster()
        let controller = HyperKeyController(settings: AppSettings(defaults: throwaway.defaults),
                                            runner: FakeHIDUtil([.init(keyboard: builtIn, mapping: nil)]),
                                            tap: tap, enabled: enabled, modifiers: poster)
        body(controller, tap, poster)
    }

    @Test func capsLockPressesAndLetsGoOfTheRealModifiers() {
        let down = HyperKey.modifierEvents(down: true)
        // ⌃ ⌥ ⇧ ⌘ in that order (kVK_Control, Option, Shift, Command), each adding its flag.
        #expect(down.map(\.keyCode) == [59, 58, 56, 55] && down.allSatisfy(\.down))
        #expect(down.map(\.flags) == [[.maskControl], [.maskControl, .maskAlternate],
                                      [.maskControl, .maskAlternate, .maskShift], HyperKey.hyperFlags])
        // Let go in reverse, the last leaving no modifier down.
        let up = HyperKey.modifierEvents(down: false)
        #expect(up.map(\.keyCode) == [55, 56, 58, 59] && !up.contains(where: \.down))
        #expect(up.map(\.flags) == [[.maskControl, .maskAlternate, .maskShift], [.maskControl, .maskAlternate],
                                    [.maskControl], []])
    }

    @Test func holdingCapsLockHoldsTheModifiersOnce() {
        withPoster { controller, tap, poster in
            controller.setEnabled(true)
            #expect(poster.posted.isEmpty)      // nothing until Caps Lock goes down
            tap.onHeldChange?(true)
            #expect(poster.posted == [HyperKey.modifierEvents(down: true)] && controller.isHeld)
            tap.onHeldChange?(true)             // F18's key repeat: not pressed again
            #expect(poster.posted.count == 1)
            tap.onHeldChange?(false)
            #expect(poster.posted == [HyperKey.modifierEvents(down: true), HyperKey.modifierEvents(down: false)])
            #expect(!poster.holding && !controller.isHeld)
        }
    }

    @Test func turningOffOrQuittingWithCapsLockDownLetsGo() {
        withPoster { controller, tap, poster in
            controller.setEnabled(true)
            tap.onHeldChange?(true)
            controller.setEnabled(false)
            #expect(!poster.holding && poster.posted.last == HyperKey.modifierEvents(down: false))
        }
        withPoster { controller, tap, poster in
            controller.setEnabled(true)
            tap.onHeldChange?(true)
            controller.stop()
            #expect(!poster.holding && poster.posted.count == 2)
        }
        // Not held: turning off posts nothing, there's nothing to let go of.
        withPoster { controller, _, poster in
            controller.setEnabled(true)
            controller.setEnabled(false)
            #expect(poster.posted.isEmpty)
        }
    }

    @Test func theTestHostNeverPressesModifiers() {
        withPoster(enabled: false) { controller, tap, poster in
            controller.setEnabled(true)
            #expect(!tap.installed && tap.onHeldChange == nil && poster.posted.isEmpty)
        }
    }

    // Codex review: if Setpiece crashed or was killed with Caps Lock held, ⌃⌥⇧⌘
    // stayed down everywhere, even after a relaunch. A watchdog process now lets go when
    // Setpiece goes, and a launch lets go of what a run that left no watchdog held.

    private var heldKey: String { SettingsKey.capsLockHyperHeld.rawValue }

    private func withGuard(test: String = #function, enabled: Bool = true,
                           _ body: (HyperKeyController, FakeHyperTap, FakeModifierPoster, FakeModifierGuard,
                                    UserDefaults) -> Void) {
        let throwaway = ThrowawayDefaults(Self.self, test)
        defer { throwaway.remove() }
        let tap = FakeHyperTap(), poster = FakeModifierPoster(), guardian = FakeModifierGuard()
        guardian.postedSoFar = { poster.posted.count }
        let controller = HyperKeyController(settings: AppSettings(defaults: throwaway.defaults),
                                            runner: FakeHIDUtil([.init(keyboard: builtIn, mapping: nil)]),
                                            tap: tap, enabled: enabled, modifiers: poster, guardian: guardian)
        body(controller, tap, poster, guardian, throwaway.defaults)
    }

    @Test func theWatchdogTracksHeldFromItsBytes() {
        let bytes = { (s: String) in Array(s.utf8) }
        #expect(HyperWatchdog.byte(held: true) == UInt8(ascii: "1") && HyperWatchdog.byte(held: false) == UInt8(ascii: "0"))
        #expect(HyperWatchdog.held(after: bytes("1"), from: false))
        #expect(!HyperWatchdog.held(after: bytes("10"), from: false))
        #expect(HyperWatchdog.held(after: bytes("1010101"), from: false))
        #expect(!HyperWatchdog.held(after: bytes(""), from: false) && HyperWatchdog.held(after: bytes(""), from: true))
        // Anything else changes nothing.
        #expect(HyperWatchdog.held(after: bytes("1x\n"), from: false))
    }

    @Test func theWatchdogLetsGoOnlyIfThePipeClosesWhileHeld() {
        func watch(after sent: String) -> [[HyperKey.ModifierEvent]] {
            var fds: [Int32] = [-1, -1]
            #expect(pipe(&fds) == 0)
            defer { close(fds[0]) }
            for byte in sent.utf8 { var b = byte; #expect(write(fds[1], &b, 1) == 1) }
            close(fds[1])           // what the kernel does when Setpiece dies, however it dies
            let poster = FakeModifierPoster()
            let letGo = HyperWatchdog.watch(fds[0], poster: poster)
            #expect(letGo == !poster.posted.isEmpty)
            return poster.posted
        }
        #expect(watch(after: "1") == [HyperKey.modifierEvents(down: false)])
        #expect(watch(after: "101") == [HyperKey.modifierEvents(down: false)])
        #expect(watch(after: "10").isEmpty)     // let go already: nothing to do
        #expect(watch(after: "").isEmpty)       // never held
    }

    @Test func theWatchdogHearsOfAPressBeforeItAndOfAReleaseAfterIt() {
        withGuard { controller, tap, poster, guardian, defaults in
            controller.setEnabled(true)
            #expect(guardian.calls == ["start"])        // ready before Caps Lock can go down
            tap.onHeldChange?(true)
            // Told before anything was posted, and recorded for the next launch.
            #expect(guardian.calls == ["start", "held(true) after 0"] && poster.holding)
            #expect(defaults.bool(forKey: heldKey))
            tap.onHeldChange?(true)                     // F18's repeat: nothing new
            #expect(guardian.calls.count == 2)
            tap.onHeldChange?(false)
            // Told after both batches were posted; the record is gone.
            #expect(guardian.calls == ["start", "held(true) after 0", "held(false) after 2"])
            #expect(defaults.object(forKey: heldKey) == nil && !poster.holding)
            controller.setEnabled(false)
            #expect(guardian.calls.last == "stop")
        }
    }

    @Test func quittingWithCapsLockDownLetsGoThenStopsTheWatchdog() {
        withGuard { controller, tap, poster, guardian, defaults in
            controller.setEnabled(true)
            tap.onHeldChange?(true)
            controller.stop()
            #expect(guardian.calls == ["start", "held(true) after 0", "held(false) after 2", "stop"])
            #expect(!poster.holding && defaults.object(forKey: heldKey) == nil)
        }
    }

    @Test func aLaunchLetsGoOfModifiersTheLastRunLeftHeld() {
        // The last run and its watchdog both died holding ⌃⌥⇧⌘ (say `killall -9`).
        withGuard { controller, _, poster, _, defaults in
            defaults.set(true, forKey: heldKey)
            controller.start()
            #expect(poster.posted == [HyperKey.modifierEvents(down: false)])
            #expect(defaults.object(forKey: heldKey) == nil)
        }
        // Nothing left held: nothing posted at launch.
        withGuard { controller, _, poster, _, _ in
            controller.start()
            #expect(poster.posted.isEmpty)
        }
        // The test host posts nothing, even with the record there.
        withGuard(enabled: false) { controller, _, poster, guardian, defaults in
            defaults.set(true, forKey: heldKey)
            controller.start()
            controller.setEnabled(true)
            #expect(poster.posted.isEmpty && guardian.calls.isEmpty && defaults.bool(forKey: heldKey))
        }
    }

    @Test func aBlockedHyperKeyLeavesNoWatchdog() {
        withGuard { controller, tap, _, guardian, _ in
            tap.works = false                           // no Accessibility: never started
            controller.setEnabled(true)
            #expect(guardian.calls.isEmpty)
            controller.setEnabled(false)
            #expect(guardian.calls.isEmpty || guardian.calls == ["stop"])
        }
    }

    /// The real thing: Setpiece's own executable started as the watchdog (through
    /// `main.swift`), told nothing's held, exits once its pipe closes. Nothing is posted.
    @Test func theRealWatchdogExitsWhenItsPipeCloses() async throws {
        let watchdog = HyperWatchdogProcess()
        watchdog.start()
        let pid = watchdog.childPID
        try #require(pid > 0)
        #expect(kill(pid, 0) == 0)                      // it's running, waiting
        watchdog.held(false)
        watchdog.stop()
        // Gone (and reaped) soon after: it never started the app.
        var gone = false
        for _ in 0..<100 where !gone {
            try await Task.sleep(for: .milliseconds(50))
            gone = kill(pid, 0) != 0
        }
        #expect(gone)
    }

    @Test func ownShortcutsStillFireOnceWithRealModifiers() {
        withPoster { controller, tap, poster in
            var performed: [HotKeyAction] = []
            controller.shortcutAction = { $0 == 40 ? .scene(0) : nil }
            controller.performShortcut = { performed.append($0) }
            controller.setEnabled(true)
            tap.onHeldChange?(true)
            // With ⌃⌥⇧⌘ really down, Carbon would match ⌃⌥⇧⌘K too: the tap swallows K, so only it fires.
            #expect(poster.holding)
            #expect(tap.pressWithHyper(40).swallow && performed == [.scene(0)])
        }
    }

    // Live check Y2: Caps Lock+K didn't switch scenes, because Carbon's hotkeys don't
    // see the ⌃⌥⇧⌘ the tap adds. Setpiece's own Hyper shortcuts now fire from the tap.
    @Test func ownHyperShortcutsFireFromTheTap() {
        let k = Int64(40)   // kVK_ANSI_K
        // Down: swallowed (Carbon can't fire it again) and fired.
        #expect(HyperKey.decide(.keyDown, keyCode: k, flags: [], held: true, ownShortcut: true)
                == .init(swallow: true, flags: nil, held: true, fire: true))
        // Its repeats: swallowed, not fired again. Up: swallowed too.
        #expect(HyperKey.decide(.keyDown, keyCode: k, flags: [], held: true, ownShortcut: true, autorepeat: true)
                == .init(swallow: true, flags: nil, held: true, fire: false))
        #expect(HyperKey.decide(.keyUp, keyCode: k, flags: [], held: true, ownShortcut: true)
                == .init(swallow: true, flags: nil, held: true, fire: false))
        // Not Setpiece's: passes with ⌃⌥⇧⌘, for other apps. Without Hyper: untouched.
        #expect(HyperKey.decide(.keyDown, keyCode: k, flags: [], held: true, ownShortcut: false)
                == .init(swallow: false, flags: HyperKey.hyperFlags, held: true, fire: false))
        #expect(HyperKey.decide(.keyDown, keyCode: k, flags: [], held: false, ownShortcut: true)
                == .init(swallow: false, flags: nil, held: false, fire: false))
        // F18 itself still holds and lets go of Hyper.
        #expect(HyperKey.decide(.keyUp, keyCode: 79, flags: [], held: true, ownShortcut: true)
                == .init(swallow: true, flags: nil, held: false))
    }

    @Test func aRecordedHyperComboIsFoundByItsKey() {
        // The recorder stores Caps Lock+K as ⌃⌥⇧⌘K (the tap's flags), in Carbon bits.
        let recorded = KeyCombo(keyCode: 40, modifiers: KeyCombo.Modifiers(HyperKey.hyperFlags))
        #expect(recorded.modifiers.rawValue == HyperKey.hyperCarbonModifiers)
        let id = UUID()
        let bindings = HotKeys.bindings(for: [.scene(id): recorded], sceneIDs: [id]).bindings
        #expect(HotKeys.action(keyCode: 40, modifiers: HyperKey.hyperCarbonModifiers, in: bindings) == .scene(0))
        // Another key, or K with other modifiers, isn't it.
        #expect(HotKeys.action(keyCode: 41, modifiers: HyperKey.hyperCarbonModifiers, in: bindings) == nil)
        #expect(HotKeys.action(keyCode: 40, modifiers: KeyCombo.Modifiers(CGEventFlags.maskControl).rawValue,
                               in: bindings) == nil)
    }

    @Test func capsLockPlusKSwitchesToItsScene() {
        withController(boards: [.init(keyboard: builtIn, mapping: nil)]) { controller, _, _, tap in
            var performed: [HotKeyAction] = []
            controller.shortcutAction = { $0 == 40 ? .scene(0) : nil }
            controller.performShortcut = { performed.append($0) }
            controller.setEnabled(true)
            #expect(tap.installed)
            // Caps Lock+K: Setpiece's shortcut runs, once, and the key goes no further.
            #expect(tap.pressWithHyper(40).swallow)
            #expect(performed == [.scene(0)])
            tap.pressWithHyper(40, autorepeat: true)
            #expect(performed == [.scene(0)])
            // Caps Lock+J (not Setpiece's): nothing runs; the key goes on with ⌃⌥⇧⌘.
            let other = tap.pressWithHyper(38)
            #expect(!other.swallow && other.flags == HyperKey.hyperFlags)
            #expect(performed == [.scene(0)])
        }
    }

    @Test func f18BecomesHyper() {
        let k = Int64(40)   // kVK_ANSI_K
        let hyper = HyperKey.hyperFlags
        // F18 down: swallowed, Hyper held (and its key repeats swallowed too).
        #expect(HyperKey.decide(.keyDown, keyCode: 79, flags: [], held: false) == .init(swallow: true, flags: nil, held: true))
        #expect(HyperKey.decide(.keyDown, keyCode: 79, flags: [], held: true) == .init(swallow: true, flags: nil, held: true))
        // A key while it's held gets ⌃⌥⇧⌘, keeping its other flags.
        #expect(HyperKey.decide(.keyDown, keyCode: k, flags: [], held: true) == .init(swallow: false, flags: hyper, held: true))
        #expect(HyperKey.decide(.keyUp, keyCode: k, flags: .maskSecondaryFn, held: true)
                == .init(swallow: false, flags: hyper.union(.maskSecondaryFn), held: true))
        // F18 up: swallowed, let go.
        #expect(HyperKey.decide(.keyUp, keyCode: 79, flags: [], held: true) == .init(swallow: true, flags: nil, held: false))
        // Not held: untouched.
        #expect(HyperKey.decide(.keyDown, keyCode: k, flags: .maskCommand, held: false) == .init(swallow: false, flags: nil, held: false))
        #expect(HyperKey.decide(.other, keyCode: 79, flags: [], held: true) == .init(swallow: false, flags: nil, held: true))
    }

    @Test func recordingAHyperCombo() {
        // With the tap on, Caps Lock + K arrives as ⌃⌥⇧⌘K.
        let k = UInt32(40)
        let mods = KeyCombo.Modifiers(HyperKey.hyperFlags)
        #expect(mods == .all)
        let combo = KeyCombo(keyCode: k, modifiers: mods)
        #expect(RecorderInput.interpret(keyCode: k, modifiers: mods, forSwitcher: false) == .record(combo))
        #expect(combo.description == "⌃⌥⇧⌘K")
        #expect(KeyCombo(encoded: combo.encoded) == combo)
        #expect(ShortcutMap.overrides(from: ["previousScene": combo.encoded]) == [.previousScene: .some(combo)])
        // The switcher steps back with ⇧, so not Hyper.
        guard case .rejected(let reason) = RecorderInput.interpret(keyCode: k, modifiers: mods, forSwitcher: true) else {
            Issue.record("Hyper switcher accepted"); return
        }
        #expect(reason.contains("Hyper"))
    }

    @Test func neverRunsInTheTestHost() {
        #expect(!HyperKeyController.mayRun(environment: ["XCTestConfigurationFilePath": "/x"]))
        #expect(HyperKeyController.mayRun(environment: [:]))
        // Not enabled: the setting is kept, but nothing runs and no tap is made.
        withController(boards: [.init(keyboard: builtIn, mapping: nil)], enabled: false) { controller, settings, runner, tap in
            controller.start()
            controller.setEnabled(true)
            #expect(settings.capsLockHyper)
            controller.accessChanged()
            controller.stop()
            #expect(runner.calls.isEmpty)
            #expect(tap.installs == 0)
            #expect(controller.state == .off)
        }
    }

    @Test func offByDefaultDoesNothing() {
        withController(boards: [.init(keyboard: builtIn, mapping: nil)]) { controller, settings, runner, tap in
            #expect(!settings.capsLockHyper)
            controller.start()
            #expect(runner.calls.isEmpty)
            #expect(tap.installs == 0)
            #expect(controller.state == .off)
        }
    }

    @Test func turningOnAndOffKeepsTheUsersMappings() {
        withController(boards: [.init(keyboard: builtIn, mapping: userSwap), .init(keyboard: external, mapping: nil)]) {
            controller, settings, runner, tap in
            controller.setEnabled(true)
            #expect(settings.capsLockHyper)
            #expect(controller.state == .on)
            #expect(tap.installed)
            #expect(runner.mapping(builtIn.id) == userSwap + [HyperKey.ours])
            #expect(runner.mapping(external.id) == [HyperKey.ours])
            #expect(settings.defaults.stringArray(forKey: applied) == [builtIn.id, external.id].sorted())
            #expect(runner.calls.first == HyperKey.listArguments)
            #expect(runner.sets == [HyperKey.setArguments(builtIn, userSwap + [HyperKey.ours]),
                                    HyperKey.setArguments(external, [HyperKey.ours])])

            // The recorder sees Hyper held through the tap.
            tap.onHeldChange?(true)
            #expect(controller.isHeld)

            controller.setEnabled(false)
            #expect(!settings.capsLockHyper)
            #expect(controller.state == .off)
            #expect(!tap.installed)
            #expect(!controller.isHeld)
            #expect(runner.mapping(builtIn.id) == userSwap)
            #expect(runner.mapping(external.id) == [])
            #expect(settings.defaults.object(forKey: applied) == nil)
        }
    }

    @Test func quittingRemovesIt() {
        withController(boards: [.init(keyboard: builtIn, mapping: userSwap)]) { controller, settings, runner, tap in
            settings.capsLockHyper = true
            controller.start()
            #expect(runner.mapping(builtIn.id) == userSwap + [HyperKey.ours])
            controller.stop()
            #expect(runner.mapping(builtIn.id) == userSwap)
            #expect(!tap.installed)
            #expect(settings.capsLockHyper)                                   // still on for next launch
            #expect(settings.defaults.object(forKey: applied) == nil)
        }
    }

    @Test func leftoverFromACrashIsRemovedAtLaunch() {
        // The last run crashed with the entry on, and the setting is now off.
        withController(boards: [.init(keyboard: builtIn, mapping: userSwap + [HyperKey.ours])]) {
            controller, settings, runner, tap in
            settings.defaults.set([builtIn.id], forKey: applied)
            controller.start()
            #expect(runner.mapping(builtIn.id) == userSwap)
            #expect(settings.defaults.object(forKey: applied) == nil)
            #expect(tap.installs == 0)
            #expect(!runner.calls.contains(HyperKey.listArguments))
        }
    }

    @Test func leftoverIsRemovedThenReappliedWhenStillOn() {
        withController(boards: [.init(keyboard: builtIn, mapping: [HyperKey.ours] + userSwap)]) {
            controller, settings, runner, tap in
            settings.defaults.set([builtIn.id], forKey: applied)
            settings.capsLockHyper = true
            controller.start()
            #expect(runner.sets == [HyperKey.setArguments(builtIn, userSwap),
                                    HyperKey.setArguments(builtIn, userSwap + [HyperKey.ours])])
            #expect(runner.mapping(builtIn.id) == userSwap + [HyperKey.ours])
            #expect(controller.state == .on)
            #expect(tap.installed)
        }
    }

    @Test func capsLockAlreadyRemappedIsLeftAlone() {
        let capsToEscape = Mapping(src: HyperKey.capsLock, dst: 0x7_0000_0029)
        withController(boards: [.init(keyboard: external, mapping: nil), .init(keyboard: builtIn, mapping: [capsToEscape])]) {
            controller, settings, runner, tap in
            controller.setEnabled(true)
            #expect(runner.sets.isEmpty)
            #expect(runner.mapping(builtIn.id) == [capsToEscape])
            #expect(runner.mapping(external.id) == nil)
            #expect(!settings.capsLockHyper)
            #expect(!tap.installed)
            guard case .blocked(let reason) = controller.state else { Issue.record("not blocked"); return }
            #expect(reason.contains("Escape"))
            #expect(settings.defaults.object(forKey: applied) == nil)
        }
    }

    @Test func noTapMeansCapsLockStaysNormal() {
        withController(boards: [.init(keyboard: builtIn, mapping: nil)]) { controller, settings, runner, tap in
            tap.works = false
            controller.setEnabled(true)
            #expect(runner.sets.isEmpty)
            #expect(runner.mapping(builtIn.id) == nil)
            #expect(controller.state == .blocked(HyperKeyController.needsAccessMessage))
            #expect(settings.capsLockHyper)                                   // applied once access is given
            tap.works = true
            controller.accessChanged()
            #expect(controller.state == .on)
            #expect(runner.mapping(builtIn.id) == [HyperKey.ours])
        }
    }

    @Test func anIdenticalEntryAlreadyThereIsntOursToRemove() {
        withController(boards: [.init(keyboard: builtIn, mapping: [HyperKey.ours])]) { controller, settings, runner, _ in
            controller.setEnabled(true)
            #expect(controller.state == .on)
            #expect(runner.sets.isEmpty)
            controller.setEnabled(false)
            #expect(runner.mapping(builtIn.id) == [HyperKey.ours])
        }
    }
}

@Suite("Layout editor and mini-map")
struct LayoutEditorTests {
    /// A 1440×900 laptop under a 25 pt menu bar, and a 1920×1080 display to its right, 180 pt higher.
    private let main = Display(id: "MAIN", bounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
                               visibleFrame: CGRect(x: 0, y: 25, width: 1440, height: 875))
    private let side = Display(id: "SIDE", bounds: CGRect(x: 1440, y: -180, width: 1920, height: 1080),
                               visibleFrame: CGRect(x: 1440, y: -180, width: 1920, height: 1080))
    private var visible: CGRect { main.visibleFrame }

    private func close(_ a: CGRect, _ b: CGRect, _ tolerance: CGFloat = 0.01) -> Bool {
        abs(a.minX - b.minX) < tolerance && abs(a.minY - b.minY) < tolerance
            && abs(a.width - b.width) < tolerance && abs(a.height - b.height) < tolerance
    }

    private func window(_ id: String, on display: String, _ frame: CGRect, title: String = "") -> WindowSnapshot {
        WindowSnapshot(bundleID: id, title: title, documentURL: nil, displayID: display,
                       normalizedFrame: frame, appIndex: 0)
    }

    // MARK: Map geometry

    @Test func oneDisplayFillsTheMapToScaleAndCentred() {
        let map = MiniMapLayout(displays: [main], size: CGSize(width: 400, height: 300), padding: 8)
        // Width limits: 384 / 1440.
        #expect(abs(map.scale - 384.0 / 1440) < 1e-9)
        #expect(close(map.toMap(main.bounds), CGRect(x: 8, y: 30, width: 384, height: 240)))
        let r = CGRect(x: 100, y: 25, width: 720, height: 875)
        #expect(close(map.toDisplay(map.toMap(r)), r))
        #expect(abs(map.toDisplay(CGFloat(6)) - 6 / map.scale) < 1e-9)
        #expect(map.toDisplay(CGSize(width: 32, height: 16)) == CGSize(width: 32 / map.scale, height: 16 / map.scale))
    }

    @Test func severalDisplaysKeepTheirArrangement() {
        let size = CGSize(width: 680, height: 300)
        let map = MiniMapLayout(displays: [main, side], size: size, padding: 8)
        // The union is 3360 × 1080 from (0, −180): width limits.
        #expect(map.world == CGRect(x: 0, y: -180, width: 3360, height: 1080))
        #expect(abs(map.scale - 664.0 / 3360) < 1e-9)
        let m = map.toMap(main.bounds), s = map.toMap(side.bounds)
        #expect(abs(m.maxX - s.minX) < 1e-9)                       // side by side, touching
        #expect(abs(s.minY - (m.minY - 180 * map.scale)) < 1e-9)   // the side display sits higher
        #expect(abs(s.width / m.width - 1920.0 / 1440) < 1e-9)     // to scale
        let inset = CGRect(origin: .zero, size: size).insetBy(dx: 7.99, dy: 7.99)
        #expect(inset.contains(m) && inset.contains(s))
        // Centred: equal margins above and below.
        #expect(abs(m.minX - 8) < 1e-9 && abs((size.height - m.maxY) - s.minY) < 1e-9)
    }

    @Test func noDisplaysIsAnEmptyMap() {
        let map = MiniMapLayout(displays: [], size: CGSize(width: 400, height: 300))
        #expect(map.isEmpty && map.toDisplay(CGSize(width: 10, height: 10)) == .zero)
        #expect(MiniMapLayout(displays: [main], size: CGSize(width: 10, height: 10), padding: 8).isEmpty)
    }

    // MARK: What the map shows

    @Test func savedWindowsAtTheirFramesOnTheirDisplay() {
        let windows = [window("a", on: "MAIN", CGRect(x: 0, y: 0, width: 0.5, height: 1), title: "Doc"),
                       window("b", on: "SIDE", CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)),
                       window("c", on: "GONE", CGRect(x: 0, y: 0, width: 1, height: 1))]
        let tiles = MiniMapContent.savedTiles(windows, displays: [main, side])
        #expect(tiles.map(\.id) == [0, 1, 2])
        #expect(tiles[0].frame == CGRect(x: 0, y: 25, width: 720, height: 875) && tiles[0].title == "Doc")
        #expect(tiles[1].frame == CGRect(x: 2400, y: 360, width: 960, height: 540) && tiles[1].displayID == "SIDE")
        // A display that isn't attached: on the first one, as restore does.
        #expect(tiles[2].displayID == "MAIN" && tiles[2].frame == visible)
        #expect(tiles.allSatisfy { $0.slot == nil })
    }

    @Test func arrangementSlotsFilledLikeARestore() {
        let windows = [window("a", on: "MAIN", CGRect(x: 0.5, y: 0, width: 0.5, height: 1)),
                       window("b", on: "MAIN", CGRect(x: 0, y: 0, width: 0.5, height: 1)),
                       window("c", on: "SIDE", CGRect(x: 0.2, y: 0.2, width: 0.3, height: 0.3))]
        let columns = Arrangement(style: .columns)
        let tiles = MiniMapContent.tiles(windows, frontmost: "a", displays: [main, side], arrangement: { _ in columns })
        // Left to right: b then a; columns doesn't promote the front app.
        let onMain = tiles.filter { $0.displayID == "MAIN" }.sorted { ($0.slot ?? 0) < ($1.slot ?? 0) }
        #expect(onMain.map(\.bundleID) == ["b", "a"])
        #expect(onMain.map(\.frame) == [CGRect(x: 8, y: 33, width: 708, height: 859), CGRect(x: 724, y: 33, width: 708, height: 859)])
        #expect(tiles.first { $0.bundleID == "c" }?.frame == CGRect(x: 1448, y: -172, width: 1904, height: 1064))
        // Main & stack: the front app's window takes the main slot.
        let ms = MiniMapContent.tiles(windows, frontmost: "a", displays: [main, side],
                                      arrangement: { _ in Arrangement(style: .mainStack) })
        #expect(ms.first { $0.slot == 1 && $0.displayID == "MAIN" }?.bundleID == "a")
        // A display without an arrangement keeps saved frames.
        let mixed = MiniMapContent.tiles(windows, frontmost: nil, displays: [main, side],
                                         arrangement: { $0 == "MAIN" ? columns : nil })
        let c = mixed.first { $0.bundleID == "c" }
        #expect(c?.slot == nil && c?.frame == CGRect(x: 0.2, y: 0.2, width: 0.3, height: 0.3).denormalized(in: side.visibleFrame))
        #expect(mixed.count == 3)
    }

    // MARK: Dragging and resizing

    @Test func snappingPicksTheNearestGuideWithinTheThreshold() {
        let (gx, gy) = FrameEditor.guides(visible)
        #expect(gx == [0, 720, 1440] && gy == [25, 462.5, 900])
        #expect(FrameEditor.snap(715, to: gx, threshold: 12) == 720)
        #expect(FrameEditor.snap(700, to: gx, threshold: 12) == nil)
        #expect(FrameEditor.snap(720, to: gx, threshold: 0) == nil)   // threshold 0: snapping off
        #expect(FrameEditor.Handle.topLeft.anchor == (0, 0) && FrameEditor.Handle.bottom.anchor == (0.5, 1))
    }

    @Test func movingSnapsToEdgesHalvesAndCentre() {
        let start = CGRect(x: 100, y: 100, width: 400, height: 300)
        func move(_ s: CGRect? = nil, _ dx: CGFloat, _ dy: CGFloat, threshold: CGFloat = 12) -> CGRect {
            FrameEditor.drag(s ?? start, handle: .move, by: CGSize(width: dx, height: dy), in: visible, threshold: threshold)
        }
        #expect(move(nil, 50, 40, threshold: 0) == CGRect(x: 150, y: 140, width: 400, height: 300))
        #expect(move(nil, -90, 0) == CGRect(x: 0, y: 100, width: 400, height: 300))       // left edge to the display's
        #expect(move(nil, 215, 0) == CGRect(x: 320, y: 100, width: 400, height: 300))      // right edge to the middle
        #expect(move(CGRect(x: 0, y: 100, width: 400, height: 300), 517, 0) == CGRect(x: 520, y: 100, width: 400, height: 300))   // centred
        #expect(move(nil, 0, -70) == CGRect(x: 100, y: 25, width: 400, height: 300))       // top under the menu bar
        #expect(move(nil, 5000, 5000) == CGRect(x: 1040, y: 600, width: 400, height: 300)) // kept on the display
        #expect(move(nil, -5000, -5000) == CGRect(x: 0, y: 25, width: 400, height: 300))
        // Bigger than the display: shrunk to fit.
        #expect(move(CGRect(x: -50, y: 0, width: 2000, height: 1000), 0, 0) == visible)
    }

    @Test func resizingMovesOnlyTheDraggedEdgesAndKeepsAMinimum() {
        let start = CGRect(x: 100, y: 100, width: 400, height: 300)
        func resize(_ h: FrameEditor.Handle, _ dx: CGFloat, _ dy: CGFloat, from s: CGRect? = nil, threshold: CGFloat = 12) -> CGRect {
            FrameEditor.drag(s ?? start, handle: h, by: CGSize(width: dx, height: dy), in: visible, threshold: threshold)
        }
        #expect(resize(.right, 215, 0, from: CGRect(x: 0, y: 25, width: 500, height: 400)) == CGRect(x: 0, y: 25, width: 720, height: 400))
        #expect(resize(.left, 1000, 0) == CGRect(x: 380, y: 100, width: 120, height: 300))     // 120 pt minimum
        #expect(resize(.left, -500, 0) == CGRect(x: 0, y: 100, width: 500, height: 300))      // stops at the edge
        #expect(resize(.bottomRight, 30, 20, threshold: 0) == CGRect(x: 100, y: 100, width: 430, height: 320))
        #expect(resize(.topLeft, -95, -70) == CGRect(x: 0, y: 25, width: 500, height: 375))
        #expect(resize(.bottom, 0, 5000) == CGRect(x: 100, y: 100, width: 400, height: 800))
        #expect(resize(.top, 0, 1000) == CGRect(x: 100, y: 320, width: 400, height: 80))       // 80 pt minimum
        // Edges not dragged stay put, horizontally and vertically.
        let r = resize(.right, 37, 999, threshold: 0)
        #expect(r.minX == 100 && r.minY == 100 && r.height == 300 && r.width == 437)
    }

    // MARK: The draft

    private var key: String { DisplaySetup.key([main, side]) }

    private func scene() -> SavedScene {
        var s = SavedScene(name: "Code", bundleIDs: ["a", "b"])
        s.layouts[key] = Layout(windows: [window("a", on: "MAIN", CGRect(x: 0, y: 0, width: 0.5, height: 1)),
                                          window("b", on: "SIDE", CGRect(x: 0, y: 0, width: 1, height: 1))],
                                capturedAt: Date(timeIntervalSince1970: 1000), frontmostBundleID: "b")
        s.layouts["MAIN"] = Layout(windows: [window("a", on: "MAIN", CGRect(x: 0, y: 0, width: 1, height: 1))],
                                   capturedAt: Date(timeIntervalSince1970: 500))
        return s
    }

    @Test func draggingASavedWindowSavesOnlyThatSetupsFrames() throws {
        var draft = LayoutDraft(scene: scene(), displays: [main, side])
        #expect(draft.displayKey == "MAIN+SIDE" && draft.hasLayout && !draft.isChanged && draft.style == nil)
        let start = try #require(draft.frame(of: 0))
        #expect(start == CGRect(x: 0, y: 25, width: 720, height: 875))
        draft.drag(0, from: start, handle: .move, by: CGSize(width: 100, height: 0), threshold: 0)
        #expect(draft.frame(of: 0) == CGRect(x: 100, y: 25, width: 720, height: 875))
        #expect(draft.isChanged && draft.framesEdited)
        #expect(draft.tiles.first { $0.id == 0 }?.frame == CGRect(x: 100, y: 25, width: 720, height: 875))

        // Saved into the scene as the store has it now: a note left meanwhile stays.
        var fresh = scene()
        fresh.note = SceneNote(text: "back soon")
        let saved = draft.applied(to: fresh)
        #expect(saved.note == fresh.note && saved.arrangement == nil)
        #expect(saved.layouts["MAIN"] == fresh.layouts["MAIN"])
        let layout = try #require(saved.layouts[key])
        #expect(layout.capturedAt == Date(timeIntervalSince1970: 1000) && layout.frontmostBundleID == "b")
        #expect(close(layout.windows[0].normalizedFrame, CGRect(x: 100.0 / 1440, y: 0, width: 0.5, height: 1), 1e-9))
        #expect(layout.windows[1] == fresh.layouts[key]?.windows[1])
        // Reopening on the saved scene: nothing left to save.
        #expect(!LayoutDraft(scene: saved, displays: [main, side]).isChanged)
    }

    @Test func changingTheArrangementLeavesSavedFramesAlone() {
        var draft = LayoutDraft(scene: scene(), displays: [main, side])
        draft.style = .mainStack
        draft.mainRatio = 0.95
        draft.gap = 12
        #expect(draft.arrangement == Arrangement(style: .mainStack, mainRatio: 0.8, gap: 12))   // clamped
        #expect(draft.isChanged && !draft.framesEdited)
        #expect(draft.tiles.allSatisfy { $0.slot == 1 })   // one window on each display
        // Recaptured while the editor was open: the new frames survive an arrangement-only save.
        var fresh = scene()
        fresh.layouts[key]?.windows[0].normalizedFrame = CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2)
        let saved = draft.applied(to: fresh)
        #expect(saved.arrangement == draft.arrangement && saved.layouts == fresh.layouts)
        // Back to None: saved frames again.
        draft.style = nil
        #expect(draft.applied(to: saved).arrangement == nil && draft.tiles.allSatisfy { $0.slot == nil })
    }

    @Test func aSetupWithNoSavedLayoutPreviewsStandIns() {
        var s = scene()
        s.layouts[key] = nil
        var draft = LayoutDraft(scene: s, displays: [main, side])
        #expect(!draft.hasLayout && draft.tiles.isEmpty)
        draft.style = .columns
        let tiles = draft.tiles
        #expect(tiles.map(\.bundleID).sorted() == ["a", "b"] && tiles.allSatisfy { $0.displayID == "MAIN" })
        #expect(Set(tiles.compactMap(\.slot)) == [1, 2])
        // Saving the arrangement doesn't invent a layout.
        #expect(draft.applied(to: s).layouts == s.layouts && draft.applied(to: s).arrangement?.style == .columns)
    }
}

@Suite("Scene bar mini-map")
struct SceneBarPreviewTests {
    /// A 1440×900 laptop under a 25 pt menu bar, and a 1920×1080 display to its right, 180 pt higher.
    private let main = Display(id: "MAIN", bounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
                               visibleFrame: CGRect(x: 0, y: 25, width: 1440, height: 875))
    private let side = Display(id: "SIDE", bounds: CGRect(x: 1440, y: -180, width: 1920, height: 1080),
                               visibleFrame: CGRect(x: 1440, y: -180, width: 1920, height: 1080))

    private func window(_ id: String, on display: String, _ frame: CGRect) -> WindowSnapshot {
        WindowSnapshot(bundleID: id, title: "", documentURL: nil, displayID: display,
                       normalizedFrame: frame, appIndex: 0)
    }

    private func scene(_ windows: [WindowSnapshot]?, displays: [Display]) -> SavedScene {
        var s = SavedScene(name: "Coding", bundleIDs: ["a", "b"])
        if let windows { s.layouts[DisplaySetup.key(displays)] = Layout(windows: windows, capturedAt: .now) }
        return s
    }

    // MARK: Content

    @Test func showsTheLayoutForTheseDisplaysWithNameNoteAndShortcut() {
        var s = scene([window("a", on: "MAIN", CGRect(x: 0, y: 0, width: 0.5, height: 1)),
                       window("b", on: "SIDE", CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5))],
                      displays: [main, side])
        s.note = SceneNote(text: "Pick up at step 3")
        // Another setup's layout is not this one.
        s.layouts["MAIN"] = Layout(windows: [window("c", on: "MAIN", CGRect(x: 0, y: 0, width: 1, height: 1))],
                                   capturedAt: .now)
        let c = SceneBarPreviewContent(scene: s, displays: [side, main], shortcut: "⌃⌥1")
        #expect(c.sceneID == s.id && c.name == "Coding" && c.shortcut == "⌃⌥1" && c.note == "Pick up at step 3")
        #expect(c.hasLayout && c.emptyMessage == nil)
        #expect(c.tiles.map(\.bundleID) == ["a", "b"])
        // Fractions of each display's visible frame, in global display points.
        #expect(c.tiles[0].displayID == "MAIN" && c.tiles[0].frame == CGRect(x: 0, y: 25, width: 720, height: 875))
        #expect(c.tiles[1].displayID == "SIDE" && c.tiles[1].frame == CGRect(x: 2400, y: -180, width: 960, height: 540))
    }

    @Test func windowsOnDisplaysNotAttachedAreLeftOutAndTheRestAreClipped() {
        let s = scene([window("gone", on: "TV", CGRect(x: 0, y: 0, width: 0.5, height: 0.5)),
                       // Hangs off the laptop's right edge and below its bottom.
                       window("a", on: "MAIN", CGRect(x: 0.75, y: 0.5, width: 0.5, height: 0.75)),
                       // Wholly off its display: nothing left to draw.
                       window("b", on: "MAIN", CGRect(x: 1.2, y: 0, width: 0.3, height: 0.3))],
                      displays: [main])
        let c = SceneBarPreviewContent(scene: s, displays: [main])
        #expect(c.tiles.map(\.bundleID) == ["a"])
        // Saved at (1080, 462.5) 720 × 656.25: cut at the display's right and bottom edges.
        #expect(c.tiles[0].frame == CGRect(x: 1080, y: 462, width: 360, height: 438))
        #expect(main.bounds.contains(c.tiles[0].frame))
        // Not moved to the first display, as a restore would.
        #expect(!c.tiles.contains { $0.bundleID == "gone" })
    }

    @Test func noLayoutForTheseDisplaysSaysSo() {
        // Saved on the laptop alone; the side display is attached now.
        var s = scene(nil, displays: [main])
        s.layouts["MAIN"] = Layout(windows: [window("a", on: "MAIN", CGRect(x: 0, y: 0, width: 1, height: 1))],
                                   capturedAt: .now)
        let c = SceneBarPreviewContent(scene: s, displays: [main, side])
        #expect(!c.hasLayout && c.tiles.isEmpty && c.note == nil && c.shortcut == nil)
        #expect(c.emptyMessage == "No layout saved for these displays")
        #expect(c.displays == [main, side])   // the displays still show
        // A layout whose windows are all on other displays has nothing to show either.
        let elsewhere = SceneBarPreviewContent(
            scene: scene([window("a", on: "TV", CGRect(x: 0, y: 0, width: 1, height: 1))], displays: [main]),
            displays: [main])
        #expect(elsewhere.hasLayout && elsewhere.emptyMessage == "No windows saved for these displays")
    }

    @Test func mapIsAsTallAsTheDisplaysNeedWithinLimits() {
        // 1440×900 at 224 pt wide inside 8 pt padding: 140 + 16.
        #expect(SceneBarPreviewContent.mapSize(displays: [main]) == CGSize(width: 240, height: 156))
        // Two side by side are short: kept at the minimum.
        #expect(SceneBarPreviewContent.mapSize(displays: [main, side]) == CGSize(width: 240, height: 88))
        let tall = Display(id: "T", bounds: CGRect(x: 0, y: 0, width: 1080, height: 1920),
                           visibleFrame: CGRect(x: 0, y: 0, width: 1080, height: 1920))
        #expect(SceneBarPreviewContent.mapSize(displays: [tall]).height == 160)
        #expect(SceneBarPreviewContent.mapSize(displays: []).height == 80)
    }

    // MARK: Placement

    /// A 1512×982 screen whose Dock takes the bottom 70 pt; AppKit space (y up).
    private let visible = CGRect(x: 0, y: 70, width: 1512, height: 887)

    @Test func cardSitsAboveTheBarCentredOnItsTab() {
        let tab = CGRect(x: 600, y: 90, width: 40, height: 40)
        let p = SceneBarPreviewPlacement(cardSize: CGSize(width: 260, height: 200), tab: tab, barTop: 143, visible: visible)
        #expect(p.card == CGRect(x: 490, y: 149, width: 260, height: 200))
        #expect(p.card.midX == tab.midX && p.card.minY == 143 + SceneBarPreviewPlacement.gap)
        // The bridge runs from the tab's top up to the card, exactly as wide as the tab.
        #expect(p.bridge == CGRect(x: 600, y: 130, width: 40, height: 19))
        #expect(p.window == CGRect(x: 490, y: 130, width: 260, height: 219))
        // The pointer just above the tab is in the preview; beside the bridge it isn't.
        #expect(p.contains(CGPoint(x: 620, y: 130.4)) && p.contains(CGPoint(x: 500, y: 300)))
        #expect(!p.contains(CGPoint(x: 560, y: 135)) && !p.contains(CGPoint(x: 620, y: 120)))
    }

    @Test func cardIsKeptInsideTheVisibleFrame() {
        let size = CGSize(width: 260, height: 200)
        let left = SceneBarPreviewPlacement(cardSize: size, tab: CGRect(x: 20, y: 90, width: 40, height: 40),
                                            barTop: 143, visible: visible)
        #expect(left.card.minX == visible.minX + SceneBarPreviewPlacement.margin)
        #expect(left.bridge.minX == 20)   // the bridge still meets the tab
        let right = SceneBarPreviewPlacement(cardSize: size, tab: CGRect(x: 1460, y: 90, width: 40, height: 40),
                                             barTop: 143, visible: visible)
        #expect(right.card.maxX == visible.maxX - SceneBarPreviewPlacement.margin)
        // A screen too short for the card above the bar: pushed down to fit under the top.
        let short = CGRect(x: 0, y: 70, width: 1512, height: 250)
        let low = SceneBarPreviewPlacement(cardSize: size, tab: CGRect(x: 600, y: 90, width: 40, height: 40),
                                           barTop: 143, visible: short)
        #expect(low.card.maxY == short.maxY - SceneBarPreviewPlacement.margin && low.bridge.isEmpty)
        // Wider than the screen: starts at the left margin.
        let wide = SceneBarPreviewPlacement(cardSize: CGSize(width: 2000, height: 100),
                                            tab: CGRect(x: 600, y: 90, width: 40, height: 40), barTop: 143, visible: visible)
        #expect(wide.card.minX == SceneBarPreviewPlacement.margin)
    }

    @Test func tabFramesComeFromTheBarsWindowOntoTheScreen() {
        // SwiftUI's .global space: top-left of the window, y down.
        let window = CGRect(x: 400, y: 76, width: 700, height: 67)
        let tab = SceneBarPreviewPlacement.screenRect(CGRect(x: 12, y: 13.5, width: 40, height: 40), in: window)
        #expect(tab == CGRect(x: 412, y: 89.5, width: 40, height: 40))
    }

    @Test func reduceMotionMeansNoFade() {
        #expect(SceneBarPreviewMotion.fadeDuration(reduceMotion: true) == 0)
        #expect(SceneBarPreviewMotion.fadeDuration(reduceMotion: false) > 0)
        #expect(SceneBarPreviewMotion.hoverDelay == .milliseconds(400))
    }
}

@Suite("Throwaway test settings")
struct ThrowawayDefaultsTests {
    private struct SettingsTests {}

    @Test func eachTestKeepsOneNameAcrossRuns() {
        // The same test gets the same name every run, so its file is reused rather
        // than a new one left behind per run (as random names did).
        let name = ThrowawayDefaults.name(owner: SettingsTests.self, test: "settingsDefaultsAndStorage()")
        #expect(name == "dev.layoutkeeper.tests.SettingsTests.settingsDefaultsAndStorage")
        #expect(ThrowawayDefaults.name(owner: SettingsTests.self, test: "settingsDefaultsAndStorage()") == name)
        #expect(name != Bundle.main.bundleIdentifier && name != AppDefaults.testHostSuite)
    }

    @Test func differentTestsNeverShareADomain() {
        // Tests run in parallel: another test, or the same name in another type, is apart.
        let one = ThrowawayDefaults.name(owner: SettingsTests.self, test: "one()")
        #expect(one != ThrowawayDefaults.name(owner: SettingsTests.self, test: "two()"))
        #expect(one != ThrowawayDefaults.name(owner: ThrowawayDefaultsTests.self, test: "one()"))

        let a = ThrowawayDefaults(Self.self, "sharingProbeA"), b = ThrowawayDefaults(Self.self, "sharingProbeB")
        defer { a.remove(); b.remove() }
        a.defaults.set(true, forKey: "probe")
        #expect(b.defaults.object(forKey: "probe") == nil)
    }

    @Test func aDomainStartsEmptyAndRemoveEmptiesIt() {
        // What the last run left in a test's domain is gone when the test starts.
        let last = ThrowawayDefaults(Self.self, "emptyProbe")
        last.defaults.set(true, forKey: "probe")
        let next = ThrowawayDefaults(Self.self, "emptyProbe")
        #expect(next.defaults.object(forKey: "probe") == nil)

        next.defaults.set(true, forKey: "probe")
        next.remove()
        #expect(UserDefaults(suiteName: next.name)?.object(forKey: "probe") == nil)
    }

    @Test func aFunctionNameBecomesASafeDomainName() {
        // `#function` is "name()" or "name(_:)"; only the name, and only letters, digits and dots.
        #expect(ThrowawayDefaults.name(owner: SettingsTests.self, test: "withSettings(test:_:)")
                == "dev.layoutkeeper.tests.SettingsTests.withSettings")
        #expect(ThrowawayDefaults.name(owner: SettingsTests.self, test: "a b-c")
                == "dev.layoutkeeper.tests.SettingsTests.a_b_c")
    }
}

@Suite("Test host defaults")
@MainActor
struct TestHostDefaultsTests {
    private let hosting = ["XCTestConfigurationFilePath": "/tmp/run.xctestconfiguration"]

    @Test func theAppUsesItsOwnDefaults() {
        #expect(AppDefaults.suiteName(environment: [:]) == nil)
        #expect(AppDefaults.make(environment: [:]) === UserDefaults.standard)
    }

    @Test func hostingTheTestsUsesASeparateSuite() {
        #expect(AppDefaults.suiteName(environment: hosting) == AppDefaults.testHostSuite)
        for key in ["XCTestBundlePath", "XCTestSessionIdentifier"] {
            #expect(AppDefaults.suiteName(environment: [key: "x"]) == AppDefaults.testHostSuite)
        }
        // Not the app's own domain, so `defaults read dev.layoutkeeper.LayoutKeeper` is untouched.
        #expect(AppDefaults.testHostSuite != Bundle.main.bundleIdentifier)
    }

    @Test func theTestSuiteStartsEmptyEachRun() throws {
        // A name of its own, so this doesn't empty the suite the running host is using.
        let throwaway = ThrowawayDefaults(Self.self)
        let name = throwaway.name
        defer { throwaway.remove() }
        let before = try #require(UserDefaults(suiteName: name))
        before.set(true, forKey: SettingsKey.learnLayouts.rawValue)
        before.set(UUID().uuidString, forKey: SettingsKey.activeSceneID.rawValue)

        // What the next launch does: the settings from the last run are gone.
        let next = AppDefaults.make(environment: hosting, testSuite: name)
        #expect(next !== UserDefaults.standard)
        #expect(next.object(forKey: SettingsKey.learnLayouts.rawValue) == nil)
        #expect(next.string(forKey: SettingsKey.activeSceneID.rawValue) == nil)
        #expect(AppSettings(defaults: next).learnLayouts == AppSettings.defaultLearnLayouts)
    }

    @Test func thisTestRunNeverTouchesTheRealSettings() {
        // These tests run inside the app as its test host: its settings and the active
        // scene must live in the separate suite, not the app's own domain.
        #expect(AppDefaults.shared !== UserDefaults.standard)
        #expect(AppSettings.shared.defaults === AppDefaults.shared)

        // A write through the app's settings lands in the suite, not in yours.
        let key = "testHostProbe-\(UUID().uuidString)"
        AppSettings.shared.defaults.set(true, forKey: key)
        defer { AppSettings.shared.defaults.removeObject(forKey: key) }
        #expect(AppDefaults.shared.bool(forKey: key))
        #expect(UserDefaults.standard.object(forKey: key) == nil)
    }
}

@Suite("Test host data folder")
@MainActor
struct TestHostDataFolderTests {
    private let support = URL(filePath: "/Users/me/Library/Application Support", directoryHint: .isDirectory)
    private let temporary = URL(filePath: "/private/var/folders/xy/T", directoryHint: .isDirectory)
    private let hosting = ["XCTestConfigurationFilePath": "/tmp/run.xctestconfiguration"]

    @Test func theAppKeepsItsFilesInApplicationSupport() {
        let folder = SceneStore.dataDirectory(environment: [:], applicationSupport: support,
                                              temporary: temporary, runID: "A")
        #expect(folder.path == "/Users/me/Library/Application Support/LayoutKeeper")
    }

    @Test func hostingTheTestsUsesAFreshFolderInTemporaryItems() {
        let folder = SceneStore.dataDirectory(environment: hosting, applicationSupport: support,
                                              temporary: temporary, runID: "A")
        #expect(folder.path == "/private/var/folders/xy/T/Setpiece-TestHost-A")
        #expect(!folder.path.hasPrefix(support.path))
        // Each run gets its own, so one run's scenes never leak into the next.
        let next = SceneStore.dataDirectory(environment: hosting, applicationSupport: support,
                                            temporary: temporary, runID: "B")
        #expect(next != folder)
        // Any of the variables Xcode sets for a hosted test run counts.
        for key in ["XCTestBundlePath", "XCTestSessionIdentifier"] {
            #expect(SceneStore.dataDirectory(environment: [key: "x"], applicationSupport: support,
                                             temporary: temporary, runID: "A") == folder)
        }
    }

    @Test func thisTestRunNeverTouchesTheRealScenes() {
        // These tests run inside the app as its test host: everything it reads and
        // writes must be in the throwaway folder, not ~/Library/Application Support.
        let real = URL.applicationSupportDirectory.appending(path: "LayoutKeeper", directoryHint: .isDirectory)
        let folder = SceneStore.dataDirectory
        #expect(folder.standardizedFileURL != real.standardizedFileURL)
        #expect(folder.standardizedFileURL.path.hasPrefix(URL.temporaryDirectory.standardizedFileURL.path))
        #expect(folder.lastPathComponent.hasPrefix("Setpiece-TestHost-"))
        for file in [SceneStore.defaultURL, AppModel.lastRunURL, AppModel.heldURL] {
            #expect(file.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL,
                    "\(file.lastPathComponent)")
        }
    }

    @Test func aStoreInTheThrowawayFolderStartsEmptyAndSavesThere() throws {
        // A store made the way the app makes its own (default URL) sees none of your scenes.
        let store = SceneStore()
        let before = store.scenes.count
        let scene = SavedScene(name: "Test host scene \(UUID().uuidString)", bundleIDs: [])
        store.upsert(scene)
        defer { store.delete(scene.id) }
        let saved = try Data(contentsOf: SceneStore.defaultURL)
        #expect(String(decoding: saved, as: UTF8.self).contains(scene.name))
        #expect(store.scenes.count == before + 1)
    }
}

@Suite("Onboarding and tour")
@MainActor
struct OnboardingTests {
    /// A throwaway domain, never the app's own.
    private func withSettings(test: String = #function,
                              _ body: (AppSettings, UserDefaults) -> Void) {
        let throwaway = ThrowawayDefaults(Self.self, test)
        let defaults = throwaway.defaults
        defer { throwaway.remove() }
        body(AppSettings(defaults: defaults), defaults)
    }

    @Test func pagesInOrder() {
        #expect(OnboardingPage.allCases == [.welcome, .accessibility, .firstScene, .switching, .more])
        #expect(Set(OnboardingPage.allCases.map(\.title)).count == OnboardingPage.allCases.count)
    }

    @Test func backNextAndRestart() {
        var flow = OnboardingFlow()
        #expect(flow.page == .welcome)
        #expect(!flow.canGoBack)
        #expect(!flow.isLast)
        #expect(flow.progress == "1 of 5")
        flow.back()
        #expect(flow.page == .welcome)
        flow.next()
        #expect(flow.page == .accessibility)
        #expect(flow.canGoBack)
        flow.back()
        #expect(flow.page == .welcome)
        for _ in 0..<10 { flow.next() }
        #expect(flow.page == .more)
        #expect(flow.isLast)
        #expect(flow.progress == "5 of 5")
        flow.restart()
        #expect(flow.page == .welcome)
    }

    @Test func launchDecision() {
        #expect(OnboardingPolicy.launchDecision(completed: false, sceneCount: 0) == .show)
        #expect(OnboardingPolicy.launchDecision(completed: false, sceneCount: 3) == .existingUser)
        #expect(OnboardingPolicy.launchDecision(completed: true, sceneCount: 0) == .alreadyCompleted)
        #expect(OnboardingPolicy.launchDecision(completed: true, sceneCount: 2) == .alreadyCompleted)
    }

    @Test func notShownWhileHostingTests() {
        #expect(OnboardingPolicy.isTestHost(ProcessInfo.processInfo.environment))
        #expect(!OnboardingPolicy.isTestHost([:]))
        #expect(!OnboardingPolicy.isTestHost(["HOME": "/Users/x"]))
    }

    @Test func completedSettingIsStoredUnderItsKey() {
        withSettings { settings, defaults in
            #expect(!settings.onboardingCompleted)
            settings.onboardingCompleted = true
            #expect(defaults.object(forKey: "onboardingCompleted") as? Bool == true)
            defaults.set(false, forKey: "onboardingCompleted")
            #expect(!settings.onboardingCompleted)
        }
    }

    @Test func existingUsersAreRetiredAtLaunch() {
        withSettings { settings, _ in
            let controller = OnboardingWindowController(settings: settings)
            controller.showAtLaunchIfNeeded(sceneCount: 4)
            #expect(settings.onboardingCompleted)
            #expect(!controller.isShown)
            // Done before: nothing changes, nothing opens.
            controller.showAtLaunchIfNeeded(sceneCount: 0)
            #expect(!controller.isShown)
        }
    }

    @Test func switchingLinesUseTheDefaultKeys() {
        let id = UUID()
        let lines = OnboardingText.switchingLines(shortcuts: ShortcutMap.resolve([:], sceneIDs: [id]), firstSceneID: id)
        #expect(lines[0].hasPrefix("⌃Tab opens the switcher"))
        #expect(lines[0].contains("tap Tab"))
        #expect(lines[1].hasPrefix("⌃⌥Z goes back"))
        #expect(lines[2].contains("⌃⌥1"))
    }

    @Test func switchingLinesFollowChangedKeys() {
        let id = UUID()
        let switcher = KeyCombo(encoded: "opt+50")!
        var overrides: ShortcutMap.Overrides = [.switcher: switcher]
        overrides[.previousScene] = .some(nil)   // "no shortcut", as Settings records it
        let lines = OnboardingText.switchingLines(shortcuts: ShortcutMap.resolve(overrides, sceneIDs: [id]), firstSceneID: id)
        #expect(lines[0].hasPrefix("\(switcher) opens the switcher"))
        #expect(!lines.joined().contains("⌃Tab"))
        #expect(lines[1].contains("no shortcut"))
        #expect(!lines.joined().contains("⌃⌥Z"))
    }

    @Test func switchingLinesWithoutScenes() {
        let lines = OnboardingText.switchingLines(shortcuts: ShortcutMap.resolve([:], sceneIDs: []), firstSceneID: nil)
        #expect(lines[2].contains("⌃⌥1 … ⌃⌥9"))
    }
}

@Suite("Dock badges")
struct DockBadgeTests {
    private let mail = URL(fileURLWithPath: "/System/Applications/Mail.app")
    private let messages = URL(fileURLWithPath: "/System/Applications/Messages.app")
    private let slack = URL(fileURLWithPath: "/Applications/Slack.app")
    private let ids = [
        "/System/Applications/Mail.app": "com.apple.mail",
        "/System/Applications/Messages.app": "com.apple.MobileSMS",
        "/Applications/Slack.app": "com.tinyspeck.slackmacgap",
    ]
    private func bundleID(_ url: URL) -> String? { ids[url.path] }

    @Test func itemsWithALabelBecomeBadgesByBundleID() {
        let badges = DockBadges.badges(from: [
            .init(appURL: mail, label: "3"),
            .init(appURL: messages, label: nil),         // no badge
            .init(appURL: slack, label: " • "),          // trimmed
            .init(appURL: nil, label: "9"),              // not an app item
        ], bundleID: bundleID)
        #expect(badges == ["com.apple.mail": "3", "com.tinyspeck.slackmacgap": "•"])
    }

    @Test func blankLabelsUnknownAppsAndRepeatsAreIgnored() {
        let badges = DockBadges.badges(from: [
            .init(appURL: mail, label: ""),
            .init(appURL: messages, label: "  "),
            .init(appURL: URL(fileURLWithPath: "/Applications/Gone.app"), label: "5"),   // no bundle ID
            .init(appURL: slack, label: "2"),
            .init(appURL: slack, label: "7"),            // the same app twice: the first is kept
        ], bundleID: bundleID)
        #expect(badges == ["com.tinyspeck.slackmacgap": "2"])
    }

    @Test func countsShowAsNumbersCappedAt999LikeTheDock() {
        #expect(DockBadges.displayText("3") == "3")
        #expect(DockBadges.displayText("99") == "99")
        #expect(DockBadges.displayText("100") == "100")
        #expect(DockBadges.displayText("999") == "999")
        #expect(DockBadges.displayText("1000") == "999+")
        #expect(DockBadges.displayText("1,234") == "999+")
        #expect(DockBadges.displayText("007") == "7")
        // Counts an app capped itself: LINE's Dock badge says "999+", and the bar matches it.
        #expect(DockBadges.displayText("999+") == "999+")
        #expect(DockBadges.displayText("1000+") == "999+")
        #expect(DockBadges.displayText("99+") == "99+")
        #expect(DockBadges.displayText("20+") == "20+")
    }

    @Test func otherLabelsShowAsTheAppSetThemCutToFourCharacters() {
        #expect(DockBadges.displayText("•") == "•")
        #expect(DockBadges.displayText("!") == "!")
        #expect(DockBadges.displayText("New") == "New")
        #expect(DockBadges.displayText("Updated") == "Upd…")
        #expect(DockBadges.displayText("٣") == "٣")    // a non-ASCII digit isn't read as a count
    }
}

@Suite("Scene colour")
struct SceneColourTests {
    @Test func scenesSavedBeforeColoursDecodeUntinted() throws {
        let json = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"Old","bundleIDs":[],"layouts":{},"symbol":"terminal"}"#
        let scene = try JSONDecoder().decode(SavedScene.self, from: Data(json.utf8))
        #expect(scene.colorName == nil)
        #expect(scene.color == nil)
        #expect(scene.symbol == "terminal")
    }

    @Test func colourRoundTripsThroughJSON() throws {
        for color in SceneColor.allCases {
            var scene = SavedScene(name: "Coding", bundleIDs: [])
            scene.colorName = color.rawValue
            let decoded = try JSONDecoder().decode(SavedScene.self, from: JSONEncoder().encode(scene))
            #expect(decoded == scene)
            #expect(decoded.color == color)
        }
    }

    @Test func unknownColourDecodesAsNoneWithoutFailingTheFile() throws {
        let json = #"""
        [{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"Odd","bundleIDs":[],"layouts":{},"colorName":"chartreuse"},
         {"id":"7F9619FF-8B86-D011-B42D-00C04FC964FF","name":"Fine","bundleIDs":[],"layouts":{},"colorName":"teal"}]
        """#
        let scenes = try JSONDecoder().decode([SavedScene].self, from: Data(json.utf8))
        #expect(scenes.count == 2)
        #expect(scenes[0].color == nil)
        #expect(scenes[1].color == .teal)
    }

    @Test func paletteNamesAreStable() {
        // These names are saved in scenes.json: renaming one loses users' choices.
        #expect(SceneColor.allCases.map(\.rawValue) == [
            "red", "orange", "yellow", "green", "mint", "teal",
            "blue", "indigo", "purple", "pink", "brown", "gray",
        ])
        #expect(SceneColor(rawValue: "grey") == nil)
        #expect(SceneColor.gray.name == "Grey")
        #expect(SceneColor.teal.name == "Teal")
    }

    @Test func eachColourResolvesToItsSystemColour() {
        #expect(SceneColor.red.nsColor == .systemRed)
        #expect(SceneColor.gray.nsColor == .systemGray)
        #expect(Set(SceneColor.allCases.map(\.nsColor)).count == SceneColor.allCases.count)
        #expect(SceneColor.allCases.filter(\.prefersDarkText) == [.orange, .yellow, .green, .mint])
    }

    @Test func menuIconTintsTheSymbolOrFallsBackToASwatch() {
        #expect(SceneColor.blue.menuIcon(symbol: "terminal").isTemplate == false)
        #expect(SceneColor.blue.menuIcon(symbol: nil).size == NSSize(width: 12, height: 12))
        #expect(SceneColor.blue.menuIcon(symbol: "no.such.symbol").size == NSSize(width: 12, height: 12))
    }
}

@Suite("New scenes")
struct NewSceneTests {
    @Test func aNewSceneHasNoApps() {
        let scene = NewScene.empty(existing: [])
        #expect(scene.bundleIDs.isEmpty)
        #expect(scene.layouts.isEmpty)
        #expect(scene.appsWithSavedWindows.isEmpty)
        #expect(scene.name == "Scene 1")
    }

    @Test func anEmptyAppListSelectsNoAppsAndOnlyNilSelectsEvery() {
        // An empty scene captures, sleeps and arranges nothing: [] is no apps.
        #expect(!AppSelection.includes("com.apple.Safari", in: []))
        #expect(AppSelection.includes("com.apple.Safari", in: ["com.apple.Safari"]))
        #expect(!AppSelection.includes("md.obsidian", in: ["com.apple.Safari"]))
        // Only New Scene from Open Windows (and a capture link making a scene) asks for every app.
        #expect(AppSelection.includes("md.obsidian", in: nil))
    }

    @Test func newSceneNamesSkipOnesInUse() {
        let one = SavedScene(name: "Scene 1", bundleIDs: [])
        let three = SavedScene(name: "Scene 3", bundleIDs: [])
        let work = SavedScene(name: "Work", bundleIDs: ["com.apple.mail"])
        #expect(NewScene.name(existing: [work]) == "Scene 2")
        // Two scenes, but "Scene 3" is taken (Scene 2 was deleted): the next free one.
        #expect(NewScene.name(existing: [one, three]) == "Scene 4")
        #expect(NewScene.name(existing: [one, work]) == "Scene 3")
    }

    @Test func appsAddedToANewSceneAreItsOnlyApps() {
        let scene = NewScene.empty(existing: [])
        let window = WindowSnapshot(bundleID: "com.apple.mail", title: "", displayID: "D",
                                    normalizedFrame: .zero, appIndex: 0)
        let added = AddApp.adding("com.apple.mail", windows: [window], setupKey: "desk", to: scene, now: .now)
        #expect(added.bundleIDs == ["com.apple.mail"])
        #expect(added.appsWithSavedWindows == ["com.apple.mail"])
    }
}

@Suite("Delete scene")
struct DeleteSceneTests {
    let work = SavedScene(name: "Work", bundleIDs: ["com.apple.dt.Xcode"])
    let home = SavedScene(name: "Home", bundleIDs: ["com.apple.Music"])
    let play = SavedScene(name: "Play", bundleIDs: ["com.valvesoftware.steam"])

    @Test func everySceneTabOffersDeleteWithItsName() {
        #expect(DeleteScene.menuItem(for: work) ==
                DeleteScene.MenuItem(title: "Delete Work…", isEnabled: true, note: nil))
        // A one-app scene can be deleted too: that's what its Remove item points to.
        #expect(DeleteScene.menuItem(for: home).isEnabled)
    }

    @Test func confirmationSaysAppsAndWindowsStay() {
        #expect(DeleteScene.confirmation(for: work) == DeleteScene.Confirmation(
            message: "Delete Work?",
            info: "Your apps and windows stay as they are. Only the scene is removed.",
            deleteButton: "Delete"))
    }

    @Test func deletingTheActiveSceneLeavesNoneActiveAndKeepsPrevious() {
        let h = DeleteScene.history(SceneHistory(current: work.id, previous: home.id), deleting: work.id)
        #expect(h == SceneHistory(current: nil, previous: home.id))
        // ⌃⌥Z still goes back to Home.
        #expect(h.previousScene(among: [home.id, play.id]) == home.id)
        // ...and after it, there's nothing to go back to: the deleted scene isn't remembered.
        var after = h
        after.enter(home.id)
        #expect(after == SceneHistory(current: home.id, previous: nil))
    }

    @Test func deletingThePreviousSceneClearsIt() {
        let h = DeleteScene.history(SceneHistory(current: work.id, previous: home.id), deleting: home.id)
        #expect(h == SceneHistory(current: work.id, previous: nil))
    }

    @Test func deletingAnotherSceneChangesNothing() {
        let before = SceneHistory(current: work.id, previous: home.id)
        #expect(DeleteScene.history(before, deleting: play.id) == before)
        #expect(DeleteScene.history(SceneHistory(), deleting: play.id) == SceneHistory())
    }

    @Test func notificationsHeldForTheDeletedSceneAreDropped() {
        let slack = HeldNotification(bundleID: "com.tinyspeck.slackmacgap", appName: "Slack",
                                     title: "Ana", body: "lunch?", receivedAt: .now)
        let mail = HeldNotification(bundleID: "com.apple.mail", appName: "Mail",
                                    title: "Invoice", body: "", receivedAt: .now)
        var held = HeldNotifications()
        held.hold(slack, for: [work.id, home.id])   // Slack is in both
        held.hold(mail, for: [work.id])
        #expect(held.count == 2)
        let remaining = DeleteScene.held(held, deleting: work.id)
        #expect(remaining.byScene[work.id] == nil)
        // Slack still waits for Home; Mail waited only for Work, so it's gone.
        #expect(remaining.byScene[home.id] == [slack])
        #expect(remaining.count == 1)
        #expect(DeleteScene.held(remaining, deleting: home.id).isEmpty)
    }
}

@Suite("Layout updated card")
struct LayoutUpdatedCardTests {
    private let t0 = Date(timeIntervalSinceReferenceDate: 2_000_000)
    private let code = UUID()
    private let home = UUID()

    /// The scene `id` with its windows at `x`.
    private func scene(_ id: UUID, x: CGFloat, apps: [String] = ["com.apple.Safari"]) -> SavedScene {
        var scene = SavedScene(id: id, name: "Code", bundleIDs: apps)
        scene.layouts["desk"] = Layout(windows: apps.map {
            WindowSnapshot(bundleID: $0, title: "", documentURL: nil, displayID: "D",
                           normalizedFrame: CGRect(x: x, y: 0, width: 0.5, height: 0.5), appIndex: 0, windowNumber: nil)
        }, capturedAt: Date(timeIntervalSinceReferenceDate: x))
        return scene
    }

    /// `scene` with another app added and nothing else: a change that isn't a layout update.
    private func withAppAdded(_ scene: SavedScene) -> SavedScene {
        var scene = scene
        scene.bundleIDs.append("md.obsidian")
        return scene
    }

    // MARK: When it shows, refreshes and hides

    @Test func anUpdateShowsTheCardForEightSeconds() {
        var policy = LayoutUpdatedCardPolicy()
        #expect(policy.updated(code, source: .learned, at: t0, undoable: true, cardsOn: true) == .show)
        #expect(policy.shown == LayoutUpdatedCardPolicy.Shown(sceneID: code, source: .learned, hidesAt: t0 + 8))
        #expect(policy.expire(at: t0 + 7.9, pointerInside: false) == .none)
        #expect(policy.expire(at: t0 + 8, pointerInside: false) == .hide)
        #expect(policy.shown == nil)
    }

    @Test func saveCurrentLayoutAndAdjustLayoutShowItToo() {
        var policy = LayoutUpdatedCardPolicy()
        #expect(policy.updated(code, source: .saved, at: t0, undoable: true, cardsOn: true) == .show)
        #expect(policy.updated(code, source: .adjusted, at: t0 + 1, undoable: true, cardsOn: true) == .show)
        #expect(policy.shown?.source == .adjusted)
        // Neither starts a learned run: the next learned update is a card and an undo of its own.
        #expect(!policy.continuesRun(code, source: .learned, at: t0 + 2))
        #expect(policy.updated(code, source: .learned, at: t0 + 2, undoable: true, cardsOn: true) == .show)
    }

    @Test func learnedUpdatesInARowKeepOneCardWithItsTimeRestarted() {
        var policy = LayoutUpdatedCardPolicy()
        #expect(policy.updated(code, source: .learned, at: t0, undoable: true, cardsOn: true) == .show)
        #expect(policy.continuesRun(code, source: .learned, at: t0 + 3))
        #expect(policy.updated(code, source: .learned, at: t0 + 3, undoable: true, cardsOn: true) == .refresh)
        #expect(policy.updated(code, source: .learned, at: t0 + 10, undoable: true, cardsOn: true) == .refresh)
        #expect(policy.shown?.hidesAt == t0 + 18)
        #expect(policy.expire(at: t0 + 11, pointerInside: false) == .none)
        #expect(policy.expire(at: t0 + 18, pointerInside: false) == .hide)
        // Its time passed: the next move is a new run, with a new card.
        #expect(!policy.continuesRun(code, source: .learned, at: t0 + 18))
        #expect(policy.updated(code, source: .learned, at: t0 + 18, undoable: true, cardsOn: true) == .show)
    }

    @Test func anotherSceneOrASaveEndsTheRun() {
        var policy = LayoutUpdatedCardPolicy()
        _ = policy.updated(code, source: .learned, at: t0, undoable: true, cardsOn: true)
        #expect(!policy.continuesRun(home, source: .learned, at: t0 + 1))
        #expect(policy.updated(home, source: .learned, at: t0 + 1, undoable: true, cardsOn: true) == .show)
        #expect(policy.shown?.sceneID == home)
        #expect(policy.updated(home, source: .saved, at: t0 + 2, undoable: true, cardsOn: true) == .show)
        #expect(!policy.continuesRun(home, source: .learned, at: t0 + 3))
    }

    @Test func closingEndsTheRun() {
        var policy = LayoutUpdatedCardPolicy()
        _ = policy.updated(code, source: .learned, at: t0, undoable: true, cardsOn: true)
        #expect(policy.closed() == .hide)
        #expect(policy.closed() == .none)
        #expect(!policy.continuesRun(code, source: .learned, at: t0 + 1))
        #expect(policy.updated(code, source: .learned, at: t0 + 1, undoable: true, cardsOn: true) == .show)
    }

    @Test func keepingTheLayoutFromBeforeTakesItsCardDown() {
        var policy = LayoutUpdatedCardPolicy()
        _ = policy.updated(code, source: .learned, at: t0, undoable: true, cardsOn: true)
        #expect(policy.undone(home) == .none)   // another scene's, from the menu
        #expect(policy.shown != nil)
        #expect(policy.undone(code) == .hide)
        #expect(!policy.continuesRun(code, source: .learned, at: t0 + 1))
    }

    @Test func thePointerOverTheCardHoldsIt() {
        var policy = LayoutUpdatedCardPolicy()
        _ = policy.updated(code, source: .saved, at: t0, undoable: true, cardsOn: true)
        #expect(policy.expire(at: t0 + 8, pointerInside: true) == .refresh)
        #expect(policy.shown?.hidesAt == t0 + 10)
        #expect(policy.expire(at: t0 + 10, pointerInside: false) == .hide)
    }

    @Test func offOrNothingToUndoShowsNoCard() {
        var policy = LayoutUpdatedCardPolicy()
        #expect(policy.updated(code, source: .learned, at: t0, undoable: true, cardsOn: false) == .none)
        #expect(policy.shown == nil)
        // The run is still followed, for the undo, with the card off.
        #expect(policy.continuesRun(code, source: .learned, at: t0 + 2))

        _ = policy.updated(code, source: .learned, at: t0 + 2, undoable: true, cardsOn: true)
        // A run back where it started: nothing to undo, so the card goes.
        #expect(policy.updated(code, source: .learned, at: t0 + 3, undoable: false, cardsOn: true) == .hide)
        // Another scene with nothing to undo leaves a card up.
        _ = policy.updated(code, source: .saved, at: t0 + 4, undoable: true, cardsOn: true)
        #expect(policy.updated(home, source: .saved, at: t0 + 5, undoable: false, cardsOn: true) == .none)
        #expect(policy.shown?.sceneID == code)
        // Turned off: any card goes at the next update.
        #expect(policy.updated(home, source: .saved, at: t0 + 6, undoable: true, cardsOn: false) == .hide)
    }

    @Test func wording() {
        #expect(LayoutUpdatedCardPolicy.title(sceneName: "Code") == "Code's layout updated")
        #expect(LayoutUpdatedCardPolicy.message(.learned) == "Where you moved things is kept.")
        #expect(LayoutUndo.menuTitle == "Keep the Layout from Before")
    }

    @Test func aboveTheSceneBarElseTopRight() {
        let size = CGSize(width: 320, height: 90)
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 875)
        #expect(LayoutUpdatedCardPlacement.frame(size: size, bar: CGRect(x: 420, y: 70, width: 600, height: 64), visible: visible)
                == CGRect(x: 560, y: 142, width: 320, height: 90))
        #expect(LayoutUpdatedCardPlacement.frame(size: size, bar: nil, visible: visible)
                == CGRect(x: 1104, y: 773, width: 320, height: 90))
    }

    // MARK: Which undo it applies

    @Test func aLearnedRunIsOneUndoBackToBeforeIt() {
        let a = scene(code, x: 0.1), b = scene(code, x: 0.2), c = scene(code, x: 0.3)
        var history = LayoutUndoHistory()
        history.record(before: a, after: b, continuingRun: false)
        history.record(before: b, after: c, continuingRun: true)
        #expect(history.entries.count == 1)
        #expect(history.revert(c)?.layouts == a.layouts)
        #expect(!history.canRevert(a))
    }

    @Test func aRunBackWhereItStartedLeavesNothingToUndo() {
        let a = scene(code, x: 0.1), b = scene(code, x: 0.2)
        var history = LayoutUndoHistory()
        history.record(before: a, after: b, continuingRun: false)
        history.record(before: b, after: a, continuingRun: true)
        #expect(history.entries.isEmpty)
        #expect(!history.canRevert(a))
    }

    @Test func separateUpdatesStepBackOneAtATime() {
        let a = scene(code, x: 0.1), b = scene(code, x: 0.2), c = scene(code, x: 0.3)
        var history = LayoutUndoHistory()
        history.record(before: a, after: b, continuingRun: false)
        history.record(before: b, after: c, continuingRun: false)
        let back = history.revert(c)
        #expect(back?.layouts == b.layouts)
        #expect(history.canRevert(b))
        #expect(history.revert(b)?.layouts == a.layouts)
        #expect(history.entries.isEmpty)
    }

    @Test func keepsTheLastThreeUpdatesPerScene() {
        let steps = (0...4).map { scene(code, x: CGFloat($0) / 10) }
        var history = LayoutUndoHistory()
        for i in 0..<4 { history.record(before: steps[i], after: steps[i + 1], continuingRun: false) }
        let other = scene(home, x: 0.9), other2 = scene(home, x: 0.8)
        history.record(before: other, after: other2, continuingRun: false)
        #expect(history.entries.filter { $0.sceneID == code }.count == LayoutUndoHistory.perScene)
        var current = steps[4]
        for expected in [steps[3], steps[2], steps[1]] {
            guard let back = history.revert(current) else { Issue.record("nothing to put back"); return }
            #expect(back.layouts == expected.layouts)
            current = back
        }
        #expect(history.revert(current) == nil)   // the oldest was dropped
        #expect(history.revert(other2)?.layouts == other.layouts)   // each scene has its own
    }

    @Test func nothingToUndoOnceSomethingElseChangedTheScene() {
        let a = scene(code, x: 0.1), b = scene(code, x: 0.2)
        var history = LayoutUndoHistory()
        history.record(before: a, after: b, continuingRun: false)
        let added = withAppAdded(b)
        #expect(!history.canRevert(added))
        #expect(history.revert(added) == nil)
        #expect(history.canRevert(b))
        // Nothing changed: nothing recorded.
        history.record(before: b, after: b, continuingRun: false)
        #expect(history.entries.count == 1)
    }

    @Test func aRunDoesNotJoinAnUpdateItDoesNotFollow() {
        // The scene changed in between (an app added), so the learned update can't join the entry.
        let a = scene(code, x: 0.1), b = scene(code, x: 0.2)
        var history = LayoutUndoHistory()
        history.record(before: a, after: b, continuingRun: false)
        let added = withAppAdded(b)
        var moved = added
        moved.layouts["desk"] = scene(code, x: 0.4).layouts["desk"]
        history.record(before: added, after: moved, continuingRun: true)
        #expect(history.entries.count == 2)
        #expect(history.revert(moved)?.layouts == added.layouts)
    }

    @MainActor
    @Test func theSettingIsOnByDefault() {
        let throwaway = ThrowawayDefaults(Self.self)
        let defaults = throwaway.defaults
        defer { throwaway.remove() }
        let settings = AppSettings(defaults: defaults)
        #expect(settings.showsLayoutUpdatedCard)
        settings.showsLayoutUpdatedCard = false
        #expect(defaults.object(forKey: "layoutUpdatedCard") as? Bool == false)
    }
}

@Suite("Layout undo history on disk")
struct LayoutUndoFileTests {
    private let code = UUID()
    private let home = UUID()

    /// The scene `id` with its windows at `x`, a fractional capture time and an arrangement,
    /// so the round trip covers doubles and dates that don't print exactly.
    private func scene(_ id: UUID, x: CGFloat, name: String = "Code") -> SavedScene {
        var scene = SavedScene(id: id, name: name, bundleIDs: ["com.apple.Safari", "md.obsidian"])
        scene.layouts["desk"] = Layout(windows: [
            WindowSnapshot(bundleID: "com.apple.Safari", title: "Docs", documentURL: nil, displayID: "D",
                           normalizedFrame: CGRect(x: x, y: 0.1, width: 1.0 / 3, height: 0.7), appIndex: 0, windowNumber: 42),
        ], capturedAt: Date(timeIntervalSinceReferenceDate: 700_000_000.123_456 + x), frontmostBundleID: "com.apple.Safari")
        scene.arrangement = Arrangement(style: .mainStack, mainRatio: 0.62, gap: 7)
        return scene
    }

    private func tempFile() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "lk-undos-\(UUID().uuidString)/layout-undos.json")
    }

    /// A relaunch: the scenes as scenes.json gives them back.
    private func relaunched(_ scenes: [SavedScene]) throws -> [SavedScene] {
        try JSONDecoder().decode([SavedScene].self, from: JSONEncoder().encode(scenes))
    }

    @Test func theHistorySurvivesARelaunchAndStillStepsBack() throws {
        let url = tempFile()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let a = scene(code, x: 0.1), b = scene(code, x: 0.2), c = scene(code, x: 0.3)
        var history = LayoutUndoHistory()
        history.record(before: a, after: b, continuingRun: false)
        history.record(before: b, after: c, continuingRun: false)
        try history.save(to: url)

        let scenes = try relaunched([c])
        var loaded = LayoutUndoHistory.load(from: url, scenes: scenes)
        #expect(loaded == history)
        #expect(loaded.canRevert(scenes[0]))
        let reverted = loaded.revert(scenes[0])
        let back = try #require(reverted)
        #expect(back.layouts == b.layouts && back.arrangement == b.arrangement)
        #expect(loaded.revert(back)?.layouts == a.layouts)
    }

    @Test func aMissingOrUnreadableFileIsAnEmptyHistory() throws {
        let url = tempFile()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        #expect(LayoutUndoHistory.load(from: url, scenes: [scene(code, x: 0.1)]).entries.isEmpty)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{\"entries\": [{\"sceneID\": 3}]".utf8).write(to: url)
        #expect(LayoutUndoHistory.load(from: url, scenes: [scene(code, x: 0.1)]).entries.isEmpty)
        try Data().write(to: url)
        #expect(LayoutUndoHistory.load(from: url, scenes: [scene(code, x: 0.1)]).entries.isEmpty)
    }

    @Test func scenesThatAreGoneLoseTheirEntries() throws {
        let url = tempFile()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        var history = LayoutUndoHistory()
        history.record(before: scene(code, x: 0.1), after: scene(code, x: 0.2), continuingRun: false)
        history.record(before: scene(home, x: 0.5, name: "Home"), after: scene(home, x: 0.6, name: "Home"), continuingRun: false)
        try history.save(to: url)
        let loaded = LayoutUndoHistory.load(from: url, scenes: try relaunched([scene(home, x: 0.6, name: "Home")]))
        #expect(loaded.entries.map(\.sceneID) == [home])
    }

    @Test func aSceneChangedSinceTheUpdateIsNotOfferedAfterARelaunch() throws {
        let url = tempFile()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let a = scene(code, x: 0.1), b = scene(code, x: 0.2), c = scene(code, x: 0.3)
        var history = LayoutUndoHistory()
        history.record(before: a, after: b, continuingRun: false)
        history.record(before: b, after: c, continuingRun: false)
        try history.save(to: url)

        // Moved by hand in scenes.json, an app removed, or the arrangement changed while closed.
        var moved = c
        moved.layouts["desk"]?.windows[0].normalizedFrame.origin.x = 0.35
        var fewer = c
        fewer.bundleIDs.removeLast()
        var tidied = c
        tidied.arrangement = nil
        for changed in [moved, fewer, tidied] {
            let scenes = try relaunched([changed])
            let loaded = LayoutUndoHistory.load(from: url, scenes: scenes)
            #expect(loaded.entries.isEmpty)        // nothing behind a stale entry is reachable either
            #expect(!loaded.canRevert(scenes[0]))
        }
        // A name, note or colour isn't what an update changed: still offered.
        var renamed = c
        renamed.name = "Coding"
        renamed.colorName = "teal"
        let scenes = try relaunched([renamed])
        #expect(LayoutUndoHistory.load(from: url, scenes: scenes).canRevert(scenes[0]))
    }

    @Test func savingAnEmptyHistoryRemovesTheFile() throws {
        let url = tempFile()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        var history = LayoutUndoHistory()
        history.record(before: scene(code, x: 0.1), after: scene(code, x: 0.2), continuingRun: false)
        try history.save(to: url)
        #expect(FileManager.default.fileExists(atPath: url.path))
        _ = history.revert(scene(code, x: 0.2))
        try history.save(to: url)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        try history.save(to: url)                   // nothing there: still fine
    }

    @Test func theFileSitsBesideScenesJSON() {
        #expect(LayoutUndoHistory.defaultURL.lastPathComponent == "layout-undos.json")
        #expect(LayoutUndoHistory.defaultURL.deletingLastPathComponent() == SceneStore.defaultURL.deletingLastPathComponent())
        // Hosting the tests, that's the run's throwaway folder, never Application Support.
        #expect(LayoutUndoHistory.defaultURL.standardizedFileURL.path
            .hasPrefix(URL.temporaryDirectory.standardizedFileURL.path))
    }
}

@Suite("Learning layouts")
@MainActor
struct LearningLayoutsTests {
    private let t0 = Date(timeIntervalSinceReferenceDate: 1_000_000)

    private func window(_ bundleID: String, x: CGFloat = 0, number: CGWindowID? = nil,
                        tabs: BrowserTabs? = nil) -> WindowSnapshot {
        WindowSnapshot(bundleID: bundleID, title: "", documentURL: nil, displayID: "D",
                       normalizedFrame: CGRect(x: x, y: 0, width: 0.5, height: 0.5),
                       appIndex: 0, windowNumber: number, tabs: tabs)
    }

    private func scene(_ apps: [String], windows: [WindowSnapshot]?, front: String? = nil) -> SavedScene {
        var scene = SavedScene(name: "Work", bundleIDs: apps)
        if let windows { scene.layouts["setup"] = Layout(windows: windows, capturedAt: t0, frontmostBundleID: front) }
        return scene
    }

    // MARK: The setting

    @Test func settingIsOffByDefault() {
        let throwaway = ThrowawayDefaults(Self.self)
        let defaults = throwaway.defaults
        defer { throwaway.remove() }
        let settings = AppSettings(defaults: defaults)
        #expect(!settings.learnLayouts)
        #expect(!AppSettings.defaultLearnLayouts)
        settings.learnLayouts = true
        #expect(defaults.object(forKey: "learnLayouts") as? Bool == true)
        defaults.set(false, forKey: "learnLayouts")
        #expect(!settings.learnLayouts)
    }

    // MARK: Which moves count

    @Test func onlyTheActiveAwakeScenesAppsWithTheSettingOn() {
        let work = scene(["com.apple.Safari", "com.apple.Notes"], windows: nil)
        #expect(LearnPolicy.learns("com.apple.Safari", enabled: true, scene: work, own: "lk"))
        #expect(!LearnPolicy.learns("com.apple.Safari", enabled: false, scene: work, own: "lk"))
        #expect(!LearnPolicy.learns("com.apple.Music", enabled: true, scene: work, own: "lk"))
        #expect(!LearnPolicy.learns("com.apple.Safari", enabled: true, scene: nil, own: "lk"))
        #expect(!LearnPolicy.learns("lk", enabled: true, scene: scene(["lk"], windows: nil), own: "lk"))
        // An empty app list is no apps, never every app.
        #expect(!LearnPolicy.learns("com.apple.Safari", enabled: true, scene: scene([], windows: nil), own: "lk"))
        var asleep = work
        asleep.sleep = SleepState(since: t0, runningBundleIDs: [], displayKey: "setup",
                                  layout: Layout(windows: [], capturedAt: t0))
        #expect(!LearnPolicy.learns("com.apple.Safari", enabled: true, scene: asleep, own: "lk"))
    }

    @Test func statusLine() {
        #expect(LearnPolicy.status(sceneName: "Work") == "Learned Work's layout")
    }

    // MARK: Debounce

    @Test func aDragLearnsOnceAfterWindowsAreStill() {
        var clock = LearnClock()
        // A drag: moved events every 50 ms for a second.
        var due: Date?
        for i in 0...20 { due = clock.moved("com.apple.Safari", at: t0 + Double(i) * 0.05) }
        let lastMove = t0 + Double(20) * 0.05
        #expect(due == lastMove + LearnClock.quiet)
        #expect(clock.take(at: lastMove + 1.9) == nil)
        #expect(clock.take(at: lastMove + LearnClock.quiet) == ["com.apple.Safari"])
        // Saved once: nothing left to learn.
        #expect(clock.take(at: lastMove + 10) == nil)
        #expect(clock.dueAt == nil)
    }

    @Test func aMoveRestartsTheWait() {
        var clock = LearnClock()
        clock.moved("com.apple.Safari", at: t0)
        clock.moved("com.apple.Notes", at: t0 + 1.5)
        #expect(clock.take(at: t0 + 2) == nil)
        #expect(clock.dueAt == t0 + 3.5)
        #expect(clock.take(at: t0 + 3.5) == ["com.apple.Safari", "com.apple.Notes"])
    }

    @Test func nothingMovedNothingLearned() {
        var clock = LearnClock()
        #expect(clock.dueAt == nil)
        #expect(clock.take(at: t0 + 100) == nil)
    }

    // MARK: Setpiece's own moves

    @Test func ownMovesAreIgnoredDuringAndJustAfter() {
        var clock = LearnClock()
        clock.ownMovesBegan()
        #expect(clock.moved("com.apple.Safari", at: t0) == nil)
        clock.ownMovesEnded(at: t0 + 1)
        // Its AX events arrive late: still ignored within the settle time.
        #expect(clock.moved("com.apple.Safari", at: t0 + 1 + LearnClock.settle - 0.1) == nil)
        #expect(clock.dueAt == nil)
        // Afterwards, your own moves count again.
        let after = t0 + 1 + LearnClock.settle
        #expect(clock.moved("com.apple.Safari", at: after) == after + LearnClock.quiet)
        #expect(clock.take(at: after + LearnClock.quiet) == ["com.apple.Safari"])
    }

    @Test func aRestoreDropsWhatWasPending() {
        var clock = LearnClock()
        clock.moved("com.apple.Safari", at: t0)
        clock.ownMovesBegan()
        #expect(clock.dueAt == nil)
        clock.ownMovesEnded(at: t0 + 1)
        #expect(clock.take(at: t0 + 10) == nil)
    }

    @Test func overlappingRestoresSuppressUntilTheLastEnds() {
        var clock = LearnClock()
        clock.ownMovesBegan()           // a restore
        clock.ownMovesBegan()           // a newer one starts before the old one stops
        clock.ownMovesEnded(at: t0)     // the cancelled one stops
        #expect(clock.isSuppressed(at: t0 + 60))
        #expect(clock.moved("com.apple.Safari", at: t0 + 60) == nil)
        clock.ownMovesEnded(at: t0 + 61)
        #expect(clock.isSuppressed(at: t0 + 61 + LearnClock.settle - 0.1))
        #expect(!clock.isSuppressed(at: t0 + 61 + LearnClock.settle))
        // An extra end never goes below zero.
        clock.ownMovesEnded(at: t0 + 70)
        #expect(!clock.isSuppressed(at: t0 + 70 + LearnClock.settle))
    }

    @Test func movesComingDueWhileSuppressedAreDropped() {
        var clock = LearnClock()
        clock.moved("com.apple.Safari", at: t0)
        clock.ownMovesEnded(at: t0 + 1)   // an arrangement's settle time covers the due time
        #expect(clock.take(at: t0 + 2) == nil)
        #expect(clock.dueAt == nil)
    }

    // MARK: Merge

    @Test func mergeReplacesOnlyTheMovedAppsWindowsInPlace() {
        let saved = [window("a", x: 0), window("b", x: 0.1), window("b", x: 0.2), window("c", x: 0.3)]
        let old = scene(["a", "b", "c"], windows: saved, front: "c")
        let live = Layout(windows: [window("b", x: 0.5)], capturedAt: t0 + 5)
        let merged = LearnedLayout.merging(live, apps: ["b"], into: old, setupKey: "setup", now: t0 + 5)
        let layout = merged?.layouts["setup"]
        #expect(layout?.windows == [window("a", x: 0), window("b", x: 0.5), window("c", x: 0.3)])
        #expect(layout?.frontmostBundleID == "c")
        #expect(layout?.capturedAt == t0 + 5)
        #expect(merged?.bundleIDs == ["a", "b", "c"])
    }

    @Test func mergeKeepsAppsThatAreHiddenOrClosedNow() {
        // "a" has no readable window now (hidden, minimized, another Space): its saved
        // windows stay, and so do other apps' windows that weren't read at all.
        let saved = [window("a", x: 0), window("c", x: 0.3)]
        let old = scene(["a", "b", "c"], windows: saved)
        let live = Layout(windows: [window("b", x: 0.5)], capturedAt: t0)
        let merged = LearnedLayout.merging(live, apps: ["a", "b"], into: old, setupKey: "setup", now: t0)
        #expect(merged?.layouts["setup"]?.windows == [window("a", x: 0), window("c", x: 0.3), window("b", x: 0.5)])
    }

    @Test func mergeLearnsOnlyTheScenesApps() {
        let old = scene(["a"], windows: [window("a")])
        let live = Layout(windows: [window("z", x: 0.5)], capturedAt: t0)
        #expect(LearnedLayout.merging(live, apps: ["z"], into: old, setupKey: "setup", now: t0) == nil)
        #expect(LearnedLayout.merging(live, apps: ["z"], into: scene([], windows: nil), setupKey: "setup", now: t0) == nil)
    }

    @Test func mergeWithNothingChangedIsNil() {
        let old = scene(["a"], windows: [window("a", x: 0.2)])
        let live = Layout(windows: [window("a", x: 0.2)], capturedAt: t0 + 9)
        #expect(LearnedLayout.merging(live, apps: ["a"], into: old, setupKey: "setup", now: t0 + 9) == nil)
    }

    @Test func mergeLeavesOtherDisplaySetupsAlone() {
        var old = scene(["a"], windows: [window("a")])
        old.layouts["laptop"] = Layout(windows: [window("a", x: 0.9)], capturedAt: t0)
        let live = Layout(windows: [window("a", x: 0.4)], capturedAt: t0)
        let merged = LearnedLayout.merging(live, apps: ["a"], into: old, setupKey: "setup", now: t0)
        #expect(merged?.layouts["laptop"] == old.layouts["laptop"])
        #expect(merged?.layouts["setup"]?.windows == [window("a", x: 0.4)])
    }

    @Test func mergeStartsALayoutForANewDisplaySetup() {
        let old = scene(["a", "b"], windows: nil)
        let live = Layout(windows: [window("a"), window("b", x: 0.5)], capturedAt: t0, frontmostBundleID: "b")
        let merged = LearnedLayout.merging(live, apps: ["a", "b"], into: old, setupKey: "setup", now: t0)
        #expect(merged?.layouts["setup"] == Layout(windows: [window("a"), window("b", x: 0.5)],
                                                   capturedAt: t0, frontmostBundleID: "b"))
    }

    @Test func mergeKeepsTabsThatCouldNotBeReadAgain() {
        let tabs = BrowserTabs(urls: ["https://example.com"], activeIndex: 0)
        let old = scene(["s"], windows: [window("s", x: 0, number: 7, tabs: tabs)])
        let live = Layout(windows: [window("s", x: 0.5, number: 7)], capturedAt: t0)
        let merged = LearnedLayout.merging(live, apps: ["s"], into: old, setupKey: "setup", now: t0)
        #expect(merged?.layouts["setup"]?.windows == [window("s", x: 0.5, number: 7, tabs: tabs)])
    }
}

@Suite("Confirmation panel")
struct ConfirmPanelTests {
    @Test func returnConfirmsAndEscCancels() {
        #expect(ConfirmKey.action(keyCode: 36) == .confirm)   // Return
        #expect(ConfirmKey.action(keyCode: 76) == .confirm)   // Enter on the keypad
        #expect(ConfirmKey.action(keyCode: 53) == .cancel)    // Esc
        // Other keys do nothing (and reach the panel's buttons as usual).
        #expect(ConfirmKey.action(keyCode: 49) == nil)        // Space
        #expect(ConfirmKey.action(keyCode: 0) == nil)         // A
    }

    @Test func itSitsCentredALittleAboveTheMiddle() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = ConfirmPlacement.frame(size: CGSize(width: 280, height: 220), screen: screen)
        #expect(frame.midX == screen.midX)
        #expect(frame.midY > screen.midY)        // above the middle, where alerts go
        #expect(screen.contains(frame))
    }

    @Test func itFollowsTheScreenItIsOn() {
        // A second display to the left, with a Dock-shrunk visible frame.
        let left = CGRect(x: -1920, y: 60, width: 1920, height: 1020)
        let frame = ConfirmPlacement.frame(size: CGSize(width: 280, height: 220), screen: left)
        #expect(frame.midX == left.midX)
        #expect(left.contains(frame))
    }
}

@Suite("Sites and folders")
struct ScenePinsTests {
    private func url(_ s: String) -> URL { URL(string: s)! }
    private let downloads = URL(filePath: "/Users/ana/Downloads", directoryHint: .isDirectory)
    private let project = URL(filePath: "/Users/ana/Code/app", directoryHint: .isDirectory)

    @Test func aBareDomainBecomesHTTPS() {
        #expect(ScenePins.site(from: "figma.com") == url("https://figma.com"))
        #expect(ScenePins.site(from: "  Figma.COM/files  ") == url("https://figma.com/files"))
        #expect(ScenePins.site(from: "http://Example.com/") == url("http://example.com"))
        #expect(ScenePins.site(from: "https://linear.app/team?view=1") == url("https://linear.app/team?view=1"))
        #expect(ScenePins.site(from: "localhost:3000") == url("http://localhost:3000"))
    }

    @Test func onlyWebAddressesAreSites() {
        for text in ["", "   ", "notes", "hello world.com", "ftp://example.com", "mailto:a@b.com",
                     "file:///Users/ana", "setpiece://restore?name=Work", "javascript:alert(1)"] {
            #expect(ScenePins.site(from: text) == nil, "\(text)")
        }
    }

    @Test func pinsKnowTheirKind() {
        #expect(ScenePins.kind(of: url("https://figma.com")) == .site)
        #expect(ScenePins.kind(of: downloads) == .folder)
        #expect(ScenePins.kind(of: url("mailto:a@b.com")) == nil)
    }

    @Test func addingKeepsOrderAndSkipsDuplicates() {
        var scene = SavedScene(name: "Design", bundleIDs: [])
        scene = ScenePins.adding(url("https://figma.com"), to: scene)
        scene = ScenePins.adding(downloads, to: scene)
        scene = ScenePins.adding(url("https://linear.app"), to: scene)
        // The same site typed differently, and the same folder with a trailing slash or "..".
        scene = ScenePins.adding(url("HTTPS://FIGMA.com/"), to: scene)
        scene = ScenePins.adding(URL(filePath: "/Users/ana/Downloads/"), to: scene)
        scene = ScenePins.adding(URL(filePath: "/Users/ana/Code/../Downloads"), to: scene)
        #expect(scene.pins?.map(ScenePins.key) == ["site:https://figma.com", "folder:/Users/ana/Downloads",
                                                   "site:https://linear.app"])
        #expect(ScenePins.sites(in: scene) == [url("https://figma.com"), url("https://linear.app")])
        #expect(ScenePins.folders(in: scene).map { ScenePins.path(of: $0) } == ["/Users/ana/Downloads"])
        // Not a site or folder: unchanged.
        #expect(ScenePins.adding(url("mailto:a@b.com"), to: scene) == scene)
    }

    @Test func removingTakesOutOnlyThatPin() {
        var scene = SavedScene(name: "Design", bundleIDs: ["com.figma.Desktop"])
        for pin in [url("https://figma.com"), downloads, project] { scene = ScenePins.adding(pin, to: scene) }
        let removed = ScenePins.removing(URL(filePath: "/Users/ana/Downloads/"), from: scene)
        #expect(removed.pins?.map(ScenePins.key) == ["site:https://figma.com", "folder:/Users/ana/Code/app"])
        #expect(removed.bundleIDs == ["com.figma.Desktop"])
        // Removing what isn't there changes nothing; removing the last pin leaves nil, as an older scene has.
        #expect(ScenePins.removing(url("https://other.com"), from: removed) == removed)
        var empty = ScenePins.removing(url("https://figma.com"), from: removed)
        empty = ScenePins.removing(project, from: empty)
        #expect(empty.pins == nil)
    }

    @Test func addingASiteRecordsItsDomainForSuggestions() {
        var scene = SavedScene(name: "Design", bundleIDs: [])
        scene.sites = ["dribbble.com"]
        scene = ScenePins.adding(url("https://www.figma.com/files/recent"), to: scene)
        scene = ScenePins.adding(url("https://figma.com/community"), to: scene)
        scene = ScenePins.adding(downloads, to: scene)
        #expect(scene.sites == ["dribbble.com", "figma.com"])   // once, without www.
        #expect(scene.contains(.site(domain: "figma.com")))
        #expect(scene.contains(.site(domain: "help.figma.com")))
    }

    @Test func removingASiteDropsItsDomainOnlyWhenNothingElseNeedsIt() {
        var scene = SavedScene(name: "Design", bundleIDs: [])
        scene.sites = ["dribbble.com"]
        scene = ScenePins.adding(url("https://figma.com/files"), to: scene)
        scene = ScenePins.adding(url("https://figma.com/community"), to: scene)
        scene = ScenePins.removing(url("https://figma.com/files"), from: scene)
        #expect(scene.sites == ["dribbble.com", "figma.com"])   // the other Figma pin still needs it
        scene = ScenePins.removing(url("https://figma.com/community"), from: scene)
        #expect(scene.sites == ["dribbble.com"])                // a site from suggestions stays
        #expect(!scene.contains(.site(domain: "figma.com")))
        // Removing a folder never touches sites.
        var withFolder = ScenePins.adding(downloads, to: scene)
        withFolder = ScenePins.removing(downloads, from: withFolder)
        #expect(withFolder.sites == ["dribbble.com"])
        // The last domain going leaves nil.
        var only = ScenePins.adding(url("https://linear.app"), to: SavedScene(name: "S", bundleIDs: []))
        only = ScenePins.removing(url("https://linear.app"), from: only)
        #expect(only.sites == nil)
    }

    @Test func olderScenesWithoutPinsDecode() throws {
        let old = #"{"id":"6B1C9B3E-5A4E-4F1B-9D7C-1F2E3D4C5B6A","name":"Old","bundleIDs":["com.apple.Safari"],"layouts":{},"sites":["figma.com"]}"#
        let decoded = try JSONDecoder().decode(SavedScene.self, from: Data(old.utf8))
        #expect(decoded.pins == nil)
        #expect(ScenePins.sites(in: decoded).isEmpty && ScenePins.folders(in: decoded).isEmpty)
        #expect(decoded.sites == ["figma.com"])
        // And pins survive a round trip, in order.
        var scene = ScenePins.adding(url("https://figma.com"), to: decoded)
        scene = ScenePins.adding(downloads, to: scene)
        let again = try JSONDecoder().decode(SavedScene.self, from: JSONEncoder().encode(scene))
        #expect(again == scene)
        #expect(again.pins?.map(ScenePins.key) == ["site:https://figma.com", "folder:/Users/ana/Downloads"])
    }

    @Test func pinsHaveTheirOwnCapAfterTheApps() {
        let apps = (0..<10).map { "app\($0)" }
        var scene = SavedScene(name: "Big", bundleIDs: apps + ["quit"])
        let pins = (0..<8).map { url("https://site\($0).com") }
        for pin in pins { scene = ScenePins.adding(pin, to: scene) }
        let row = SceneBarApps.row(in: scene, running: Set(apps), isInstalled: { _ in true },
                                   maxIcons: 8, maxPins: 6)
        // Apps keep all 8 slots; pins don't take any of them.
        #expect(row.icons.count == 8 && row.more.count == 2)
        #expect(row.quit == ["quit"])
        // The first 6 pins in the order added show; the rest go to +N.
        #expect(row.pins == Array(pins.prefix(6)))
        #expect(row.morePins == Array(pins.suffix(2)))
        #expect(row.moreCount == 2 + 1 + 2)
        #expect(SceneBarApps.moreHelp(more: 2, quit: 1, pins: 2) == "2 more apps, 1 not running, 2 more sites and folders")
        #expect(SceneBarApps.moreHelp(more: 0, quit: 0, pins: 1) == "1 more site or folder")
    }

    @Test func aSceneWithOnlyPinsHasNoMoreButton() {
        var scene = SavedScene(name: "Reading", bundleIDs: [])
        scene = ScenePins.adding(url("https://news.ycombinator.com"), to: scene)
        scene = ScenePins.adding(downloads, to: scene)
        let row = SceneBarApps.row(in: scene, running: [], isInstalled: { _ in true }, maxIcons: 8)
        #expect(row.icons.isEmpty)
        #expect(row.pins.count == 2 && row.morePins.isEmpty)
        #expect(row.moreCount == 0)
        // Pins never depend on running apps.
        #expect(SceneBarApps.row(in: scene, running: ["x"], isInstalled: { _ in true }, maxIcons: 8).pins == row.pins)
    }

    @Test func aFolderThatMovedIsMissing() {
        let exists: Set<String> = ["/Users/ana/Code/app"]
        let fileExists = { (path: String) in exists.contains(path) }
        #expect(!ScenePins.isMissing(project, fileExists: fileExists))
        #expect(ScenePins.isMissing(downloads, fileExists: fileExists))
        #expect(!ScenePins.isMissing(url("https://figma.com"), fileExists: { _ in false }))   // sites never are
        let help = ScenePins.help(downloads, missing: true, home: "/Users/ana")
        #expect(help.contains("Downloads isn't where it was") && help.contains("~/Downloads"))
        #expect(ScenePins.help(project, missing: false, home: "/Users/ana") == "~/Code/app")
        #expect(ScenePins.help(url("https://figma.com/files"), missing: false) == "https://figma.com/files")
        #expect(ScenePins.movedMessage(downloads, sceneName: "Work")
                == "Downloads isn't where it was. Choose where it is now, or right-click it in the dock to remove it from Work.")
    }

    @Test func aMovedFolderIsPointedAtItsNewPlaceInPlace() {
        var scene = SavedScene(name: "Work", bundleIDs: [])
        for pin in [url("https://figma.com"), downloads, project] { scene = ScenePins.adding(pin, to: scene) }
        let moved = URL(filePath: "/Volumes/Archive/Downloads")
        let updated = ScenePins.replacing(downloads, with: moved, in: scene)
        #expect(updated.pins?.map(ScenePins.key)
                == ["site:https://figma.com", "folder:/Volumes/Archive/Downloads", "folder:/Users/ana/Code/app"])
        // Pointing it at a folder already pinned just drops the old pin.
        #expect(ScenePins.replacing(downloads, with: project, in: scene).pins?.count == 2)
        // An unknown pin changes nothing.
        #expect(ScenePins.replacing(url("https://other.com"), with: moved, in: scene) == scene)
    }

    @Test func dropsTakeFoldersAndWebAddresses() {
        let isDirectory = { (u: URL) in u.path(percentEncoded: false).hasPrefix("/Users/ana/Code") }
        #expect(ScenePins.dropped(project, isDirectory: isDirectory).map(ScenePins.key) == "folder:/Users/ana/Code/app")
        #expect(ScenePins.dropped(URL(filePath: "/Users/ana/notes.txt"), isDirectory: isDirectory) == nil)
        #expect(ScenePins.dropped(url("https://Figma.com/"), isDirectory: isDirectory) == url("https://figma.com"))
        #expect(ScenePins.dropped(url("mailto:a@b.com"), isDirectory: isDirectory) == nil)
    }

    @Test func namesAndLocalIcons() {
        #expect(ScenePins.name(url("https://www.figma.com")) == "figma.com")
        #expect(ScenePins.name(url("https://example.org/docs/start")) == "example.org/docs/start")
        #expect(ScenePins.name(downloads) == "Downloads")
        #expect(ScenePins.initial(url("https://www.figma.com")) == "F")
        #expect(ScenePins.initial(url("https://37signals.com")) == "3")
        // A site keeps its colour: the same hue for the same domain, www or not.
        #expect(ScenePins.hue(url("https://figma.com")) == ScenePins.hue(url("https://www.figma.com/files")))
        let hue = ScenePins.hue(url("https://linear.app"))
        #expect(hue >= 0 && hue < 1)
    }

    @Test func theFrontBrowserIsTheFrontmostOne() {
        let running: Set<String> = ["com.apple.Safari", "com.google.Chrome", "com.apple.finder"]
        #expect(FrontItems.browser(frontToBack: ["com.apple.Terminal", "com.google.Chrome", "com.apple.Safari"],
                                   running: running) == .chrome)
        // Finder isn't a browser; with no browser window on screen, a running browser still counts.
        #expect(FrontItems.browser(frontToBack: ["com.apple.finder"], running: running) == .safari)
        #expect(FrontItems.browser(frontToBack: [], running: ["com.apple.finder"]) == nil)
        #expect(FrontItems.frontTabScript(.safari).contains("current tab of front window"))
        #expect(FrontItems.frontTabScript(.arc).contains("active tab of front window"))
    }
}
