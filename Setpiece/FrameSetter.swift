import ApplicationServices
import CoreGraphics

/// The part of `FrameSetter` that decides, separated so it can be tested without AX.
enum FramePlan: String, Equatable, Codable, Sendable {
    case none
    case position
    case size
    /// Size, then position, then size again: the first resize can be clamped by
    /// the old screen's edge before the window has moved.
    case sizePositionSize
}

enum FrameSetter {
    static let tolerance: CGFloat = 1.5

    static func plan(from current: CGRect, to target: CGRect) -> FramePlan {
        let positionOK = abs(current.minX - target.minX) <= tolerance
            && abs(current.minY - target.minY) <= tolerance
        let sizeOK = abs(current.width - target.width) <= tolerance
            && abs(current.height - target.height) <= tolerance
        switch (positionOK, sizeOK) {
        case (true, true): return .none
        case (false, true): return .position
        case (true, false): return .size
        case (false, false): return .sizePositionSize
        }
    }

    /// Returns what was sent to the window.
    @discardableResult
    static func apply(_ target: CGRect, to window: AXUIElement) -> FramePlan {
        let current = window.frame ?? .null
        let plan = current.isNull ? .sizePositionSize : plan(from: current, to: target)
        switch plan {
        case .none:
            break
        case .position:
            window.set(position: target.origin)
        case .size:
            window.set(size: target.size)
        case .sizePositionSize:
            window.set(size: target.size)
            window.set(position: target.origin)
            window.set(size: target.size)
        }
        return plan
    }
}
