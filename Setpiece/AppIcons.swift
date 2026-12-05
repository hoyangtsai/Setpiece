import AppKit

/// App icons for the scene bar, one image per app.
///
/// `NSWorkspace.icon(forFile:)` hands back a new `NSImage` on every call, and SwiftUI
/// treats a new image as new content: when a view re-renders inside an animation (an
/// icon's hover scale), it cross-fades the old image into the new one. Two identical
/// half-faded images let the bar show through, so the icon blinks darker. Keeping the
/// same image per app gives SwiftUI nothing to cross-fade.
@MainActor
enum AppIcons {
    private static var cache: [String: NSImage] = [:]

    /// The icon of the app at `url`: the same image every time for the same app.
    static func icon(for url: URL) -> NSImage {
        if let icon = cache[url.path] { return icon }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        cache[url.path] = icon
        return icon
    }
}
