#if canImport(HealthKit) && canImport(SpeziHealthKit)
    import Foundation
    import HealthKit
    @testable import HealthLog
    import Testing

    /// Server 1.51.0 (#219): wheelchair pushes and wheelchair distance as
    /// day totals through the `stats:` path, sent only to a server that maps
    /// them, inside the server's plausibility band, and asked for after the
    /// "new data types" card on an existing installation.
    @Suite("1.51.0 wheelchair day totals", .serialized)
    struct WheelchairDayTotalsTests {
        private typealias Stats = HealthKitStatsDurabilityTests
        private static let pushes = HealthKitWheelchairTypes.pushCount
        private static let distance = HealthKitWheelchairTypes.distanceWheelchair

        private static func defaults(version: String?) throws -> UserDefaults {
            let defaults = try #require(UserDefaults(suiteName: "hl.tests.wheelchair.\(UUID().uuidString)"))
            if let version {
                HealthKitServerTypeGate.record(ServerVersionInfo(version: version), defaults: defaults)
            }
            return defaults
        }

        private static func row(_ type: String, value: Double, unit: String) -> HealthKitDailyStatRow {
            HealthKitDailyStatRow(
                hkIdentifier: type,
                dayStart: Stats.day(1),
                dayKey: Stats.dayKey(1),
                value: value,
                unit: unit,
                timeZoneIdentifier: "UTC"
            )
        }

        // MARK: - Wire form

        @Test("both are day totals with the server's units and the stats: id")
        func wireForm() {
            let configs = Dictionary(
                uniqueKeysWithValues: HealthKitCumulativeTypeConfig.defaults.map { ($0.identifier, $0.wireUnit) }
            )
            #expect(configs[Self.pushes] == "count")
            #expect(configs[Self.distance] == "m")
            #expect(HealthKitCumulativeTypeConfig.cumulativeIdentifiers.isSuperset(of: HealthKitWheelchairTypes.identifiers))
            #expect(Self.row(Self.pushes, value: 1, unit: "count")
                .externalId == "stats:HKQuantityTypeIdentifierPushCount:\(Stats.dayKey(1))")
            #expect(
                Self.row(Self.distance, value: 1, unit: "m").externalId
                    == "stats:HKQuantityTypeIdentifierDistanceWheelchair:\(Stats.dayKey(1))"
            )
            let service = HealthKitStatisticsService()
            #expect(service.hkUnit(for: Self.pushes) == .count())
            #expect(service.hkUnit(for: Self.distance) == .meter())
            #expect(HealthKitWireConverter.preferredUnit(for: Self.pushes)?.wireSymbol == "count")
            #expect(HealthKitWireConverter.preferredUnit(for: Self.distance)?.wireSymbol == "m")
            // A later summed type gets its own history once the server maps it.
            #expect(AppContainer.lateDailyStatsTypes.contains(Self.pushes))
            #expect(AppContainer.lateDailyStatsTypes.contains(Self.distance))
            // Read only, in the first sheet, named on the permission list.
            let read = HealthKitService.defaultReadTypes.map(\.identifier)
            let write = HealthKitService.defaultWriteTypes.map(\.identifier)
            for identifier in HealthKitWheelchairTypes.identifiers {
                #expect(read.contains(identifier))
                #expect(!write.contains(identifier))
                #expect(HealthAccessTypeNaming.localizationKey(for: identifier) != nil)
            }
        }

        @Test("pushes go out whole, a day outside the server's band is dropped, other types pass")
        func plausibility() throws {
            let rounded = try #require(HealthKitWheelchairTypes.wireRow(Self.row(Self.pushes, value: 1234.6, unit: "count")))
            #expect(rounded.value == 1235)
            #expect(HealthKitWheelchairTypes.wireRow(Self.row(Self.pushes, value: 100_000, unit: "count"))?.value == 100_000)
            #expect(HealthKitWheelchairTypes.wireRow(Self.row(Self.pushes, value: 100_001, unit: "count")) == nil)
            #expect(HealthKitWheelchairTypes.wireRow(Self.row(Self.distance, value: 1234.5, unit: "m"))?.value == 1234.5)
            #expect(HealthKitWheelchairTypes.wireRow(Self.row(Self.distance, value: 300_000, unit: "m")) != nil)
            #expect(HealthKitWheelchairTypes.wireRow(Self.row(Self.distance, value: 300_000.5, unit: "m")) == nil)
            #expect(HealthKitWheelchairTypes.wireRow(Self.row(Self.distance, value: .infinity, unit: "m")) == nil)
            // Steps have no band here: the server answers for them.
            let steps = Stats.row(1, value: 250_000)
            #expect(HealthKitWheelchairTypes.wireRow(steps) == steps)
        }

        // MARK: - Server gate

        @Test("server 1.50 or unknown: neither is collected; 1.51.0 opens both")
        func serverGate() throws {
            for version in [nil, "1.50.0", "1.50.9"] {
                let old = try Self.defaults(version: version)
                for identifier in HealthKitWheelchairTypes.identifiers {
                    #expect(!HealthKitServerTypeGate.serverAccepts(identifier, defaults: old), "\(identifier) @ \(version ?? "unknown")")
                }
                let configs = HealthKitCumulativeTypeConfig.serverCollectable {
                    HealthKitServerTypeGate.serverAccepts($0, defaults: old)
                }
                #expect(Set(configs.map(\.identifier)).isDisjoint(with: HealthKitWheelchairTypes.identifiers))
                #expect(configs.map(\.identifier).contains(Stats.steps))
            }
            for version in ["1.51.0", "1.51.2", "1.52.0"] {
                let new = try Self.defaults(version: version)
                let configs = HealthKitCumulativeTypeConfig.serverCollectable {
                    HealthKitServerTypeGate.serverAccepts($0, defaults: new)
                }
                #expect(Set(configs.map(\.identifier)).isSuperset(of: HealthKitWheelchairTypes.identifiers), "\(version)")
            }
        }

        @Test("a server's own acceptedTypes decides over the version")
        func acceptedTypesDecide() throws {
            let defaults = try Self.defaults(version: "1.51.0")
            HealthKitAcceptedTypes.record([Stats.steps, Self.pushes], defaults: defaults)
            #expect(HealthKitServerTypeGate.serverAccepts(Self.pushes, defaults: defaults))
            #expect(!HealthKitServerTypeGate.serverAccepts(Self.distance, defaults: defaults))
        }

        // MARK: - The upload

        private struct Harness {
            let coordinator: HealthKitStatisticsSyncCoordinator
            let api: VerdictBatchAPI
            let lease: HealthSyncAuthenticatedLease
            /// Held so the lease stays current.
            let registry: AuthenticatedSessionLeaseRegistry
        }

        private static func harness() throws -> Harness {
            let owner = "account-wheelchair"
            let defaults = try Self.defaults(version: "1.51.0")
            let registry = AuthenticatedSessionLeaseRegistry()
            registry.activate(ownerID: owner)
            let lease = try HealthSyncAuthenticatedLease.admit(
                from: registry,
                ownerID: owner,
                source: .dailyStatistics,
                bearerProvider: { "bearer-wheelchair" }
            )
            let api = VerdictBatchAPI { _ in (.inserted, nil) }
            nonisolated(unsafe) let unsafeDefaults = defaults
            let coordinator = try HealthKitStatisticsSyncCoordinator(
                statisticsService: Stats.Reader(rows: []),
                cache: HealthKitDailyStatsCache(modelContainer: HealthKitDailyStatsCache.makeInMemory()),
                uploader: MeasurementBatchUploader(api: api, throttle: BatchSyncThrottle(maxPerWindow: 600, window: 60.0, jitter: 0 ... 0)),
                calendar: Stats.utc,
                clock: { Stats.now },
                admission: { lease },
                retry: OutboxQueue(inMemory: true, currentOwnerProvider: { owner }),
                defaultsProvider: { unsafeDefaults }
            )
            return Harness(coordinator: coordinator, api: api, lease: lease, registry: registry)
        }

        @Test("a day total goes out as a whole count and in metres; an implausible day is not sent")
        func upload() async throws {
            let harness = try Self.harness()
            let summary = await harness.coordinator.process(
                [
                    Self.row(Self.pushes, value: 812.4, unit: "count"),
                    Self.row(Self.distance, value: 2450.7, unit: "m"),
                    HealthKitDailyStatRow(
                        hkIdentifier: Self.pushes,
                        dayStart: Stats.day(2),
                        dayKey: Stats.dayKey(2),
                        value: 250_000,
                        unit: "count",
                        timeZoneIdentifier: "UTC"
                    )
                ],
                requiring: harness.lease
            )
            #expect(summary.isComplete)
            let entries = harness.api.postedBatches.flatMap(\.self)
            #expect(entries.count == 2, "the 250,000 pushes day stays here")
            let pushes = try #require(entries.first { $0.hkIdentifier == Self.pushes })
            #expect(pushes.value == 812)
            #expect(pushes.unit == "count")
            #expect(pushes.externalId == "stats:\(Self.pushes):\(Stats.dayKey(1))")
            let distance = try #require(entries.first { $0.hkIdentifier == Self.distance })
            #expect(distance.value == 2450.7)
            #expect(distance.unit == "m")
            #expect(distance.externalId == "stats:\(Self.distance):\(Stats.dayKey(1))")

            // A re-read with a new total overwrites the same day.
            _ = await harness.coordinator.process([Self.row(Self.pushes, value: 900, unit: "count")], requiring: harness.lease)
            let again = try #require(harness.api.postedBatches.last?.first)
            #expect(again.externalId == pushes.externalId)
            #expect(again.value == 900)
        }

        // MARK: - Display

        @Test("the two server types decode onto named kinds with their units")
        func decoding() {
            #expect(ServerMeasurementType(rawValue: "WHEELCHAIR_PUSHES")?.metricKind == .wheelchairPushes)
            #expect(ServerMeasurementType(rawValue: "WHEELCHAIR_DISTANCE")?.metricKind == .wheelchairDistance)
            for kind in [MetricKind.wheelchairPushes, .wheelchairDistance] {
                #expect(!kind.displayName.isEmpty)
                #expect(kind.displayName != MetricKind.unknown.displayName)
                #expect(kind.isCumulative)
                #expect(MetricKindDescriptor.descriptor(for: kind).kind == kind)
            }
            #expect(MetricKind.wheelchairPushes.unit.isEmpty, "a count shows no unit word, like the web")
            #expect(MetricKind.wheelchairDistance.unit == "m")
            #expect(MetricKind.wheelchairPushes.availabilitySummaryKey == "WHEELCHAIR_PUSHES")
            #expect(MetricKind.wheelchairDistance.availabilitySummaryKey == "WHEELCHAIR_DISTANCE")
            #expect(CategoryAssignmentMap.bundledFallback.assignments["WHEELCHAIR_PUSHES"] == "activity")
            #expect(CategoryAssignmentMap.bundledFallback.assignments["WHEELCHAIR_DISTANCE"] == "activity")
        }
    }

    /// The update path: an installation that answered every earlier announced
    /// type is offered exactly the two wheelchair types once its server maps
    /// them, after the card, and never before.
    @MainActor
    @Suite("1.51.0 wheelchair day totals: the update path from an existing installation")
    struct LateReadWheelchairUpdatePathTests {
        private struct Harness {
            let store: HKReadinessStore
            let service: StubRMSSDAuthorizationService
            let defaults: UserDefaults
        }

        private static let user = "usr_existing17"

        private static func installation(server: String) throws -> Harness {
            let defaults = try #require(UserDefaults(suiteName: "hl.tests.wheelchair.update.\(UUID().uuidString)"))
            let keychain = InMemoryKeychain()
            try keychain.setString(user, forKey: KeychainKey.userID)
            try keychain.setString("token-A", forKey: KeychainKey.authToken)
            let token = HKReadinessStore.partitionToken(for: user)
            // A 1.7 installation: first sheet answered, data synced, and every
            // type announced before 1.51.0 already decided.
            defaults.set(true, forKey: HKReadinessStore.requestedKey(for: user))
            defaults.set(1_760_000_000.0, forKey: HKReadinessStore.lastSyncedKey(for: user))
            defaults.set(true, forKey: HKReadinessStore.rmssdReadRequestedKey(for: user))
            defaults.set(true, forKey: HKReadinessStore.waistReadRequestedKey(for: user))
            let earlier = HealthKitBasalEnergy.announcedLateReadIdentifiers
                .filter { !HealthKitWheelchairTypes.identifiers.contains($0) }
                + AppleHealthIngestTypes.allIdentifiers
            for identifier in earlier {
                defaults.set(true, forKey: HKReadinessStore.announcedReadRequestedKeyPrefix(for: identifier) + token)
            }
            HealthKitServerTypeGate.record(ServerVersionInfo(version: server), defaults: defaults)
            let service = StubRMSSDAuthorizationService(status: .shouldRequest, failing: false)
            let store = HKReadinessStore(
                healthKit: service,
                backgroundSync: StubBackgroundSyncCoordinator(),
                keychain: keychain,
                defaults: defaults
            )
            return Harness(store: store, service: service, defaults: defaults)
        }

        @Test("server 1.51.0: the card offers the two, one read-only sheet asks for them, once")
        func offeredOnceTheServerMapsThem() async throws {
            let h = try Self.installation(server: "1.51.0")
            // The foreground opens nothing by itself.
            #expect(await !(h.store.requestLateReadAuthorizationIfNeeded()))
            #expect(h.service.requests.isEmpty)
            #expect(await h.store.pendingAnnouncedReadTypes() == HealthKitWheelchairTypes.identifiers)

            #expect(await h.store.requestAnnouncedReadAuthorization())
            #expect(h.service.requests.count == 1)
            let request = try #require(h.service.requests.first)
            #expect(request.read == [HKQuantityType(.pushCount), HKQuantityType(.distanceWheelchair)] as Set<HKObjectType>)
            #expect(request.write.isEmpty)

            #expect(await h.store.pendingAnnouncedReadTypes().isEmpty)
            #expect(await !(h.store.requestAnnouncedReadAuthorization()))
            #expect(h.service.requests.count == 1)
        }

        @Test("server 1.50: nothing is announced or asked")
        func notBeforeTheServer() async throws {
            let h = try Self.installation(server: "1.50.4")
            #expect(await h.store.pendingAnnouncedReadTypes().isEmpty)
            // The settings link offers every type the server maps, decided or
            // not; the wheelchair totals are not among them yet.
            let offered = await h.store.pendingAnnouncedReadTypes(ignoringFlags: true)
            #expect(Set(offered).isDisjoint(with: HealthKitWheelchairTypes.identifiers))
            #expect(await !(h.store.requestAnnouncedReadAuthorization()))
            #expect(h.service.requests.isEmpty)
        }

        @Test("the flags go with the user")
        func logoutClearsTheFlags() async throws {
            let h = try Self.installation(server: "1.51.0")
            await h.store.declineAnnouncedReadTypes()
            let token = HKReadinessStore.partitionToken(for: Self.user)
            let keys = HealthKitWheelchairTypes.identifiers.map {
                HKReadinessStore.announcedReadRequestedKeyPrefix(for: $0) + token
            }
            #expect(keys.allSatisfy { h.defaults.bool(forKey: $0) })
            HKReadinessStore.clearPersisted(for: Self.user, in: h.defaults)
            #expect(!keys.contains { h.defaults.bool(forKey: $0) })
        }
    }
#endif
