import AppKit
import CoreGraphics

/// One attached display, in the global coordinate space AX uses:
/// origin at the top-left of the main display, y grows downward.
struct Display: Equatable, Sendable {
    var id: String          // display UUID string
    var bounds: CGRect      // full display, CG/AX coordinates
    var visibleFrame: CGRect // minus menu bar and Dock, CG/AX coordinates
}

enum DisplaySetup {
    static func current() -> [Display] {
        guard let mainHeight = NSScreen.screens.first?.frame.height else { return [] }
        return NSScreen.screens.compactMap { screen in
            guard let cgID = displayID(of: screen), let id = uuid(of: screen) else { return nil }
            return Display(
                id: id,
                bounds: CGDisplayBounds(cgID),
                visibleFrame: flip(screen.visibleFrame, mainHeight: mainHeight))
        }
    }

    static func displayID(of screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)
            .map { CGDirectDisplayID($0.uint32Value) }
    }

    /// The display's UUID string, the key layouts and wallpapers are saved under.
    static func uuid(of screen: NSScreen) -> String? {
        guard let cgID = displayID(of: screen),
              let uuid = CGDisplayCreateUUIDFromDisplayID(cgID)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }

    /// A stable key for "which displays are attached", independent of arrangement order.
    static func key(_ displays: [Display] = current()) -> String {
        displays.map(\.id).sorted().joined(separator: "+")
    }

    /// AppKit (bottom-left origin) → CG/AX (top-left origin of the main display).
    static func flip(_ r: CGRect, mainHeight: CGFloat) -> CGRect {
        CGRect(x: r.minX, y: mainHeight - r.maxY, width: r.width, height: r.height)
    }

    /// The display a frame belongs to: the one it overlaps most.
    static func display(for frame: CGRect, in displays: [Display]) -> Display? {
        displays.max { overlap($0.bounds, frame) < overlap($1.bounds, frame) }
            .flatMap { overlap($0.bounds, frame) > 0 ? $0 : nil }
    }

    static func overlap(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let i = a.intersection(b)
        return i.isNull ? 0 : i.width * i.height
    }
}

extension CGRect {
    /// Absolute → fractions of `container`.
    func normalized(in container: CGRect) -> CGRect {
        CGRect(x: (minX - container.minX) / container.width,
               y: (minY - container.minY) / container.height,
               width: width / container.width,
               height: height / container.height)
    }

    /// Fractions of `container` → absolute.
    func denormalized(in container: CGRect) -> CGRect {
        CGRect(x: container.minX + minX * container.width,
               y: container.minY + minY * container.height,
               width: width * container.width,
               height: height * container.height).integral
    }
}
