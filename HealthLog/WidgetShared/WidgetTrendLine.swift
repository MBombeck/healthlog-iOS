import SwiftUI
import WidgetKit

// The small trend of a reading, for every widget on the iPhone and the Watch
// (#369): the curve as pure arithmetic, and the one view that draws it.

/// The arithmetic behind ``WidgetTrendLine``.
public enum WidgetTrendCurve {
    public struct Segment: Equatable, Sendable {
        public let control1: (x: Double, y: Double)
        public let control2: (x: Double, y: Double)
        public let end: (x: Double, y: Double)

        public static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.control1 == rhs.control1 && lhs.control2 == rhs.control2 && lhs.end == rhs.end
        }
    }

    /// Cubic Bezier segments of the monotone interpolant (Fritsch and Carlson)
    /// through `points`, which must run left to right. Between two points the
    /// curve stays inside the range of those two points' `y`, so it cannot
    /// swing past a reading. Points that do not advance in `x` are joined by a
    /// flat tangent.
    public static func segments(_ points: [(x: Double, y: Double)]) -> [Segment] {
        let n = points.count
        guard n >= 2 else { return [] }
        let dx = (0 ..< n - 1).map { points[$0 + 1].x - points[$0].x }
        let secant = (0 ..< n - 1).map { dx[$0] > 0 ? (points[$0 + 1].y - points[$0].y) / dx[$0] : 0 }
        var slope = [Double](repeating: 0, count: n)
        slope[0] = secant[0]
        slope[n - 1] = secant[n - 2]
        if n > 2 {
            for k in 1 ..< n - 1 {
                slope[k] = secant[k - 1] * secant[k] <= 0 ? 0 : (secant[k - 1] + secant[k]) / 2
            }
        }
        for k in 0 ..< n - 1 {
            if secant[k] == 0 {
                slope[k] = 0
                slope[k + 1] = 0
                continue
            }
            let alpha = slope[k] / secant[k]
            let beta = slope[k + 1] / secant[k]
            if alpha < 0 { slope[k] = 0 }
            if beta < 0 { slope[k + 1] = 0 }
            let sum = alpha * alpha + beta * beta
            if sum > 9 {
                let tau = 3 / sum.squareRoot()
                slope[k] = tau * alpha * secant[k]
                slope[k + 1] = tau * beta * secant[k]
            }
        }
        return (0 ..< n - 1).map { k in
            let h = dx[k]
            return Segment(
                control1: (points[k].x + h / 3, points[k].y + slope[k] * h / 3),
                control2: (points[k + 1].x - h / 3, points[k + 1].y - slope[k + 1] * h / 3),
                end: points[k + 1]
            )
        }
    }

    /// The line a trend draws: points scaled into `0...1` on both axes, so a
    /// flat series sits in the middle instead of dividing by zero. Fewer than
    /// two points give no line.
    public static func normalized(
        _ trend: [(at: Date, value: Double)]
    ) -> [(x: Double, y: Double)] {
        let points = trend.filter(\.value.isFinite)
        guard points.count >= 2,
              let lo = points.map(\.value).min(),
              let hi = points.map(\.value).max() else { return [] }
        let span = hi - lo
        let t0 = points[0].at.timeIntervalSinceReferenceDate
        let tSpan = points[points.count - 1].at.timeIntervalSinceReferenceDate - t0
        return points.enumerated().map { index, point in
            let x = tSpan > 0
                ? (point.at.timeIntervalSinceReferenceDate - t0) / tSpan
                : Double(index) / Double(points.count - 1)
            let y = span > 0 ? (point.value - lo) / span : 0.5
            return (x, y)
        }
    }
}

/// A soft line through the days and a dot on the newest one. Only the shape is
/// drawn, never a number, so a reading is always stated by the value next to it.
///
/// Its ink is ``LAColor``, never a chart token: those come out of the app's
/// asset catalog, which the widget extension does not carry, and the line was
/// drawn in no colour at all (#378).
///
/// Hidden while private values are: the system blanks texts and images only,
/// and a shape would go on telling where the values went.
struct WidgetTrendLine: View {
    @Environment(\.redactionReasons) private var redaction
    let points: [(at: Date, value: Double)]
    var lineWidth: CGFloat = 2
    let surface: WidgetSurface

    var body: some View {
        let points = redaction.contains(.privacy) ? [] : WidgetTrendCurve.normalized(points)
        GeometryReader { proxy in
            let inset = lineWidth + 2
            let mapped = points.map {
                CGPoint(
                    x: inset + $0.x * max(0, proxy.size.width - inset * 2),
                    y: inset + (1 - $0.y) * max(0, proxy.size.height - inset * 2)
                )
            }
            ZStack {
                Self.line(mapped)
                    .stroke(LAColor.text.opacity(0.7), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
                if let last = mapped.last {
                    Circle()
                        .fill(LAColor.text)
                        .frame(width: lineWidth * 3, height: lineWidth * 3)
                        .position(last)
                }
            }
        }
        .widgetLayer(.trendLine, in: surface)
    }

    /// A monotone cubic through the points (the shape Swift Charts calls
    /// `.monotone`): the line never runs above or below the two readings it
    /// connects, so it draws no swing the readings do not have.
    private static func line(_ points: [CGPoint]) -> Path {
        Path { path in
            guard let first = points.first else { return }
            path.move(to: first)
            for segment in WidgetTrendCurve.segments(points.map { (x: Double($0.x), y: Double($0.y)) }) {
                path.addCurve(
                    to: CGPoint(x: segment.end.x, y: segment.end.y),
                    control1: CGPoint(x: segment.control1.x, y: segment.control1.y),
                    control2: CGPoint(x: segment.control2.x, y: segment.control2.y)
                )
            }
        }
    }
}
