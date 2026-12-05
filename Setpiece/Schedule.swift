import AppKit
import OSLog
import SwiftUI

private let scheduleLog = Logger(subsystem: "dev.layoutkeeper.LayoutKeeper", category: "schedule")

/// A day of the week, saved as "mon", "tue", … (the same words the URL takes).
enum Weekday: String, Codable, CaseIterable, Comparable, Sendable {
    // Monday first: the order menus and summaries use.
    case mon, tue, wed, thu, fri, sat, sun

    /// `Calendar`'s weekday number: 1 is Sunday.
    var calendarWeekday: Int {
        switch self {
        case .sun: 1
        case .mon: 2
        case .tue: 3
        case .wed: 4
        case .thu: 5
        case .fri: 6
        case .sat: 7
        }
    }

    init?(calendarWeekday n: Int) {
        guard let day = Weekday.allCases.first(where: { $0.calendarWeekday == n }) else { return nil }
        self = day
    }

    var shortName: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
    var name: String {
        switch self {
        case .mon: "Monday"
        case .tue: "Tuesday"
        case .wed: "Wednesday"
        case .thu: "Thursday"
        case .fri: "Friday"
        case .sat: "Saturday"
        case .sun: "Sunday"
        }
    }

    static func < (a: Weekday, b: Weekday) -> Bool {
        allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)!
    }

    static let weekdays: Set<Weekday> = [.mon, .tue, .wed, .thu, .fri]
    static let weekend: Set<Weekday> = [.sat, .sun]

    /// "mon,tue,fri", "weekdays", "weekends", "daily" / "every"; nil for anything else.
    static func parse(_ text: String) -> Set<Weekday>? {
        var days: Set<Weekday> = []
        for part in text.lowercased().split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            switch part {
            case "weekdays": days.formUnion(weekdays)
            case "weekends", "weekend": days.formUnion(weekend)
            case "daily", "every", "everyday", "all": days.formUnion(allCases)
            default:
                // "monday" and "Mon" both work.
                guard let day = Weekday(rawValue: String(part.prefix(3))),
                      part.count == 3 || day.name.lowercased() == part else { return nil }
                days.insert(day)
            }
        }
        return days
    }
}

/// Restore a scene on some days of the week at a time of day.
/// The time is wall-clock time where the Mac is now: 09:00
/// stays 09:00 across DST changes and after moving time zones.
struct SceneSchedule: Codable, Equatable, Sendable {
    /// Saved sorted, so scenes.json doesn't churn. Empty: never fires.
    private(set) var days: [Weekday]
    var hour: Int
    var minute: Int

    init(days: Set<Weekday>, hour: Int, minute: Int) {
        self.days = days.sorted()
        self.hour = min(max(hour, 0), 23)
        self.minute = min(max(minute, 0), 59)
    }

    var daySet: Set<Weekday> {
        get { Set(days) }
        set { days = newValue.sorted() }
    }

    /// "09:00", "17:30".
    var time: String { String(format: "%02d:%02d", hour, minute) }

    /// "09:00" or "9:05"; nil unless it's a valid 24-hour time.
    static func parseTime(_ text: String) -> (hour: Int, minute: Int)? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, (1...2).contains(parts[0].count), parts[1].count == 2,
              let h = Int(parts[0]), let m = Int(parts[1]), (0...23).contains(h), (0...59).contains(m)
        else { return nil }
        return (h, m)
    }

    /// "Every day", "Weekdays", "Weekends", "Mon, Wed, Fri"; "Never" with no days.
    var daysSummary: String {
        let set = daySet
        if set.isEmpty { return "Never" }
        if set.count == 7 { return "Every day" }
        if set == Weekday.weekdays { return "Weekdays" }
        if set == Weekday.weekend { return "Weekends" }
        return days.map(\.shortName).joined(separator: ", ")
    }

    /// "Weekdays at 09:00"; "Never" with no days.
    var summary: String { days.isEmpty ? "Never" : "\(daysSummary) at \(time)" }

    /// The first time strictly after `date` that this schedule fires, in `calendar`'s
    /// time zone. nil when no days are set.
    ///
    /// DST: a time that doesn't exist that day (02:30 when clocks jump from 02:00 to
    /// 03:00) fires at the first moment after the gap (03:00); a time that happens
    /// twice (01:30 when clocks fall back) fires once, the first time.
    func nextFire(after date: Date, calendar: Calendar) -> Date? {
        days.compactMap { day in
            calendar.nextDate(after: date,
                              matching: DateComponents(hour: hour, minute: minute, second: 0, weekday: day.calendarWeekday),
                              matchingPolicy: .nextTime, repeatedTimePolicy: .first, direction: .forward)
        }.min()
    }
}

enum SchedulePolicy {
    /// How late a timer may fire and still count. Anything later was missed (asleep,
    /// busy, or the clock moved) and doesn't fire at all.
    static let grace: TimeInterval = 60

    /// The next time any scene's schedule fires after `date`, and the scene it starts:
    /// the first in menu order among those due at that minute, so one time is one switch.
    static func next(after date: Date, among scenes: [SavedScene], calendar: Calendar)
        -> (date: Date, scene: SavedScene, schedule: SceneSchedule)? {
        var best: (date: Date, scene: SavedScene, schedule: SceneSchedule)?
        for scene in scenes {
            guard let s = scene.schedule, let d = s.nextFire(after: date, calendar: calendar) else { continue }
            // Strictly earlier only: a tie keeps the scene higher in the menu.
            if best == nil || d < best!.date { best = (d, scene, s) }
        }
        return best
    }

    /// The scene that starts at `fire`: the first in menu order whose schedule fires
    /// then. Read when the timer goes off, so a scene deleted or rescheduled since
    /// the timer was set doesn't start.
    static func due(at fire: Date, among scenes: [SavedScene], calendar: Calendar) -> (SavedScene, SceneSchedule)? {
        for scene in scenes {
            guard let s = scene.schedule, s.nextFire(after: fire.addingTimeInterval(-1), calendar: calendar) == fire else { continue }
            return (scene, s)
        }
        return nil
    }

    /// A timer for `fire` going off at `now` counts only if it's on time: missed
    /// times (the Mac was asleep, the clock was set) don't fire late.
    static func isOnTime(fire: Date, now: Date) -> Bool {
        now >= fire.addingTimeInterval(-1) && now <= fire.addingTimeInterval(grace)
    }

    /// For `schedule-fired?at=`: "2026-11-30T09:00" in `calendar`'s time zone, or a full
    /// ISO 8601 time with an offset ("2026-11-30T09:00:00+09:00", "…Z").
    static func parseDate(_ text: String, calendar: Calendar) -> Date? {
        if let d = ISO8601DateFormatter().date(from: text) { return d }
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        for format in ["yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd'T'HH:mm:ss"] {
            f.dateFormat = format
            if let d = f.date(from: text) { return d }
        }
        return nil
    }

    /// For last-run.json: "schedule: Weekdays at 09:00".
    static func reason(_ s: SceneSchedule) -> String { "schedule: \(s.summary)" }

    /// The Mac's calendar and time zone now (re-read after a time-zone change).
    static func currentCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current
        calendar.locale = Locale.current
        return calendar
    }
}

/// Keeps one timer set for the next scheduled scene. It's set again whenever the
/// scenes change, on wake, and when the clock or time zone changes. A timer that
/// goes off late (it was due while the Mac slept) is dropped, not run.
@MainActor
final class ScheduleWatcher {
    private let scenes: () -> [SavedScene]
    private let onFire: (SavedScene, SceneSchedule) -> Void
    private var timer: Timer?
    private var tokens: [NSObjectProtocol] = []
    /// The next fire time, for the menu and last-run.json.
    private(set) var nextFire: (date: Date, sceneID: SavedScene.ID)?

    init(scenes: @escaping () -> [SavedScene], onFire: @escaping (SavedScene, SceneSchedule) -> Void) {
        self.scenes = scenes
        self.onFire = onFire
        let workspace = NSWorkspace.shared.notificationCenter
        let center = NotificationCenter.default
        let watched: [(NotificationCenter, Notification.Name)] = [
            (workspace, NSWorkspace.didWakeNotification),
            (center, .NSSystemClockDidChange),
            (center, .NSSystemTimeZoneDidChange),
        ]
        tokens = watched.map { c, name in
            c.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    if name == .NSSystemTimeZoneDidChange { NSTimeZone.resetSystemTimeZone() }
                    scheduleLog.notice("\(name.rawValue, privacy: .public): rescheduling")
                    self?.reschedule()
                }
            }
        }
        track()
    }

    /// Reschedules whenever the scenes change (a schedule set, a scene deleted or reordered).
    private func track() {
        withObservationTracking {
            reschedule()
        } onChange: { [weak self] in
            Task { @MainActor in self?.track() }
        }
    }

    /// The last time a timer went off, so rescheduling never picks it again.
    private var lastFire: Date?

    func reschedule(now: Date = .now) {
        timer?.invalidate()
        timer = nil
        let after = max(now, lastFire ?? now)
        guard let next = SchedulePolicy.next(after: after, among: scenes(), calendar: SchedulePolicy.currentCalendar()) else {
            nextFire = nil
            return
        }
        nextFire = (next.date, next.scene.id)
        let fire = next.date
        let t = Timer(fire: fire, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.fired(fire) }
        }
        t.tolerance = 1
        RunLoop.main.add(t, forMode: .common)
        timer = t
        scheduleLog.notice("next scheduled scene: \(next.scene.name, privacy: .public) at \(fire, privacy: .public)")
    }

    private func fired(_ fire: Date) {
        let now = Date.now
        lastFire = fire
        if SchedulePolicy.isOnTime(fire: fire, now: now) {
            if let (scene, schedule) = SchedulePolicy.due(at: fire, among: scenes(), calendar: SchedulePolicy.currentCalendar()) {
                scheduleLog.notice("schedule fired: \(scene.name, privacy: .public)")
                onFire(scene, schedule)
            }
        } else {
            scheduleLog.notice("missed schedule at \(fire, privacy: .public) (now \(now, privacy: .public)); not firing late")
        }
        reschedule(now: now)
    }
}

/// "Schedule: …": restore the scene on some weekdays at a time of day. Sits next
/// to "Start When"; a scene can have both.
struct ScheduleMenu: View {
    let model: AppModel
    let scene: SavedScene

    /// A time picked before any day defaults to weekdays; a day picked first, to 09:00.
    private var current: SceneSchedule { scene.schedule ?? SceneSchedule(days: [], hour: 9, minute: 0) }

    private func set(days: Set<Weekday>) {
        var s = current
        s.daySet = days
        model.setSchedule(s, for: scene.id)
    }

    private func set(hour: Int, minute: Int) {
        let days = scene.schedule?.daySet ?? Weekday.weekdays
        model.setSchedule(SceneSchedule(days: days, hour: hour, minute: minute), for: scene.id)
    }

    private func check(_ on: Bool, _ title: String) -> String { (on ? "✓ " : "") + title }

    var body: some View {
        let days = scene.schedule?.daySet ?? []
        Menu("Schedule: " + (scene.schedule?.summary ?? "Never")) {
            Button(check(scene.schedule == nil, "Never")) { model.setSchedule(nil, for: scene.id) }
            Section("Days") {
                Button(check(days.count == 7, "Every Day")) { set(days: Set(Weekday.allCases)) }
                Button(check(days == Weekday.weekdays, "Weekdays")) { set(days: Weekday.weekdays) }
                Button(check(days == Weekday.weekend, "Weekends")) { set(days: Weekday.weekend) }
                Divider()
                ForEach(Weekday.allCases, id: \.self) { day in
                    Button(check(days.contains(day), day.name)) {
                        set(days: days.symmetricDifference([day]))
                    }
                }
            }
            Section("Time") {
                Menu("At " + current.time) {
                    ForEach(0..<24, id: \.self) { hour in
                        Menu(String(format: "%02d:00", hour)) {
                            // Quarter hours, plus an odd minute set by URL so it shows checked.
                            let minutes = Set([0, 15, 30, 45] + (current.hour == hour ? [current.minute] : [])).sorted()
                            ForEach(minutes, id: \.self) { minute in
                                let isSet = scene.schedule != nil && current.hour == hour && current.minute == minute
                                Button(check(isSet, String(format: "%02d:%02d", hour, minute))) {
                                    set(hour: hour, minute: minute)
                                }
                            }
                        }
                    }
                }
            }
            if let next = model.nextScheduledRun(of: scene) {
                Divider()
                Text("Next: " + next.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()))
            }
        }
    }
}
