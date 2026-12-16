import SwiftUI

/// The app icon's gesture: a line that rises into one loop and trails off. Also drawn
/// by the Live Activity extension, which compiles this file on its own.
struct LuftStroke: Shape {
    func path(in rect: CGRect) -> Path {
        func point(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: rect.minX + rect.width * x, y: rect.minY + rect.height * y)
        }
        var path = Path()
        path.move(to: point(0, 0.92))
        path.addCurve(to: point(0.58, 0.62), control1: point(0.2, 0.86), control2: point(0.42, 0.72))
        path.addCurve(to: point(0.66, 0.08), control1: point(0.8, 0.5), control2: point(0.82, 0.08))
        path.addCurve(to: point(0.56, 0.7), control1: point(0.5, 0.08), control2: point(0.46, 0.5))
        path.addCurve(to: point(1, 0.56), control1: point(0.66, 0.86), control2: point(0.86, 0.62))
        return path
    }
}
