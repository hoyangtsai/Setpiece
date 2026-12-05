import AppKit
import ApplicationServices

/// The count on an app's Dock icon (Mail's "3", a chat app's "•"), for the scene bar.
/// macOS has no API for another app's badge, but the Dock's Accessibility tree has one
/// item per app with its app's URL and the badge as `AXStatusLabel`. The Dock doesn't
/// announce badge changes, so the scene bar reads it every couple of seconds.
enum DockBadges {
    /// One application item in the Dock: its app and its badge, if any.
    struct Item: Equatable, Sendable {
        var appURL: URL?
        var label: String?
    }

    /// Bundle ID → badge for the items that have one. Empty and blank labels mean no
    /// badge. If an app appears twice, the first item's badge is kept.
    static func badges(from items: [Item], bundleID: (URL) -> String?) -> [String: String] {
        var result: [String: String] = [:]
        for item in items {
            guard let url = item.appURL,
                  let label = item.label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty,
                  let id = bundleID(url), result[id] == nil else { continue }
            result[id] = label
        }
        return result
    }

    /// The largest count shown as a number; more shows as "999+", as the Dock does.
    static let maxCount = 999

    /// What the scene bar shows for a badge: a count as a number, over 999 as "999+"
    /// ("1,234" counts too, and so does a count the app capped itself, like LINE's
    /// "999+"), anything else as the app set it, cut to four characters.
    static func displayText(_ label: String) -> String {
        var compact = label.filter { !",. '\u{00A0}".contains($0) }
        let capped = compact.hasSuffix("+")
        if capped { compact.removeLast() }
        if !compact.isEmpty, compact.allSatisfy(\.isASCII), let n = Int(compact), n >= 0 {
            if n > maxCount || (capped && n >= maxCount) { return "\(maxCount)+" }
            return capped ? "\(n)+" : String(n)
        }
        return label.count > 4 ? String(label.prefix(3)) + "…" : label
    }

    /// The Dock's badges now. Empty without Accessibility access or a running Dock.
    @MainActor
    static func read() -> [String: String] {
        guard AX.isTrusted,
              let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first
        else { return [:] }
        let app = AXUIElementCreateApplication(dock.processIdentifier)
        // Read every few seconds on the main thread: a busy Dock must not stall the bar.
        AXUIElementSetMessagingTimeout(app, 0.25)
        let lists = (app.value(kAXChildrenAttribute) as? [AXUIElement] ?? []).filter { $0.role == kAXListRole }
        let items = lists
            .flatMap { $0.value(kAXChildrenAttribute) as? [AXUIElement] ?? [] }
            .filter { $0.subrole == "AXApplicationDockItem" }
            .map { Item(appURL: $0.value(kAXURLAttribute) as? URL, label: $0.value("AXStatusLabel") as? String) }
        return badges(from: items) { Bundle(url: $0)?.bundleIdentifier }
    }
}
