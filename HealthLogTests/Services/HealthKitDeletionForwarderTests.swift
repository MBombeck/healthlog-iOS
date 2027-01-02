#if canImport(HealthKit) && canImport(SpeziHealthKit)
    import Foundation
    import HealthKit
    @testable import HealthLog
    import Testing

    /// Which deletions go to the server, in what shape,
    /// and what becomes of one that cannot go at once.
    @Suite("Apple Health deletion forwarder (A5)", .serialized, .mockURLSession)
    struct HealthKitDeletionForwarderTests {
        /// The server's fold and sum lists (v1.43.10), as the HealthKit types
        /// the app reads them from: `CUMULATIVE_HK_TYPES`
        /// (`apple-health-mapping.ts`), `DENSE_INTRADAY_RETENTION_TYPES`
        /// (`dense-intraday-retention.ts`) and `HIGH_FREQUENCY_MEAN_TYPES`
        /// (`apple-health-mapping.ts`).
        static let serverFoldedOrSummed: Set<String> = Set(Self.foldedOrSummed.map(\.rawValue))
            .union(["HKQuantityTypeIdentifierTimeInDaylight"])

        private static let foldedOrSummed: [HKQuantityTypeIdentifier] = [
            // Summed: day and hour totals.
            .stepCount, .activeEnergyBurned, .flightsClimbed, .distanceWalkingRunning,
            // Dense: hourly after 90 days.
            .heartRate, .heartRateVariabilitySDNN, .oxygenSaturation,
            // Means: daily after 36 hours.
            .respiratoryRate, .environmentalAudioExposure, .headphoneAudioExposure, .walkingSpeed, .walkingStepLength,
            .walkingAsymmetryPercentage, .walkingDoubleSupportPercentage, .appleWalkingSteadiness,
            .walkingHeartRateAverage, .stairAscentSpeed, .stairDescentSpeed
        ]

        @Test("every collected type the server keeps raw is forwarded, none it sums or folds")
        func forwardedTypesAreRawOnTheServer() {
            let forwarded = HealthSampleDeletionForwarder.forwardedTypes
            #expect(forwarded.isDisjoint(with: Self.serverFoldedOrSummed))
            #expect(forwarded.isDisjoint(with: HealthKitCumulativeTypeConfig.cumulativeIdentifiers))
            #expect(forwarded.isSubset(of: HealthLogSampleTypeRegistry.knownIdentifiers))
            // #3 — derived from the registry, not counted: a type added there
            // is forwarded unless the server sums or folds it.
            #expect(
                forwarded == HealthLogSampleTypeRegistry.knownIdentifiers
                    .subtracting(HealthKitCumulativeTypeConfig.cumulativeIdentifiers)
                    .subtracting(Self.serverFoldedOrSummed)
            )
            #expect(forwarded.contains(HKQuantityTypeIdentifier.waistCircumference.rawValue))
            #expect(forwarded.contains(HKCategoryTypeIdentifier.sleepAnalysis.rawValue))
            #expect(forwarded.isSuperset(of: AppleHealthIngestQuantityTypes.respiratoryIdentifiers))
        }

        @Test("#3: deletions of insulin, inhaler and spirometry readings are forwarded")
        func insulinAndBreathingDeletionsAreForwarded() async throws {
            let registry = AuthenticatedSessionLeaseRegistry()
            let lease = try CollectorFixture.makeLease(registry: registry)
            let server = RecordingDeletionServer()
            let forwarder = HealthSampleDeletionForwarder(server: server, queue: nil)
            let types = AppleHealthIngestQuantityTypes.respiratoryIdentifiers

            for type in types {
                #expect(await forwarder.forward(["D-\(type)"], ofType: type, requiring: lease) == nil)
            }

            #expect(server.sent == types.map { ["D-\($0)"] })
        }

        @Test("#3: a summed or folded type is still not forwarded")
        func summedAndFoldedDeletionsStayHome() async throws {
            let registry = AuthenticatedSessionLeaseRegistry()
            let lease = try CollectorFixture.makeLease(registry: registry)
            let server = RecordingDeletionServer()
            let forwarder = HealthSampleDeletionForwarder(server: server, queue: nil)

            for type in [HKQuantityTypeIdentifier.stepCount.rawValue, HKQuantityTypeIdentifier.heartRate.rawValue] {
                #expect(await forwarder.forward(["D-\(type)"], ofType: type, requiring: lease) == nil)
            }

            #expect(server.sent.isEmpty)
        }

        @Test("N1: deletions of sleep, resting pulse, VO2max and wrist temperature are forwarded")
        func rawNightAndFitnessTypesAreForwarded() async throws {
            let registry = AuthenticatedSessionLeaseRegistry()
            let lease = try CollectorFixture.makeLease(registry: registry)
            let server = RecordingDeletionServer()
            let forwarder = HealthSampleDeletionForwarder(server: server, queue: nil)
            let types = [
                HKCategoryTypeIdentifier.sleepAnalysis.rawValue,
                HKQuantityTypeIdentifier.restingHeartRate.rawValue,
                HKQuantityTypeIdentifier.vo2Max.rawValue,
                HKQuantityTypeIdentifier.appleSleepingWristTemperature.rawValue
            ]

            for type in types {
                #expect(await forwarder.forward(["D-\(type)"], ofType: type, requiring: lease) == nil)
            }

            #expect(server.sent == types.map { ["D-\($0)"] })
        }

        @Test("M9: a refused reading deleted in Apple Health leaves the skip register")
        func deletionPrunesTheSkipRegister() async throws {
            let registry = AuthenticatedSessionLeaseRegistry()
            let lease = try CollectorFixture.makeLease(registry: registry)
            let register = HealthKitSkippedRowRegister(storage: SkipRegisterBacking().storage)
            let start = Date(timeIntervalSince1970: 1_790_000_000)
            func entry(_ id: String, _ type: String) -> HealthKitBatchEntryDTO {
                HealthKitBatchEntryDTO(hkIdentifier: type, value: 0.5, unit: "%", startDate: start, endDate: start, externalId: id)
            }
            let spo2 = HKQuantityTypeIdentifier.oxygenSaturation.rawValue
            try await register.record(
                [
                    HealthKitSkippedEntry(entry: entry("W-1", DeletionFixture.weight), reason: "value_out_of_range"),
                    HealthKitSkippedEntry(entry: entry("S-1", spo2), reason: "value_out_of_range"),
                    HealthKitSkippedEntry(entry: entry("W-2", DeletionFixture.weight), reason: "value_out_of_range")
                ],
                ownerID: lease.ownerID,
                build: "0"
            )
            await HealthKitSkippedRowRegister.$bound.withValue(register) {
                let forwarder = HealthSampleDeletionForwarder(server: RecordingDeletionServer(), queue: nil)
                #expect(await forwarder.forward(["W-1"], ofType: DeletionFixture.weight, requiring: lease) == nil)
                // SpO2 deletions do not go to the server (folded), but the row goes.
                #expect(await forwarder.forward(["S-1"], ofType: spo2, requiring: lease) == nil)
            }

            #expect(await register.rows(ownerID: lease.ownerID).compactMap(\.entry?.externalId) == ["W-2"])
        }

        @Test("a deletion takes a still-queued upload of the same sample out of the outbox first (#5)")
        func deletionPrunesTheQueuedUpload() async throws {
            let registry = AuthenticatedSessionLeaseRegistry()
            let lease = try CollectorFixture.makeLease(registry: registry)
            let outbox = try DeletionFixture.outbox()
            let start = Date(timeIntervalSince1970: 1_790_000_000)
            func weight(_ id: String) -> HealthKitBatchEntryDTO {
                HealthKitBatchEntryDTO(
                    hkIdentifier: DeletionFixture.weight, value: 80, unit: "kg",
                    startDate: start, endDate: start, externalId: id
                )
            }
            // The upload of W-1 failed with a 5xx and waits, beside W-2.
            try await outbox.enqueueHealthKitBatch(
                [weight("W-1"), weight("W-2")],
                encoder: .hlBatch,
                idempotencyKey: "a5-page",
                requiringCurrentOwner: DeletionFixture.owner
            )
            let server = RecordingDeletionServer()

            let held = await HealthSampleDeletionForwarder(server: server, queue: outbox)
                .forward(["W-1"], ofType: DeletionFixture.weight, requiring: lease)

            #expect(held == nil)
            #expect(server.sent == [["W-1"]])
            let queued = await outbox.snapshot.flatMap { op in
                (try? JSONDecoder.hlDefault.decode(HealthKitBatchPayload.self, from: op.payload))?.entries.map(\.externalId) ?? []
            }
            #expect(queued == ["W-2"], "the deleted reading can no longer be replayed back")
        }

        @Test("a large deletion goes out in batches of at most 500, the route's own bound")
        func chunksAtTheServerBound() async throws {
            let registry = AuthenticatedSessionLeaseRegistry()
            let lease = try CollectorFixture.makeLease(registry: registry)
            let server = RecordingDeletionServer()
            let ids = (0 ..< 1201).map { "W-\($0)" }

            let held = await HealthSampleDeletionForwarder(server: server, queue: nil)
                .forward(ids, ofType: DeletionFixture.weight, requiring: lease)

            #expect(held == nil)
            #expect(server.sent.map(\.count) == [500, 500, 201])
            #expect(server.sent.flatMap { $0 } == ids)
        }

        @Test("offline, every batch waits once in the outbox, also when the page is read again")
        func offlineBatchesWaitOnce() async throws {
            let registry = AuthenticatedSessionLeaseRegistry()
            let lease = try CollectorFixture.makeLease(registry: registry)
            let outbox = try DeletionFixture.outbox()
            let forwarder = HealthSampleDeletionForwarder(server: RecordingDeletionServer(failing: .offline), queue: outbox)
            let ids = (0 ..< 501).map { "G-\($0)" }
            let glucose = HKQuantityTypeIdentifier.bloodGlucose.rawValue

            let first = await forwarder.forward(ids, ofType: glucose, requiring: lease)
            let again = await forwarder.forward(ids, ofType: glucose, requiring: lease)

            #expect(first == nil)
            #expect(again == nil)
            let rows = await outbox.snapshot
            #expect(rows.map(\.kind) == [.deleteHealthKitSamples, .deleteHealthKitSamples])
            let payloads = try rows.map { try JSONDecoder.hlDefault.decode(
                OutboxQueue.Payloads.DeleteHealthKitSamples.self,
                from: $0.payload
            ) }
            #expect(payloads.map(\.externalIds.count) == [500, 1])
            #expect(rows.allSatisfy { $0.ownerUserID == lease.ownerID })
        }

        @Test("a cancelled send holds the page and keeps nothing")
        func cancelledSendHolds() async throws {
            let registry = AuthenticatedSessionLeaseRegistry()
            let lease = try CollectorFixture.makeLease(registry: registry)
            let outbox = try DeletionFixture.outbox()

            let held = await HealthSampleDeletionForwarder(server: RecordingDeletionServer(failing: .canceled), queue: outbox)
                .forward(["W-1"], ofType: DeletionFixture.weight, requiring: lease)

            #expect(held == .cancelled)
            #expect(await outbox.snapshot.isEmpty)
        }

        @Test("only the weight goes out when a page of folded types and a weight report deletions")
        func onlyTheRawTypeIsSent() async throws {
            let registry = AuthenticatedSessionLeaseRegistry()
            let lease = try CollectorFixture.makeLease(registry: registry)
            let server = RecordingDeletionServer()
            let forwarder = HealthSampleDeletionForwarder(server: server, queue: nil)

            for type in Self.serverFoldedOrSummed.sorted() {
                #expect(await forwarder.forward(["F-\(type)"], ofType: type, requiring: lease) == nil)
            }
            #expect(await forwarder.forward(["W-ok"], ofType: DeletionFixture.weight, requiring: lease) == nil)

            #expect(server.sent == [["W-ok"]])
        }

        @Test("a replayed deletion the server refuses is dropped, not dead-lettered: it carries nothing to lose")
        func replayRefusalDropsTheRow() async throws {
            let wire = DeletionWire()
            wire.install()
            wire.answer(.refused)
            let api = DeletionFixture.api()
            let outbox = try DeletionFixture.outbox()
            try await outbox.enqueueHealthKitDeletion(
                ["W-7"],
                idempotencyKey: "a5-\(UUID().uuidString)",
                requiringCurrentOwner: DeletionFixture.owner
            )

            await DeletionFixture.replay(outbox: outbox, api: api).runOnce()

            #expect(wire.all.map(\.externalIds) == [["W-7"]])
            #expect(await outbox.snapshot.isEmpty)
            #expect(await outbox.deadLetterCount == 0)
        }
    }
#endif
