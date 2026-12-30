import Foundation

/// The own metrics and the mood of "My value" (#369), written like every
/// other part of the snapshot: only their own field, only when something moved.
extension WidgetSnapshotWriter {
    /// Builds the metrics out of what is stored already, so the days of a
    /// metric whose values are not loaded stay.
    func refreshOwnMetrics(_ build: @escaping @Sendable (_ stored: [WidgetSnapshot.MetricGlance]) -> [WidgetSnapshot.MetricGlance]) {
        refreshPersonal { stored in
            build(stored) + stored.filter { !WidgetValueChoice.isNamePrivate($0.kindRaw) }
        }
    }

    func refreshMoodGlance(_ mood: WidgetSnapshot.MetricGlance?) {
        refreshPersonal { stored in
            stored.filter { $0.kindRaw != WidgetValueChoice.mood } + [mood].compactMap(\.self)
        }
    }

    private func refreshPersonal(
        _ change: @escaping @Sendable ([WidgetSnapshot.MetricGlance]) -> [WidgetSnapshot.MetricGlance]
    ) {
        enqueueWrite(failureNote: "widget-snapshot personal value write failed") { snapshot in
            let current = snapshot ?? .placeholder
            let glances = change(current.personalGlances)
            guard glances != current.personalGlances else { return .skip }
            return .write(current.replacing(personalGlances: glances), reloadKinds: [WidgetKind.latestMeasurement])
        }
    }
}
