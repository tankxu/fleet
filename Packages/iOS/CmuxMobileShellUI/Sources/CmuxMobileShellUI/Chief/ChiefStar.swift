#if os(iOS)
import SwiftUI
import UIKit

/// Chief's mark: a four-point star with concave sides, the same shape as the
/// Mac panel's `ChiefStar` (Sources/Chief/ChiefPanelView.swift).
struct ChiefStar: Shape {
    /// How far the sides bow in, as a share of the radius: smaller is a slimmer star.
    var pinch: CGFloat = 0.12

    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let r = min(rect.width, rect.height) / 2
        let pinch = r * self.pinch
        let tips = [CGPoint(x: c.x, y: c.y - r), CGPoint(x: c.x + r, y: c.y),
                    CGPoint(x: c.x, y: c.y + r), CGPoint(x: c.x - r, y: c.y)]
        let controls = [CGPoint(x: c.x + pinch, y: c.y - pinch), CGPoint(x: c.x + pinch, y: c.y + pinch),
                        CGPoint(x: c.x - pinch, y: c.y + pinch), CGPoint(x: c.x - pinch, y: c.y - pinch)]
        var path = Path()
        path.move(to: tips[0])
        for i in 0..<4 {
            path.addQuadCurve(to: tips[(i + 1) % 4], control: controls[i])
        }
        path.closeSubpath()
        return path
    }

    /// The star as a template image, so tab bars and labels tint it like an SF Symbol.
    @MainActor
    static func templateImage(side: CGFloat) -> UIImage {
        let rect = CGRect(x: 0, y: 0, width: side, height: side)
        let image = UIGraphicsImageRenderer(size: rect.size).image { context in
            context.cgContext.addPath(ChiefStar().path(in: rect).cgPath)
            context.cgContext.fillPath()
        }
        return image.withRenderingMode(.alwaysTemplate)
    }
}
#endif
