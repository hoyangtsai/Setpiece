import ApplicationServices
import AppKit

enum AX {
    static var isTrusted: Bool { AXIsProcessTrusted() }

    @discardableResult
    static func requestTrust() -> Bool {
        // The value of kAXTrustedCheckOptionPrompt; the global itself isn't concurrency-safe in Swift 6.
        return AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    static func application(_ pid: pid_t) -> AXUIElement {
        let app = AXUIElementCreateApplication(pid)
        // A hung app must not hang us.
        AXUIElementSetMessagingTimeout(app, 0.5)
        // Chromium and Electron apps only expose their windows once this is set.
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        return app
    }
}

extension AXUIElement {
    func value(_ attribute: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(self, attribute as CFString, &v) == .success ? v : nil
    }

    /// An app's windows. Some apps (Finder on current macOS) leave AXWindows empty
    /// while their windows are still among AXChildren, so fall back to those.
    var windows: [AXUIElement] {
        let listed = value(kAXWindowsAttribute) as? [AXUIElement] ?? []
        guard listed.isEmpty else { return listed }
        let children = value(kAXChildrenAttribute) as? [AXUIElement] ?? []
        return children.filter { $0.role == kAXWindowRole }
    }
    var title: String { value(kAXTitleAttribute) as? String ?? "" }
    var role: String? { value(kAXRoleAttribute) as? String }
    var subrole: String? { value(kAXSubroleAttribute) as? String }
    var isMinimized: Bool { value(kAXMinimizedAttribute) as? Bool ?? false }
    var isFullScreen: Bool { value("AXFullScreen") as? Bool ?? false }

    var documentURL: URL? {
        guard let s = value(kAXDocumentAttribute) as? String else { return nil }
        return URL(string: s)
    }

    var position: CGPoint? {
        guard let v = value(kAXPositionAttribute), CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero
        return AXValueGetValue(v as! AXValue, .cgPoint, &p) ? p : nil
    }

    var size: CGSize? {
        guard let v = value(kAXSizeAttribute), CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var s = CGSize.zero
        return AXValueGetValue(v as! AXValue, .cgSize, &s) ? s : nil
    }

    var frame: CGRect? {
        guard let p = position, let s = size else { return nil }
        return CGRect(origin: p, size: s)
    }

    func set(position p: CGPoint) {
        var p = p
        if let v = AXValueCreate(.cgPoint, &p) {
            AXUIElementSetAttributeValue(self, kAXPositionAttribute as CFString, v)
        }
    }

    func set(size s: CGSize) {
        var s = s
        if let v = AXValueCreate(.cgSize, &s) {
            AXUIElementSetAttributeValue(self, kAXSizeAttribute as CFString, v)
        }
    }

    /// Minimizes to the Dock, or brings back. Returns whether AX accepted it.
    @discardableResult
    func set(minimized: Bool) -> Bool {
        AXUIElementSetAttributeValue(self, kAXMinimizedAttribute as CFString,
                                     (minimized ? kCFBooleanTrue : kCFBooleanFalse) as CFTypeRef) == .success
    }

    /// Standard, resizable app windows only: skips sheets, panels and popovers.
    var isStandardWindow: Bool {
        role == kAXWindowRole && (subrole == nil || subrole == kAXStandardWindowSubrole)
    }
}
