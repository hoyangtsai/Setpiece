import CoreGraphics
import Foundation

/// Picks which live window a saved window should be restored onto.
///
/// Order, first hit wins:
/// 1. same window-server ID (only meaningful while the app kept running)
/// 1b. browser windows, when tabs could be read: the window sharing the most tabs
///     (at least half), never one known to be in another Chromium profile, and one
///     in the same profile first. No such window returns nil, so the caller opens
///     one with the saved tabs instead of loading them over an unrelated window.
///     Arc: the window showing the saved space, else the one sharing the most tabs,
///     else any Arc window, since every Arc window can switch to any space.
/// 2. same document URL
/// 3. same, non-empty title
/// 4. only when the saved window had no file document: the on-screen candidate
///    at the saved index, clamped to the last one
///
/// A saved window with a file document that matched nothing returns nil: the
/// caller should open that document rather than hijack an unrelated window.
enum WindowMatcher {
    /// A candidate counts as on screen when it overlaps a display by at least this much.
    static let minimumVisibleSide: CGFloat = 24

    static func choose<C: MatchCandidate>(for saved: WindowSnapshot,
                                          among candidates: [C],
                                          displays: [CGRect],
                                          tabsKnown: Bool = false) -> Int? {
        if let number = saved.windowNumber,
           let i = candidates.firstIndex(where: { $0.windowNumber == number }) {
            return i
        }
        if tabsKnown, let tabs = saved.tabs {
            let best = TabMatching.best(for: tabs.urls, profile: tabs.profile, among: candidates.map(\.tabURLs),
                                        profiles: candidates.map(\.tabProfile))
            if let space = tabs.space {
                return candidates.firstIndex { $0.tabSpace == space } ?? best
                    ?? candidates.firstIndex { $0.tabSpace != nil }
            }
            return best
        }
        if let url = saved.documentURL,
           let i = candidates.firstIndex(where: { $0.documentURL == url }) {
            return i
        }
        if !saved.title.isEmpty,
           let i = candidates.firstIndex(where: { $0.title == saved.title }) {
            return i
        }
        if let url = saved.documentURL, url.isFileURL { return nil }

        let onScreen = candidates.indices.filter { isOnScreen(candidates[$0].frame, displays: displays) }
        guard !onScreen.isEmpty else { return nil }
        return onScreen[min(max(saved.appIndex, 0), onScreen.count - 1)]
    }

    static func isOnScreen(_ frame: CGRect, displays: [CGRect]) -> Bool {
        displays.contains { d in
            let i = d.intersection(frame)
            return !i.isNull && i.width >= minimumVisibleSide && i.height >= minimumVisibleSide
        }
    }

    /// Which rule paired these two, for reporting. Mirrors the order in `choose`.
    static func reason<C: MatchCandidate>(for saved: WindowSnapshot, matched live: C) -> String {
        if let n = saved.windowNumber, n == live.windowNumber { return "windowNumber" }
        if let space = saved.tabs?.space, space == live.tabSpace { return "space" }
        if let tabs = saved.tabs, let open = live.tabURLs,
           TabMatching.overlap(tabs.urls, open) >= TabMatching.minimumOverlap { return "tabs" }
        if saved.tabs?.space != nil, live.tabSpace != nil { return "arcWindow" }
        if let url = saved.documentURL, url == live.documentURL { return "documentURL" }
        if !saved.title.isEmpty, saved.title == live.title { return "title" }
        return "appIndex"
    }

    struct Assignment<C> {
        var pairs: [(saved: WindowSnapshot, live: C)] = []
        var unmatched: [WindowSnapshot] = []
    }

    /// Matches saved windows front to back; each live window is used at most once.
    static func assign<C: MatchCandidate>(_ saved: [WindowSnapshot],
                                          to live: [C],
                                          displays: [CGRect],
                                          tabsKnown: Bool = false) -> Assignment<C> {
        var pool = live
        var result = Assignment<C>()
        for s in saved.sorted(by: { $0.appIndex < $1.appIndex }) {
            if let i = choose(for: s, among: pool, displays: displays, tabsKnown: tabsKnown) {
                result.pairs.append((s, pool.remove(at: i)))
            } else {
                result.unmatched.append(s)
            }
        }
        return result
    }
}
