import AppKit
import CoreGraphics

/// One row from CGWindowListCopyWindowInfo. Reading bounds, owner PID, layer and
/// window number needs no Screen Recording permission (window titles would).
struct ServerWindow: Equatable, Sendable {
    var number: CGWindowID
    var bounds: CGRect
}

enum WindowServer {
    /// Normal-layer windows owned by `pid`.
    static func windows(ownedBy pid: pid_t) -> [ServerWindow] {
        let options: CGWindowListOption = [.excludeDesktopElements]
        guard let rows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return [] }
        return rows.compactMap { row in
            guard (row[kCGWindowOwnerPID as String] as? Int32) == pid,
                  (row[kCGWindowLayer as String] as? Int) == 0,
                  let number = row[kCGWindowNumber as String] as? UInt32,
                  let dict = row[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict as CFDictionary)
            else { return nil }
            return ServerWindow(number: number, bounds: bounds)
        }
    }

    /// Owners of on-screen normal-layer windows, front to back, one entry per app.
    static func frontToBackBundleIDs() -> [String] {
        guard let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]] else { return [] }
        var seen = Set<String>()
        return rows.compactMap { row -> String? in
            guard (row[kCGWindowLayer as String] as? Int) == 0,
                  let pid = row[kCGWindowOwnerPID as String] as? Int32,
                  let id = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier,
                  seen.insert(id).inserted else { return nil }
            return id
        }
    }

    /// On-screen normal-layer windows with the PID that owns each, front to back.
    static func onScreenWindowsByOwner() -> [(pid: pid_t, window: ServerWindow)] {
        guard let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]] else { return [] }
        return rows.compactMap { row in
            guard (row[kCGWindowLayer as String] as? Int) == 0,
                  let pid = row[kCGWindowOwnerPID as String] as? Int32,
                  let number = row[kCGWindowNumber as String] as? UInt32,
                  let dict = row[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict as CFDictionary)
            else { return nil }
            return (pid, ServerWindow(number: number, bounds: bounds))
        }
    }

    /// Window numbers of on-screen normal-layer windows, front to back.
    static func frontToBackWindowNumbers() -> [CGWindowID] {
        guard let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]] else { return [] }
        return rows.compactMap { row in
            (row[kCGWindowLayer as String] as? Int) == 0 ? row[kCGWindowNumber as String] as? UInt32 : nil
        }
    }

    static let pairingTolerance: CGFloat = 3

    /// For each AX frame, the window number of the single server window whose
    /// x, y, width and height are all within 3 pt. Zero or several candidates → nil,
    /// so two stacked identical windows never get each other's ID.
    static func pair(axFrames: [CGRect?], with server: [ServerWindow]) -> [CGWindowID?] {
        axFrames.map { frame in
            guard let frame else { return nil }
            let hits = server.filter { close($0.bounds, frame) }
            return hits.count == 1 ? hits[0].number : nil
        }
    }

    static func close(_ a: CGRect, _ b: CGRect, tolerance t: CGFloat = pairingTolerance) -> Bool {
        abs(a.minX - b.minX) < t && abs(a.minY - b.minY) < t
            && abs(a.width - b.width) < t && abs(a.height - b.height) < t
    }
}
