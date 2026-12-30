import Foundation

/// The rings and the steps of the widgets (#379), written like every other
/// part of the snapshot: only their own fields, only when something moved.
public extension WidgetSnapshotWriter {
    /// The rings of the Home score row. An unchanged row still writes once a
    /// day, because the day of the read tells today's value from yesterday's.
    func refreshRings(_ rings: [WidgetRingGlance], calendar: Calendar = .current) {
        enqueueWrite(failureNote: "widget-snapshot ring write failed") { snapshot in
            let current = snapshot ?? .placeholder
            let isSame = current.rings.count == rings.count
                && zip(current.rings, rings).allSatisfy { $0.hasSameContent(as: $1, calendar: calendar) }
            guard !isSame else { return .skip }
            return .write(
                current.replacing(rings: rings),
                reloadKinds: [WidgetKind.healthScore, WidgetKind.overview]
            )
        }
    }

    /// The steps of the day. `goalIsKnown` is `false` until the target ranges
    /// have been read once; the stored goal then stays.
    func refreshSteps(
        _ steps: WidgetStepsGlance?,
        goalIsKnown: Bool,
        calendar: Calendar = .current
    ) {
        enqueueWrite(failureNote: "widget-snapshot steps write failed") { snapshot in
            let current = snapshot ?? .placeholder
            let steps = steps.map { goalIsKnown ? $0 : $0.with(goal: current.steps?.goal) }
            switch (current.steps, steps) {
            case (nil, nil): return .skip
            case let (old?, new?) where old.hasSameContent(as: new, calendar: calendar): return .skip
            default: break
            }
            return .write(
                current.replacing(steps: .some(steps)),
                reloadKinds: [WidgetKind.healthScore, WidgetKind.latestMeasurement, WidgetKind.overview]
            )
        }
    }
}
