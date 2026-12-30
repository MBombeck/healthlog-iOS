#if canImport(HealthKit)
    import Foundation
    import HealthKit

    extension WorkoutHeartRateZones {
        /// The heart rate zones of `workout`; `nil` before iOS 27 and for a
        /// workout Apple Health keeps none for.
        init?(workout: HKWorkout) {
            guard #available(iOS 27.0, *), let group = workout.zoneGroup(for: HKQuantityType(.heartRate)) else { return nil }
            let unit = HKUnit.count().unitDivided(by: .minute())
            var seconds: [Int: TimeInterval] = [:]
            for entry in group.zoneDurations {
                seconds[entry.zone.index, default: 0] += entry.duration
            }
            let source: Source
            switch group.configuration.source {
            case .system: source = .system
            case .user: source = .user
            case .app: source = .app
            // Zones nobody can name the author of are not shown as Apple's.
            @unknown default: return nil
            }
            // The configuration lists every zone from the lowest up, also those
            // no time was spent in.
            self.init(source: source, readings: group.configuration.zones.map { zone in
                Reading(
                    low: zone.minimum?.doubleValue(for: unit),
                    high: zone.maximum?.doubleValue(for: unit),
                    seconds: seconds[zone.index] ?? 0
                )
            })
        }

        /// Whether this phone has zones to send and the server takes them.
        static func isSent(defaults: UserDefaults = .standard) -> Bool {
            guard #available(iOS 27.0, *) else { return false }
            return KnownServerVersion.hasCapability(capability, defaults: defaults)
        }

        /// Whether Apple Health on this device may know the zones of a workout.
        static func mayExist(source: String, externalID: String?) -> UUID? {
            guard #available(iOS 27.0, *), source == "APPLE_HEALTH", !DemoMode.isActive,
                  HKHealthStore.isHealthDataAvailable() else { return nil }
            return externalID.flatMap(UUID.init(uuidString:))
        }

        /// The zones of the workout with this Apple Health id. `nil` when the
        /// workout is not on this device or cannot be read.
        static func read(_ id: UUID, store: HKHealthStore = HKHealthStore()) async -> WorkoutHeartRateZones? {
            let query = HKSampleQueryDescriptor(
                predicates: [.workout(HKQuery.predicateForObject(with: id))],
                sortDescriptors: [],
                limit: 1
            )
            guard let workout = try? await query.result(for: store).first else { return nil }
            return WorkoutHeartRateZones(workout: workout)
        }
    }

    extension WorkoutHealthKitMappingDisposition {
        /// The same workout with the zones Apple Health keeps for it.
        func withZones(of workout: HKWorkout, defaults: UserDefaults = .standard) -> WorkoutHealthKitMappingDisposition {
            guard KnownServerVersion.hasCapability(WorkoutHeartRateZones.capability, defaults: defaults) else { return self }
            return withZones(WorkoutHeartRateZones(workout: workout)?.sendable(defaults: defaults))
        }

        func withZones(_ zones: WorkoutHeartRateZones?) -> WorkoutHealthKitMappingDisposition {
            guard let zones else { return self }
            func adding(_ dto: WorkoutIngestDTO) -> WorkoutIngestDTO {
                var dto = dto
                dto.heartRateZones = zones
                return dto
            }
            return switch self {
            case let .notRequested(dto): .notRequested(adding(dto))
            case let .attached(dto): .attached(adding(dto))
            case let .empty(dto): .empty(adding(dto))
            case .failed, .cancelled, .skipped: self
            }
        }
    }
#endif
