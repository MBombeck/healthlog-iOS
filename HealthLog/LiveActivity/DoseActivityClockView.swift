import SwiftUI

/// **The clock both dose Activities show**: lit, one timer text that counts
/// down to the due time and on from it by itself, so it needs no render at
/// the due time. Dimmed (Always-On) the same digits with the seconds blanked
/// (``DoseActivityClock/Face``); the system only dims, nothing reflows.
/// Nothing when the state has no clock.
///
/// Compiled into the app and the widget extension, so the tests lay out the
/// view the Activities draw.
struct LADoseClock: View {
    let clock: DoseActivityClock?
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    var body: some View {
        if let clock {
            face(of: clock)
        }
    }

    private func face(of clock: DoseActivityClock) -> Text {
        switch clock.face(dimmed: isLuminanceReduced, renderedAt: .now) {
        case .running: Text(clock.target, style: .timer)
        case let .countdown(range): Text(timerInterval: range, countsDown: true)
        case let .countUp(range): Text(timerInterval: range, countsDown: false)
        }
    }
}
