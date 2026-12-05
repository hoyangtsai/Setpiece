import AppKit
import ApplicationServices
import CoreGraphics
import OSLog

private let log = Logger(subsystem: "dev.layoutkeeper.LayoutKeeper", category: "arrange")

// MARK: Model

/// A self-tidying layout for a scene: instead of saved frames, the scene's windows on
/// each display are laid out by `style`. Everything an editor might adjust is here.
struct Arrangement: Codable, Equatable, Sendable {
    enum Style: String, Codable, CaseIterable, Sendable {
        /// The main window on the left at `mainRatio` of the width, the rest stacked on the right.
        case mainStack = "main-stack"
        /// Equal columns, left to right.
        case columns
        /// The main window centred at `mainRatio` of the width, the rest down the sides.
        case center
        /// Two rows: up to four windows in quarters, more in extra columns.
        case quarters

        var title: String {
            switch self {
            case .mainStack: "Main & Stack"
            case .columns: "Columns"
            case .center: "Center Stage"
            case .quarters: "Quarters"
            }
        }

        /// Styles with a main slot put the window in front there.
        var promotesFront: Bool { self == .mainStack || self == .center }
    }

    var style: Style
    /// Main & stack: the main window's share of the width. Center stage: the centre window's.
    var mainRatio: Double
    /// Points between windows and around the edge of the display's visible frame.
    var gap: Double

    static let defaultRatio = 0.6
    static let defaultGap = 8.0
    static let ratioRange = 0.2...0.8
    static let gapRange = 0.0...64.0

    init(style: Style, mainRatio: Double = Arrangement.defaultRatio, gap: Double = Arrangement.defaultGap) {
        self.style = style
        self.mainRatio = mainRatio
        self.gap = gap
    }

    /// Ratio and gap are optional in JSON, so a hand-written `{"style":"columns"}` decodes.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        style = try c.decode(Style.self, forKey: .style)
        mainRatio = try c.decodeIfPresent(Double.self, forKey: .mainRatio) ?? Self.defaultRatio
        gap = try c.decodeIfPresent(Double.self, forKey: .gap) ?? Self.defaultGap
    }

    /// Ratio and gap clamped to what the geometry accepts.
    var clamped: Arrangement {
        Arrangement(style: style,
                    mainRatio: min(max(mainRatio.isFinite ? mainRatio : Self.defaultRatio, Self.ratioRange.lowerBound), Self.ratioRange.upperBound),
                    gap: min(max(gap.isFinite ? gap : Self.defaultGap, Self.gapRange.lowerBound), Self.gapRange.upperBound))
    }

    /// `style=` in `setpiece://arrange`: a style's raw value, or "none" (nil inside the result).
    static func parse(style: String) -> Style?? {
        if style == "none" { return .some(nil) }
        return Style(rawValue: style).map { .some($0) }
    }
}

extension SavedScene {
    /// The arrangement for windows on one display, nil for saved frames. Today one
    /// arrangement covers every display; a per-display editor would answer here.
    func arrangement(forDisplay displayID: String) -> Arrangement? {
        arrangement
    }
}

// MARK: Geometry

/// Pure: (arrangement, window count, visible frame) → frames, in slot order.
/// Slot 0 is the main window (left, centre or top-left).
enum ArrangementGeometry {
    /// Tiles never get smaller than this; when they would, windows overlap like
    /// fanned cards instead, still inside the visible frame.
    static let minimumSize = CGSize(width: 240, height: 160)

    static func frames(_ arrangement: Arrangement, count: Int, in visible: CGRect,
                       minimum: CGSize = minimumSize) -> [CGRect] {
        let a = arrangement.clamped
        return frames(style: a.style, count: count, in: visible, gap: a.gap, mainRatio: a.mainRatio, minimum: minimum)
    }

    static func frames(style: Arrangement.Style, count: Int, in visible: CGRect, gap: Double,
                       mainRatio: Double, minimum: CGSize = minimumSize) -> [CGRect] {
        guard count > 0, visible.width > 0, visible.height > 0 else { return [] }
        let g = CGFloat(max(0, gap).rounded())
        var area = inward(visible.insetBy(dx: g, dy: g))
        if area.isNull || area.width < 1 || area.height < 1 { area = inward(visible) }
        let ratio = CGFloat(min(max(mainRatio, Arrangement.ratioRange.lowerBound), Arrangement.ratioRange.upperBound))
        let minW = min(minimum.width, area.width), minH = min(minimum.height, area.height)

        switch style {
        case .columns:
            return split(area.minX, area.width, count: count, gap: g, minimum: minW)
                .map { CGRect(x: $0.origin, y: area.minY, width: $0.size, height: area.height) }

        case .mainStack:
            if count == 1 { return [area] }
            let usable = area.width - g
            var mainW = (usable * ratio).rounded()
            if usable >= 2 * minW { mainW = min(max(mainW, minW), usable - minW) }
            let stackX = area.minX + mainW + g
            let main = CGRect(x: area.minX, y: area.minY, width: mainW, height: area.height)
            return [main] + split(area.minY, area.height, count: count - 1, gap: g, minimum: minH)
                .map { CGRect(x: stackX, y: $0.origin, width: area.maxX - stackX, height: $0.size) }

        case .center:
            var centerW = (area.width * ratio).rounded()
            if count > 1 {
                // Leave room for the sides when the display allows it.
                let maxCenter = area.width - 2 * (minW + g)
                if centerW > maxCenter { centerW = max(maxCenter, minW) }
            }
            let centerX = area.minX + ((area.width - centerW) / 2).rounded(.down)
            let center = CGRect(x: centerX, y: area.minY, width: centerW, height: area.height)
            guard count > 1 else { return [center] }
            var sideW = ((area.width - centerW) / 2 - g).rounded(.down)
            if sideW < minW { sideW = minW }   // too narrow: the sides tuck under the centre
            // The others alternate left, right, left…; each side stacks top to bottom.
            let others = Array(1..<count)
            let left = others.enumerated().filter { $0.offset % 2 == 0 }.map(\.element)
            let right = others.enumerated().filter { $0.offset % 2 == 1 }.map(\.element)
            var out = Array(repeating: CGRect.zero, count: count)
            out[0] = center
            for (slots, x) in [(left, area.minX), (right, area.maxX - sideW)] {
                for (slot, row) in zip(slots, split(area.minY, area.height, count: slots.count, gap: g, minimum: minH)) {
                    out[slot] = CGRect(x: x, y: row.origin, width: sideW, height: row.size)
                }
            }
            return out

        case .quarters:
            if count == 1 { return [area] }
            if count == 2 { return frames(style: .columns, count: 2, in: visible, gap: gap, mainRatio: mainRatio, minimum: minimum) }
            // Two rows, filled column by column; with an odd count the first column
            // holds one window at full height (three: a left half and two right quarters).
            let columns = (count + 1) / 2
            let xs = split(area.minX, area.width, count: columns, gap: g, minimum: minW)
            let ys = split(area.minY, area.height, count: 2, gap: g, minimum: minH)
            var out: [CGRect] = []
            for (c, col) in xs.enumerated() {
                if c == 0, count % 2 == 1 {
                    out.append(CGRect(x: col.origin, y: area.minY, width: col.size, height: area.height))
                } else {
                    for row in ys { out.append(CGRect(x: col.origin, y: row.origin, width: col.size, height: row.size)) }
                }
            }
            return out
        }
    }

    /// `count` segments of `length` from `start` with `gap` between them, on whole
    /// points, ending exactly at `start + length`. When segments would be shorter
    /// than `minimum` they keep `minimum` and overlap evenly instead.
    static func split(_ start: CGFloat, _ length: CGFloat, count: Int, gap: CGFloat,
                      minimum: CGFloat) -> [(origin: CGFloat, size: CGFloat)] {
        guard count > 0 else { return [] }
        if count == 1 { return [(start, length)] }
        let n = CGFloat(count)
        let natural = (length - gap * (n - 1)) / n
        if natural >= minimum {
            return (0..<count).map { i in
                let a = (CGFloat(i) * (length + gap) / n).rounded(.down)
                let b = i == count - 1 ? length : (CGFloat(i + 1) * (length + gap) / n).rounded(.down) - gap
                return (start + a, b - a)
            }
        }
        let size = min(minimum, length)
        let step = (length - size) / (n - 1)
        return (0..<count).map { (start + (CGFloat($0) * step).rounded(.down), size) }
    }

    /// The largest whole-point rect inside `r`.
    static func inward(_ r: CGRect) -> CGRect {
        guard !r.isNull else { return r }
        let x = r.minX.rounded(.up), y = r.minY.rounded(.up)
        return CGRect(x: x, y: y, width: max(0, r.maxX.rounded(.down) - x), height: max(0, r.maxY.rounded(.down) - y))
    }
}

// MARK: Order and planning

/// Which window goes in which slot.
///
/// Windows keep the order they had at the last arrangement (on restore: the saved
/// layout's left-to-right order); windows new since then go after them, in the
/// order their apps list them. Main & stack and Center stage then move the window
/// in front (the one you used last, or the one that just opened) to slot 0.
enum ArrangementOrder {
    static func order<ID: Hashable>(_ current: [ID], previous: [ID], front: ID?) -> [ID] {
        let present = Set(current)
        var seen = Set<ID>()
        var out = previous.filter { present.contains($0) && seen.insert($0).inserted }
        out += current.filter { seen.insert($0).inserted }
        if let front, let i = out.firstIndex(of: front), i > 0 {
            out.remove(at: i)
            out.insert(front, at: 0)
        }
        return out
    }

    /// Restore's starting order: saved windows left to right, then top to bottom.
    static func savedOrder(_ windows: [WindowSnapshot]) -> [Int] {
        windows.indices.sorted { a, b in
            let fa = windows[a].normalizedFrame, fb = windows[b].normalizedFrame
            if abs(fa.minX - fb.minX) > 0.01 { return fa.minX < fb.minX }
            if abs(fa.minY - fb.minY) > 0.01 { return fa.minY < fb.minY }
            return a < b
        }
    }
}

struct ArrangeItem<ID: Hashable> {
    var id: ID
    /// Where the window is now.
    var frame: CGRect
    /// The display it belongs on (restore: its saved display); nil means the one it's on.
    var display: String? = nil
}

struct DisplayArrangement<ID: Hashable> {
    struct Slot {
        var id: ID
        var frame: CGRect
    }
    var displayID: String
    var arrangement: Arrangement
    var slots: [Slot]
}

enum ArrangementPlanner {
    static func display<ID>(of item: ArrangeItem<ID>, in displays: [Display]) -> String? {
        if let d = item.display, displays.contains(where: { $0.id == d }) { return d }
        return DisplaySetup.display(for: item.frame, in: displays)?.id
    }

    /// Which windows are on which display.
    static func membership<ID>(_ items: [ArrangeItem<ID>], displays: [Display]) -> [String: Set<ID>] {
        var out: [String: Set<ID>] = [:]
        for item in items {
            if let d = display(of: item, in: displays) { out[d, default: []].insert(item.id) }
        }
        return out
    }

    /// Frames for every display that has an arrangement (and is in `only`, when given).
    /// - Parameter frontToBack: window IDs front to back; the first one on a display
    ///   is its main window for styles that promote one.
    static func plan<ID>(_ items: [ArrangeItem<ID>], displays: [Display],
                         arrangement: (String) -> Arrangement?, previous: [ID], frontToBack: [ID],
                         only: Set<String>? = nil,
                         minimum: CGSize = ArrangementGeometry.minimumSize) -> [DisplayArrangement<ID>] {
        var groups: [String: [ID]] = [:]
        for item in items {
            if let d = display(of: item, in: displays) { groups[d, default: []].append(item.id) }
        }
        return displays.compactMap { display in
            guard only?.contains(display.id) ?? true, let a = arrangement(display.id),
                  let ids = groups[display.id], !ids.isEmpty else { return nil }
            let here = Set(ids)
            let front = a.style.promotesFront ? frontToBack.first(where: { here.contains($0) }) : nil
            let ordered = ArrangementOrder.order(ids, previous: previous, front: front)
            let frames = ArrangementGeometry.frames(a, count: ordered.count, in: display.visibleFrame, minimum: minimum)
            return DisplayArrangement(displayID: display.id, arrangement: a,
                                      slots: zip(ordered, frames).map { .init(id: $0, frame: $1) })
        }
    }

    /// Arranged displays whose set of windows changed: a window opened, closed,
    /// was (un)minimized or (un)hidden, or was moved there from another display.
    /// No baseline yet (`before` nil) means nothing to tidy: record one first.
    static func displaysToTidy<ID>(before: [String: Set<ID>]?, now: [String: Set<ID>],
                                   arranged: Set<String>) -> Set<String> {
        guard let before else { return [] }
        return arranged.filter { (before[$0] ?? []) != (now[$0] ?? []) }
    }

    /// "+1 −0" for the report.
    static func change<ID>(before: Set<ID>?, now: Set<ID>?) -> String {
        let b = before ?? [], n = now ?? []
        return "+\(n.subtracting(b).count) −\(b.subtracting(n).count) windows"
    }
}

/// Bursts of window events (an app opening five windows) tidy once: each event
/// restarts a short quiet period, but a tidy never waits longer than `maxWait`
/// after the first event of the burst.
enum TidyDebounce {
    static let quiet: Duration = .milliseconds(400)
    static let maxWait: Duration = .milliseconds(1500)

    static func delay(sinceFirstEvent elapsed: Duration) -> Duration {
        max(.zero, min(quiet, maxWait - elapsed))
    }
}

// MARK: Reports

/// One display's arrangement, for last-run.json.
struct ArrangeResult: Codable, Sendable, Equatable {
    struct Window: Codable, Sendable, Equatable {
        var window: String
        var target: CGRect
        var after: CGRect?
        var plan: FramePlan
    }
    var display: String
    var style: String
    /// Slot order: the first is the main window.
    var windows: [Window]
    var moved: Int
    var unchanged: Int
    /// For a tidy: what changed on the display ("+1 −0 windows").
    var reason: String?
}

// MARK: Applying

extension LayoutEngine {
    struct ArrangeOutcome {
        var results: [ArrangeResult] = []
        var windows: [WindowResult] = []
        /// Slot order of everything arranged, then earlier order for the rest.
        var order: [AXUIElement] = []
        var membership: [String: Set<AXUIElement>] = [:]
    }

    /// Standard, non-minimized windows of the scene's running apps, unhidden ones
    /// unless `includeHidden` (restore has just unhidden them, and `isHidden` lags).
    /// Never any other app's: a scene with no apps has nothing to arrange.
    func arrangeableWindows(_ scene: SavedScene, includeHidden: Bool = false) -> [LiveWindow] {
        guard !scene.bundleIDs.isEmpty else { return [] }
        return runningApps(scene.bundleIDs)
            .filter { includeHidden || !$0.isHidden }
            .flatMap { LiveWindows.of($0) }
            .filter { !$0.element.isMinimized }
    }

    func membership(of windows: [LiveWindow], displays: [Display]) -> [String: Set<AXUIElement>] {
        ArrangementPlanner.membership(windows.map { ArrangeItem(id: $0.element, frame: $0.frame) }, displays: displays)
    }

    /// The windows' elements front to back, by window-server order; windows the
    /// window server couldn't be paired with are left out.
    func frontToBack(_ windows: [LiveWindow]) -> [AXUIElement] {
        let rank = Dictionary(WindowServer.frontToBackWindowNumbers().enumerated().map { ($1, $0) },
                              uniquingKeysWith: { a, _ in a })
        return windows.compactMap { w in w.windowNumber.flatMap { rank[$0] }.map { ($0, w.element) } }
            .sorted { $0.0 < $1.0 }.map(\.1)
    }

    /// Lays out `windows` on each display that has an arrangement (limited to `only`).
    func arrange(_ scene: SavedScene, windows: [LiveWindow], displays: [Display],
                 assigned: [AXUIElement: String] = [:], previous: [AXUIElement], frontToBack: [AXUIElement],
                 only: Set<String>? = nil, matchedBy: [AXUIElement: String] = [:],
                 reasons: [String: String] = [:]) -> ArrangeOutcome {
        movingWindows(true)
        defer { movingWindows(false) }
        let items = windows.map { ArrangeItem(id: $0.element, frame: $0.frame, display: assigned[$0.element]) }
        let plans = ArrangementPlanner.plan(items, displays: displays,
                                            arrangement: { scene.arrangement(forDisplay: $0) },
                                            previous: previous, frontToBack: frontToBack, only: only)
        var byElement: [AXUIElement: LiveWindow] = [:]
        for w in windows where byElement[w.element] == nil { byElement[w.element] = w }
        var names: [String: String] = [:]
        func appName(_ id: String) -> String {
            if let n = names[id] { return n }
            let n = NSRunningApplication.runningApplications(withBundleIdentifier: id).first?.localizedName ?? id
            names[id] = n
            return n
        }
        var outcome = ArrangeOutcome()
        for plan in plans {
            var result = ArrangeResult(display: plan.displayID, style: plan.arrangement.style.rawValue,
                                       windows: [], moved: 0, unchanged: 0, reason: reasons[plan.displayID])
            for (i, slot) in plan.slots.enumerated() {
                guard let w = byElement[slot.id] else { continue }
                let framePlan = FrameSetter.apply(slot.frame, to: w.element)
                let after = w.element.frame
                if framePlan == .none { result.unchanged += 1 } else { result.moved += 1 }
                result.windows.append(.init(window: "\(appName(w.bundleID)): \(w.title)", target: slot.frame,
                                            after: after, plan: framePlan))
                outcome.windows.append(WindowResult(
                    app: appName(w.bundleID), title: w.title,
                    matchedBy: matchedBy[w.element] ?? "not in the saved layout",
                    plan: framePlan, before: w.frame, target: slot.frame, after: after,
                    arranged: "\(plan.arrangement.style.rawValue) \(i + 1)/\(plan.slots.count)"))
            }
            outcome.results.append(result)
        }
        let arranged = plans.flatMap { $0.slots.map(\.id) }
        let done = Set(arranged)
        outcome.order = arranged + previous.filter { !done.contains($0) }
        outcome.membership = ArrangementPlanner.membership(items, displays: displays)
        let summary = outcome.results.map { "\($0.style) on \($0.display): \($0.windows.count)" }
        log.info("arranged \(scene.name, privacy: .public): \(summary, privacy: .public)")
        return outcome
    }
}

// MARK: Self-tidying

/// Keeps the active scene's arrangement tidy. While the active scene has an
/// arrangement, a window of one of its apps opening, closing, minimizing,
/// un-minimizing, its app hiding, unhiding or quitting re-tidies that window's
/// display, after `TidyDebounce`. Only the scene's own apps' windows move.
///
/// Moving or resizing a window by hand is left alone: nothing watches moves, so it
/// stays put until the next open or close on its display re-tidies it. A window
/// dragged to another display joins that display's arrangement then.
@MainActor
final class SceneTidier {
    private let engine: LayoutEngine
    /// The active scene, read fresh each time.
    var activeScene: () -> SavedScene? = { nil }
    /// Each automatic tidy, for last-run.json.
    var onTidy: ((SavedScene, [ArrangeResult]) -> Void)?

    private var sceneID: SavedScene.ID?
    private var order: [AXUIElement] = []
    /// Windows per display at the last arrangement; nil until a baseline is taken.
    private var membership: [String: Set<AXUIElement>]?
    private var suspended = false
    private var pending: Task<Void, Never>?
    private var burstStart: ContinuousClock.Instant?
    private let closes = CloseWatcher()
    private var workspaceTokens: [NSObjectProtocol] = []

    init(engine: LayoutEngine) {
        self.engine = engine
        closes.onClose = { [weak self] in self?.schedule() }
        let center = NSWorkspace.shared.notificationCenter
        workspaceTokens = [NSWorkspace.didTerminateApplicationNotification,
                           NSWorkspace.didHideApplicationNotification,
                           NSWorkspace.didUnhideApplicationNotification].map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                let id = app?.bundleIdentifier, pid = app?.processIdentifier
                let quit = name == NSWorkspace.didTerminateApplicationNotification
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if quit, let pid { self.closes.forget(pid) }
                    // A quit app's bundle ID can read back nil; checking is cheap, so check anyway.
                    if quit, id == nil { self.schedule() } else { self.appChanged(id) }
                }
            }
        }
    }

    /// A restore is under way: it arranges by itself, so tidying waits.
    func suspend() {
        suspended = true
        pending?.cancel()
        pending = nil
        burstStart = nil
    }

    /// Back to watching with a fresh baseline, without moving anything.
    func resume() {
        suspended = false
        membership = nil
        if let scene = activeScene() { baseline(scene) }
    }

    /// A restore of `scene` finished; `order` is the slot order it arranged in.
    func begin(_ scene: SavedScene, order: [AXUIElement]) {
        suspended = false
        sceneID = scene.id
        self.order = order
        membership = nil
        baseline(scene)
    }

    /// From `WindowObserver`: created, (de)miniaturized, focus changed.
    func windowEvent(pid: pid_t) {
        guard let id = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier else { return }
        appChanged(id)
    }

    private func appChanged(_ bundleID: String?) {
        guard !suspended, let bundleID, let scene = activeScene(), scene.arrangement != nil,
              scene.bundleIDs.contains(bundleID) else { return }
        schedule()
    }

    private func schedule() {
        guard !suspended else { return }
        let now = ContinuousClock.now
        let start = burstStart ?? now
        burstStart = start
        let delay = TidyDebounce.delay(sinceFirstEvent: now - start)
        pending?.cancel()
        pending = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.burstStart = nil
            self.pending = nil
            self.check()
        }
    }

    /// Re-tidies the displays whose windows changed since the last arrangement.
    private func check() {
        guard !suspended, AX.isTrusted, let scene = activeScene(), scene.sleep == nil,
              scene.arrangement != nil else { return }
        if scene.id != sceneID {
            sceneID = scene.id
            order = []
            membership = nil
        }
        let displays = DisplaySetup.current()
        let windows = engine.arrangeableWindows(scene)
        let now = engine.membership(of: windows, displays: displays)
        let arranged = Set(displays.map(\.id).filter { scene.arrangement(forDisplay: $0) != nil })
        let changed = ArrangementPlanner.displaysToTidy(before: membership, now: now, arranged: arranged)
        guard !changed.isEmpty else {
            if membership == nil { record(now, windows: windows) }
            return
        }
        var reasons: [String: String] = [:]
        for d in changed { reasons[d] = ArrangementPlanner.change(before: membership?[d], now: now[d]) }
        let outcome = engine.arrange(scene, windows: windows, displays: displays, previous: order,
                                     frontToBack: engine.frontToBack(windows), only: changed, reasons: reasons)
        order = outcome.order
        record(outcome.membership, windows: windows)
        onTidy?(scene, outcome.results)
    }

    /// Arranges every display of `scene` now (menu Tidy Now, or a new arrangement
    /// on the active scene).
    @discardableResult
    func tidyNow(_ scene: SavedScene) -> [ArrangeResult] {
        pending?.cancel()
        pending = nil
        burstStart = nil
        if scene.id != sceneID {
            sceneID = scene.id
            order = []
        }
        let displays = DisplaySetup.current()
        let windows = engine.arrangeableWindows(scene)
        let outcome = engine.arrange(scene, windows: windows, displays: displays, previous: order,
                                     frontToBack: engine.frontToBack(windows))
        order = outcome.order
        record(outcome.membership, windows: windows)
        return outcome.results
    }

    private func baseline(_ scene: SavedScene) {
        guard scene.arrangement != nil, AX.isTrusted else { return }
        let windows = engine.arrangeableWindows(scene)
        record(engine.membership(of: windows, displays: DisplaySetup.current()), windows: windows)
    }

    private func record(_ now: [String: Set<AXUIElement>], windows: [LiveWindow]) {
        membership = now
        for w in windows { closes.watch(w.element) }
    }
}

/// Window-closed events. AX posts `AXUIElementDestroyed` per element, so each
/// window the tidier has seen is registered on its own.
@MainActor
final class CloseWatcher {
    var onClose: (() -> Void)?
    private var observers: [pid_t: AXObserver] = [:]

    func watch(_ window: AXUIElement) {
        var pid: pid_t = 0
        guard AXUIElementGetPid(window, &pid) == .success else { return }
        if NSRunningApplication(processIdentifier: pid) == nil {
            observers.removeValue(forKey: pid)
            return
        }
        let observer: AXObserver
        if let existing = observers[pid] {
            observer = existing
        } else {
            var created: AXObserver?
            guard AXObserverCreate(pid, closeWatcherCallback, &created) == .success, let created else { return }
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .defaultMode)
            observers[pid] = created
            observer = created
        }
        // Already registered comes back as an error, harmlessly.
        AXObserverAddNotification(observer, window, kAXUIElementDestroyedNotification as CFString,
                                  Unmanaged.passUnretained(self).toOpaque())
    }

    func forget(_ pid: pid_t) {
        guard let observer = observers.removeValue(forKey: pid) else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
    }

    fileprivate func closed() { onClose?() }
}

private func closeWatcherCallback(_ observer: AXObserver, _ element: AXUIElement,
                                  _ notification: CFString, _ refcon: UnsafeMutableRawPointer?) {
    guard let refcon else { return }
    let address = UInt(bitPattern: refcon)
    MainActor.assumeIsolated {
        guard let pointer = UnsafeMutableRawPointer(bitPattern: address) else { return }
        Unmanaged<CloseWatcher>.fromOpaque(pointer).takeUnretainedValue().closed()
    }
}
