import SwiftUI

// MARK: - Whose zones (#372)

/// What Apple Health on this device said about one workout.
struct WorkoutZonesLookup: Equatable {
    /// The workout it was asked about; `nil` before the first answer.
    var workoutID: String?
    var zones: WorkoutHeartRateZones?
}

extension WorkoutDetailView {
    /// Time in each heart rate zone. The zones Apple Health keeps for the
    /// workout come first, from this device or, for a workout of another one,
    /// from the server, so it reads as in Apple's Fitness app, and the line
    /// under them says who set the limits. Every other workout shows the
    /// server's own zones as before.
    ///
    /// While Apple Health is asked, a card that will be there anyway holds its
    /// place without content, so no numbers change under the eye.
    @ViewBuilder
    var hrZoneSection: some View {
        let apple = appleZones.workoutID == workout.id ? appleZones.zones : nil
        let zones = Self.resolvedZones(from: resolved, apple: apple)
        if !zones.isEmpty {
            HLCard("Heart-rate zones", footer: Self.zonesOrigin(from: resolved, apple: apple)) {
                HRZoneBar(zones: zones)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .opacity(isAskingForZones ? 0 : 1)
            .accessibilityHidden(isAskingForZones)
        }
    }

    private var isAskingForZones: Bool {
        appleWorkoutID != nil && appleZones.workoutID != workout.id
    }

    /// The Apple Health id to ask for; `nil` when there is nothing to ask.
    var appleWorkoutID: UUID? {
        WorkoutHeartRateZones.mayExist(source: resolved.source, externalID: resolved.externalId)
    }

    func loadAppleZones() async {
        let id = workout.id
        var zones: WorkoutHeartRateZones?
        if let appleWorkoutID {
            zones = await WorkoutHeartRateZones.read(appleWorkoutID)
        }
        guard !Task.isCancelled else { return }
        appleZones = WorkoutZonesLookup(workoutID: id, zones: zones)
    }

    nonisolated static func zonesOrigin(
        from workout: WorkoutListEntryDTO,
        apple: WorkoutHeartRateZones?
    ) -> LocalizedStringKey? {
        switch (apple ?? workout.heartRateZones)?.source {
        case .system: "workout.zones.origin.system"
        case .user: "workout.zones.origin.user"
        case .app: "workout.zones.origin.app"
        case nil: nil
        }
    }

    /// Apple's zones when it has any, else the server's.
    nonisolated static func resolvedZones(
        from workout: WorkoutListEntryDTO,
        apple: WorkoutHeartRateZones?
    ) -> [HRZone] {
        guard let apple = apple ?? workout.heartRateZones else { return resolvedZones(from: workout) }
        return apple.zones.filter { $0.seconds > 0 }.map { zone in
            HRZone(
                index: zone.zone,
                label: zoneLabel(zone.zone),
                seconds: Double(zone.seconds),
                ramp: HRZone.ramp(zone.zone, of: apple.zones.count)
            )
        }
    }
}

extension HRZone {
    /// Where the `zone`-th of `count` zones stands on the colour ramp, which
    /// has five steps from 1 (easy) to 5 (hard).
    static func ramp(_ zone: Int, of count: Int) -> Double {
        guard count > 1 else { return 1 }
        return 1 + 4 * Double(min(max(zone, 1), count) - 1) / Double(count - 1)
    }
}
