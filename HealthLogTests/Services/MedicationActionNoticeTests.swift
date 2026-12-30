#if canImport(UserNotifications) && canImport(UIKit)
    import Foundation
    @testable import HealthLog
    import Testing
    import UserNotifications

    // swiftlint:disable force_unwrapping

    /// **"Taken" or "Skip" on a banner or alarm never fails in silence.**
    ///
    /// Both close with the press. A refused dose only reached the log.
    @MainActor
    @Suite("A refused dose on a banner or alarm says so", .serialized, .mockURLSession)
    struct MedicationActionNoticeTests {
        /// A reminder that rang a quarter of an hour ago. A slot far ahead would
        /// go out as an extra dose, on another route.
        private nonisolated static let slot = Date(timeIntervalSince1970: (Date.now.timeIntervalSince1970 - 900).rounded())
        private nonisolated static let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!, cfAccessClientID: nil, cfAccessClientToken: nil,
            bundleID: "dev.healthlog.app", appVersion: "0.1.0", buildNumber: "1"
        )

        /// Every notice the action posts.
        private func notices(during work: () async throws -> Void) async rethrows -> [UNNotificationRequest] {
            let before = MedicationActionNotice.post
            defer { MedicationActionNotice.post = before }
            var posted: [UNNotificationRequest] = []
            MedicationActionNotice.post = { posted.append($0) }
            try await work()
            return posted
        }

        private func service(failing error: HLError?) throws -> NotificationService {
            let keychain = InMemoryKeychain()
            let api = AnsweringAPIClient(error: error)
            return try NotificationService(
                api: APIClient(environment: Self.env, keychain: keychain, sessionConfiguration: .mock()),
                environment: Self.env, keychain: keychain,
                deepLinks: DeepLinkRouter(router: AppRouter(), isAuthenticated: { true }),
                medicationsRepo: MedicationsRepository(api: api, outbox: OutboxQueue(inMemory: true))
            )
        }

        private func payload(medicationId: String? = "med-1") -> APNsPayload {
            APNsPayload(
                title: nil, body: nil, eventType: "MEDICATION_REMINDER", metricType: nil, deepLink: nil,
                medicationId: medicationId, scheduledFor: Self.slot
            )
        }

        @Test("refused for good: a notice, on both buttons", arguments: ["med.taken", "med.skipped"])
        func refused(action: String) async throws {
            let service = try service(failing: .server(status: 422, code: "medications.intake.refused", message: "no"))
            let payload = payload()
            let posted = await notices { await service.dispatchAction(actionID: action, payload: payload) }
            #expect(posted.count == 1)
            let content = try #require(posted.first?.content)
            #expect(content.title == String(localized: "med.action_not_saved.title"))
            #expect(content.userInfo["medicationId"] as? String == "med-1", "the tap opens the dose")
            #expect(content.categoryIdentifier.isEmpty, "no second Taken on it")
        }

        @Test("saved or on its way: nothing to say", arguments: ["med.taken", "med.skipped"], [nil, HLError.offline])
        func quiet(action: String, error: HLError?) async throws {
            let service = try service(failing: error)
            let payload = payload()
            let posted = await notices { await service.dispatchAction(actionID: action, payload: payload) }
            #expect(posted.isEmpty, "\(posted.map(\.content.title))")
        }

        @Test("a reminder that names no medication is answered too")
        func withoutMedication() async throws {
            let service = try service(failing: nil)
            let payload = payload(medicationId: nil)
            let posted = await notices {
                await service.dispatchAction(actionID: NotificationService.actionMedicationTaken, payload: payload)
            }
            #expect(posted.map(\.content.title) == [String(localized: "med.action_not_saved.title")])
        }

        @Test("the identifiers above are the buttons'")
        func identifiers() {
            #expect(NotificationService.actionMedicationTaken == "med.taken")
            #expect(NotificationService.actionMedicationSkipped == "med.skipped")
        }

        @Test("the outcome of every error, and the notice of every outcome")
        func outcomes() {
            let already = MedicationAlreadyTaken(takenAt: Self.slot, source: "TELEGRAM")
            let cases: [(Error?, MedicationActionNotice.Outcome)] = [
                (nil, .recorded), (HLError.offline, .queued), (already, .alreadyTaken(already)),
                (HLError.server(status: 404, code: nil, message: ""), .notSaved), (CocoaError(.fileNoSuchFile), .notSaved)
            ]
            for (error, expected) in cases {
                #expect(MedicationActionNotice.outcome(of: error) == expected)
            }
            #expect(MedicationActionNotice.request(for: .recorded, medicationId: "m") == nil)
            #expect(MedicationActionNotice.request(for: .queued, medicationId: "m") == nil)
            #expect(MedicationActionNotice.request(for: .alreadyTaken(already), medicationId: "m")?.content.interruptionLevel == .passive)
            #expect(MedicationActionNotice.request(for: .notSaved, medicationId: "m", scheduledFor: Self.slot)?.content.sound != nil)
            // One that waited in the queue says where to send it again.
            let waited = MedicationActionNotice.request(for: .notSaved, medicationId: "m", waited: true)?.content
            #expect(waited?.body == String(localized: "med.dose_not_saved.body"))
        }

        /// Every button outside the app that records a dose answers for the
        /// error: with this notice, with the widget's note or in a sentence.
        @Test("no button outside the app keeps a refusal to itself")
        func everyWriteAnswers() throws {
            let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            let intents = root.appending(path: "HealthLog/Intents")
            var files = try FileManager.default.contentsOfDirectory(at: intents, includingPropertiesForKeys: nil)
            files.append(root.appending(path: "HealthLog/Services/NotificationService+Handler.swift"))
            var checked = 0
            for file in files {
                let source = try String(contentsOf: file, encoding: .utf8)
                let writes = source.components(separatedBy: "epo.recordFromReminder").count - 1
                guard writes > 0 else { continue }
                checked += 1
                let answers = ["MedicationActionNotice.outcome(of:", "WidgetDoseOutcomeStore", "commitOutcome(", "dialog:"]
                #expect(answers.contains { source.contains($0) }, "\(file.lastPathComponent)")
                // A widget, a control and a Live Activity show it for a moment at most.
                if ["WidgetDoseOutcomeStore", "commitOutcome("].contains(where: source.contains) {
                    #expect(source.contains("OwnDoseWrite.onUnsaved?("), "\(file.lastPathComponent)")
                }
                if file.lastPathComponent == "NotificationService+Handler.swift" {
                    #expect(source.components(separatedBy: "await answerUnrecorded(error").count - 1 == writes)
                }
            }
            #expect(checked >= 6)
        }

        #if canImport(AlarmKit)
            @Test("the alarm's Taken says it as well, refused or signed out", arguments: [true, false])
            func alarm(signedIn: Bool) async throws {
                let keychain = InMemoryKeychain()
                if signedIn { try keychain.setString("test-bearer", forKey: KeychainKey.authToken) }
                let api = AnsweringAPIClient(error: .server(status: 422, code: "refused", message: "no"))
                let outbox = try OutboxQueue(inMemory: true)
                IntentDependencies.testOverride = IntentDependencies.Resolved(
                    keychain: keychain, api: api, outbox: outbox,
                    measurementsRepo: MeasurementsRepository(api: api, outbox: outbox),
                    medicationsRepo: MedicationsRepository(api: api, outbox: outbox),
                    moodRepo: MoodRepository(api: api, outbox: outbox)
                )
                let onAction = MedicationAlarmActions.onAction
                MedicationAlarmActions.onAction = nil
                defer {
                    IntentDependencies.testOverride = nil
                    MedicationAlarmActions.onAction = onAction
                }
                let posted = try await notices {
                    _ = try await MedTakenAlarmIntent(medicationId: "med-1", scheduledFor: .now, accountSlot: nil).perform()
                }
                #expect(posted.map(\.content.title) == [String(localized: "med.action_not_saved.title")])
            }
        #endif
    }

    // swiftlint:enable force_unwrapping

    /// Answers the intake routes, or fails with one error.
    private struct AnsweringAPIClient: APIClientProtocol {
        let error: HLError?

        func send<T: Decodable & Sendable>(_ request: APIRequest<T>) async throws -> T {
            if let error { throw error }
            // A skip asks first whether the dose was taken (#366).
            let json = request.path.hasSuffix("/dose-history")
                ? #"{"from":"2026-12-23T00:00:00Z","to":"2026-12-25T00:00:00Z","rows":[]}"#
                : #"{"processed":1,"inserted":1,"duplicates":0,"entries":[{"index":0,"status":"inserted","id":"i-1","reason":null}]}"#
            return try JSONDecoder.hlDefault.decode(T.self, from: Data(json.utf8))
        }

        func sendVoid(_: APIRequest<EmptyPayload>) async throws {
            if let error { throw error }
        }

        func download(_: APIRequest<Data>) async throws -> (Data, HTTPURLResponse) {
            throw HLError.offline
        }
    }
#endif
