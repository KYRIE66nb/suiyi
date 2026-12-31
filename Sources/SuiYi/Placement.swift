import CoreGraphics
import Foundation

enum Placement {
    static let width: CGFloat = 360
    static func height(_ screen: CGRect) -> CGFloat { min(730, floor(screen.height * 0.75)) }

    static func side(of rect: CGRect, screens: [CGRect]) -> CGRect? {
        let sorted = screens.sorted { lhs, rhs in
            let a = lhs.intersection(rect)
            let b = rhs.intersection(rect)
            return a.width * a.height > b.width * b.height
        }
        for screen in sorted where screen.width >= width {
            let h = height(screen)
            let y = max(screen.minY, min(rect.maxY, screen.maxY) - h)
            for x in [max(screen.minX, rect.maxX + 8), min(screen.maxX, rect.minX - 8) - width] {
                let candidate = CGRect(x: x, y: y, width: width, height: h)
                if screen.contains(candidate) && !rect.intersects(candidate) { return candidate }
            }
            if !screen.intersects(rect) {
                return CGRect(x: screen.minX, y: y, width: width, height: h)
            }
        }
        return nil
    }

    /// Window lists and accessibility use a top-left origin, AppKit a bottom-left one.
    static func appKit(_ rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    static func fitted(_ rect: CGRect, to screen: CGRect) -> CGRect {
        var result = rect
        result.origin.x = max(screen.minX, min(screen.maxX - rect.width, rect.minX))
        result.origin.y = max(screen.minY, min(screen.maxY - rect.height, rect.minY))
        return result
    }
}
