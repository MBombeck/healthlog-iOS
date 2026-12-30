// swiftlint:disable force_unwrapping

#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import Testing

    /// **Beta 328, images 51 to 60: the truth about a dose on the card.**
    ///
    /// A dose marked on the card books its take under the optimistic row of
    /// the slot (`synth:` id) and in the shared ledger. Deleting the entry
    /// under "All entries" named the server's event id, so only a today row
    /// with exactly that id left the list; the optimistic row stayed taken and
    /// the card kept its check. And "Letzte Einnahme" on the card read only
    /// the list's `lastTakenAt`, so a take of a moment ago stood as "—" while
    /// the detail screen said "heute, 06:28".
    @Suite("A deleted take leaves the card", .serialized)
    @MainActor
    struct DeletedTakeLeavesCardTests {
        private nonisolated static let medicationID = "med-e"
        private nonisolated static let eventID = "evt-server-1"
        /// 2026-11-26 21:13Z, the evening slot of "Test Medication E".
        private nonisolated static let slot = Date(timeIntervalSince1970: 1_795_727_580)
        private nonisolated static let takenAt = slot.addingTimeInterval(-15 * 3600)

        private static func shadow(status: IntakeStatus = .taken, slot: Date = slot) -> MedicationIntake {
            MedicationIntake(
                id: MedicationIntake.synthesizedPlaceholderID(medicationId: medicationID, scheduledAt: slot),
                medicationId: medicationID,
                scheduledAt: slot,
                takenAt: status == .taken ? takenAt : nil,
                status: status,
                snoozedUntil: nil
            )
        }

        private static func serverRow(id: String, status: IntakeStatus, medicationId: String = medicationID) -> MedicationIntake {
            MedicationIntake(
                id: id,
                medicationId: medicationId,
                scheduledAt: slot,
                takenAt: status == .taken ? takenAt : nil,
                status: status,
                snoozedUntil: nil
            )
        }

        // MARK: Which rows go

        @Test("the deleted event's row and this device's optimistic take of the same slot go, nothing else")
        func rowsThatGo() {
            let rows = [
                Self.serverRow(id: Self.eventID, status: .taken),
                Self.shadow(),
                Self.shadow(slot: Self.slot.addingTimeInterval(-12 * 3600)),
                Self.serverRow(id: "evt-other", status: .pending),
                Self.serverRow(id: "evt-other-med", status: .taken, medicationId: "med-d")
            ]
            let gone = MedicationsStore.rowsSettledByDeletedIntake(
                eventId: Self.eventID, medicationId: Self.medicationID, slotAt: Self.slot, in: rows
            )
            #expect(gone == [Self.eventID, Self.shadow().id])
            // Without the slot only the named row goes, as before.
            let named = MedicationsStore.rowsSettledByDeletedIntake(
                eventId: Self.eventID, medicationId: Self.medicationID, slotAt: nil, in: rows
            )
            #expect(named == [Self.eventID])
            // An open placeholder holds no take and stays.
            let open = MedicationsStore.rowsSettledByDeletedIntake(
                eventId: Self.eventID, medicationId: Self.medicationID, slotAt: Self.slot, in: [Self.shadow(status: .pending)]
            )
            #expect(open.isEmpty)
        }

        // MARK: The store

        private func makeStore(_ session: MockURLProtocolSession, ledger: ResolvedDoseLedger) throws -> MedicationsStore {
            let keychain = InMemoryKeychain()
            try? keychain.setString("token", forKey: KeychainKey.authToken)
            let environment = AppEnvironment(baseURL: session.baseURL, bundleID: "dev.healthlog.app", appVersion: "1.7.0", buildNumber: "1")
            let api = APIClient(environment: environment, keychain: keychain, sessionConfiguration: session.configuration)
            let repo = try MedicationsRepository(
                api: api,
                outbox: OutboxQueue(inMemory: true),
                capabilitySuite: MedicationsRepository.checksDeletes
            )
            let store = MedicationsStore(repo: repo)
            store.resolvedDoseLedger = ledger
            return store
        }

        @Test("beta 328: deleting the entry takes the card's check, the ledger's take and the last-taken value with it")
        func deleteClearsEveryHolder() async throws {
            let session = MockURLProtocolSession()
            defer { session.invalidate() }
            session.install { request in
                (
                    HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    Data(#"{"data":null}"#.utf8)
                )
            }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("ledger-\(UUID().uuidString).json")
            defer { try? FileManager.default.removeItem(at: url) }
            let ledger = ResolvedDoseLedger(url: url)
            ledger.record(ResolvedDose(
                medicationId: Self.medicationID,
                slotAt: Self.slot,
                takenAt: Self.takenAt,
                source: "IOS",
                intakeId: Self.shadow().id,
                outcome: .taken,
                origin: ResolvedDose.ownWriteOrigin,
                writeKey: "key-1"
            ))
            #expect(!ledger.read().isEmpty)
            let store = try makeStore(session, ledger: ledger)
            // The card's state after the take: the optimistic row of the slot, taken.
            store._testForceSet(todayIntakes: [Self.shadow()])
            #expect(MedicationDueRule.allDosesSettled(medicationId: Self.medicationID, todayIntakes: store.todayIntakes))
            var changes = 0
            store.onIntakesDidChange = { changes += 1 }

            let outcome = await store.deleteIntake(
                medicationId: Self.medicationID,
                eventId: Self.eventID,
                seen: .versionTwo,
                slotAt: Self.slot
            )

            #expect(outcome == .success)
            #expect(!store.todayIntakes.contains { $0.medicationId == Self.medicationID && $0.status == .taken })
            #expect(!MedicationDueRule.allDosesSettled(medicationId: Self.medicationID, todayIntakes: store.todayIntakes), "no check")
            #expect(ledger.read().isEmpty, "the widget and the Live Activity no longer resolve the dose from the ledger")
            #expect(changes >= 1, "badge, widget and Live Activity are told")
        }

        // MARK: Last taken on the card

        private static func medication(lastTakenAt: Date?) throws -> Medication {
            let schedule = try JSONDecoder().decode(MedicationSchedule.self, from: Data(#"{"times":[]}"#.utf8))
            return Medication(id: medicationID, name: "Test Medication E", dose: "1 tablet", schedule: schedule, lastTakenAt: lastTakenAt)
        }

        @Test("image 51: a take of today shows on the card as in the detail, even before the list's lastTakenAt knows it")
        func lastTakenMatchesDetail() throws {
            let stale = try Self.medication(lastTakenAt: nil)
            #expect(ActiveMedicationsSection.lastTakenAt(medication: stale, todayIntakes: [Self.shadow()]) == Self.takenAt)
            // The detail screen's rule, the same value.
            #expect(
                ActiveMedicationsSection.lastTakenAt(medication: stale, todayIntakes: [Self.shadow()])
                    == MedicationHeroSection.lastTaken(nil, latestHistoryTake: Self.takenAt)
            )
            // An older take on the list stays when today has none; a skip is no take.
            let earlier = Self.takenAt.addingTimeInterval(-86400)
            let known = try Self.medication(lastTakenAt: earlier)
            #expect(ActiveMedicationsSection.lastTakenAt(medication: known, todayIntakes: [Self.shadow(status: .skipped)]) == earlier)
            #expect(ActiveMedicationsSection.lastTakenAt(medication: known, todayIntakes: [Self.shadow()]) == Self.takenAt)
            // Another medication's take is not this card's.
            #expect(ActiveMedicationsSection.lastTakenAt(
                medication: stale,
                todayIntakes: [Self.serverRow(id: "x", status: .taken, medicationId: "med-d")]
            ) == nil)
            // After the delete the take is gone from today's rows, and from the card.
            #expect(ActiveMedicationsSection.lastTakenAt(medication: stale, todayIntakes: []) == nil)
        }
    }

#endif
