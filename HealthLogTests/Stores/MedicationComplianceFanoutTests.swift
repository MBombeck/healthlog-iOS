#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import Testing

    /// Every medication card gets its adherence, or the word that there is
    /// none; the placeholder never stays.
    ///
    /// A load asks for the figures when its list arrives and again when it is
    /// done. The second ask used to cancel the first and was then turned away
    /// by the window the first had opened, and a left tab cancelled its load
    /// in the same way. Nobody asked any more, and the card kept its grey bars.
    @MainActor
    @Suite("The adherence of the medication cards always arrives")
    struct MedicationComplianceFanoutTests {
        /// The server's side: holds every answer until the test opens it and
        /// answers with a rate that grows by one with every question. Like the
        /// real client it gives up at once when the asking task is cancelled.
        private actor Server {
            private(set) var asked = 0
            private var isOpen = false

            func open() {
                isOpen = true
            }

            func answer() async throws -> MedicationCompliancePayload {
                asked += 1
                let rate = asked
                while !isOpen {
                    try Task.checkCancellation()
                    await Task.yield()
                }
                let window = ComplianceWindowResult(
                    totalExpected: 1, taken: 1, skipped: 0, missed: 0, rate: rate, streak: 1
                )
                return MedicationCompliancePayload(compliance7: window, compliance30: window)
            }

            func waitUntilAsked(_ count: Int) async {
                let deadline = ContinuousClock.now + .seconds(20)
                while asked < count, ContinuousClock.now < deadline {
                    await Task.yield()
                }
                #expect(asked >= count)
            }
        }

        /// The batch route is not there (`StubAPIClient` refuses a download),
        /// so every card asks for itself.
        private func makeStore(
            _ server: Server, loads: OutlivingLoads, medications ids: [String] = ["lisinopril"]
        ) async throws -> MedicationsStore {
            let api = StubAPIClient()
            await api.setHandler { request in
                guard request is APIRequest<MedicationCompliancePayload> else {
                    throw HLError.unknown("unexpected request")
                }
                return try await server.answer()
            }
            let repo = try MedicationsRepository(api: api, outbox: OutboxQueue(inMemory: true))
            let store = MedicationsStore(repo: repo)
            store.complianceFreshness = LoadFreshness(network: NetworkReturn(), loads: loads)
            store._testForceSet(medications: ids.map {
                Medication(id: $0, name: $0, dose: "10 mg", schedule: MedicationSchedule(times: [TimeOfDay(hour: 8, minute: 0)]))
            })
            return store
        }

        @Test("a load that is cancelled halfway leaves its figures behind")
        func cancelledLoad() async throws {
            let server = Server()
            let store = try await makeStore(server, loads: OutlivingLoads())
            let lease = try #require(store.captureAuthenticatedSessionLease())
            let load = Task { await store.refreshAllCardComplianceSnapshotsThrottled(sessionLease: lease) }
            await server.waitUntilAsked(1)
            load.cancel()
            await load.value
            #expect(store.complianceCardSnapshots.isEmpty, "the load does not wait once it is cancelled")

            await server.open()
            await store.awaitAuthenticatedSessionQuiescence()
            #expect(store.complianceCardSnapshots["lisinopril"]?.rate30 == 1)
        }

        @Test("two asks of one load share one run")
        func secondAskJoins() async throws {
            let server = Server()
            let store = try await makeStore(server, loads: OutlivingLoads())
            let lease = try #require(store.captureAuthenticatedSessionLease())
            // The list arrives, then the load ends.
            store.startCardComplianceFanout(sessionLease: lease)
            await server.waitUntilAsked(1)
            let end = Task { await store.refreshAllCardComplianceSnapshotsThrottled(sessionLease: lease) }
            await server.open()
            await end.value
            #expect(store.complianceCardSnapshots["lisinopril"]?.rate30 == 1)
            #expect(await server.asked == 1)
        }

        @Test("a run that was cut off does not stand for the next one")
        func cutOffRunLeavesNoWindow() async throws {
            let server = Server()
            let loads = OutlivingLoads()
            let store = try await makeStore(server, loads: loads)
            let lease = try #require(store.captureAuthenticatedSessionLease())
            let first = store.startCardComplianceFanout(sessionLease: lease)
            await server.waitUntilAsked(1)
            loads.cancelAll()
            await first.value
            #expect(store.complianceCardSnapshots.isEmpty)

            await server.open()
            await store.refreshAllCardComplianceSnapshotsThrottled(sessionLease: lease)
            #expect(store.complianceCardSnapshots["lisinopril"]?.rate30 == 2)
        }

        @Test("doses marked in quick succession refresh every figure, the last one last")
        func marksInARow() async throws {
            let server = Server()
            let store = try await makeStore(server, loads: OutlivingLoads(), medications: ["a", "b"])
            let lease = try #require(store.captureAuthenticatedSessionLease())
            for id in ["a", "b", "a"] {
                store.scheduleComplianceRefresh(for: id, sessionLease: lease)
            }
            await server.open()
            await store.awaitAuthenticatedSessionQuiescence()
            #expect(store.complianceCardSnapshots["b"]?.rate30 == 2)
            #expect(store.complianceCardSnapshots["a"]?.rate30 == 3, "the figure after the last mark stands")
        }
    }

#endif
