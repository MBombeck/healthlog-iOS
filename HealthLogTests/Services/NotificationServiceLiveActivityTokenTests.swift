import Foundation
import Testing
#if canImport(UserNotifications) && canImport(UIKit) && canImport(ActivityKit)
    @testable import HealthLog
    import UserNotifications

    // swiftlint:disable force_unwrapping

    /// Wires the ActivityKit Live-Activity push token into the
    /// existing `POST /api/devices` registration so the server (≥ v1.17.1) can
    /// send a direct `apns-push-type: liveactivity` `end`/`update` push to a
    /// running medication Live Activity.
    ///
    /// These tests pin the iOS contract:
    ///   - The `/api/devices` body carries `liveActivityPushToken` when a token
    ///     is cached at registration time (and omits it when none is cached).
    ///   - A *new* LA token arriving at the sink re-fires the registration; an
    ///     unchanged token does not (idempotent — no spam).
    ///   - The silent `MEDICATION_INTAKE_SYNC` push parses + dispatches a
    ///     force-reconcile (the inbound side the server already drives).
    @Suite("NotificationService — Live-Activity push-token registration (W-B189 #22)", .serialized, .mockURLSession)
    @MainActor
    struct NotificationServiceLiveActivityTokenTests {
        private static let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "0.14.1",
            buildNumber: "189"
        )

        private func makeAPI() -> APIClient {
            let keychain = InMemoryKeychain()
            try? keychain.setString("token", forKey: KeychainKey.authToken)
            return APIClient(
                environment: Self.env,
                keychain: keychain,
                sessionConfiguration: .mock()
            )
        }

        private func makeDefaults() -> UserDefaults {
            let suiteName = "test.notif.laToken.\(UUID().uuidString)"
            return UserDefaults(suiteName: suiteName)!
        }

        private func makeService(
            api: APIClient,
            defaults: UserDefaults,
            backgroundSync: BackgroundSyncCoordinator? = nil
        ) -> NotificationService {
            let appRouter = AppRouter()
            let deepLinks = DeepLinkRouter(router: appRouter, isAuthenticated: { true })
            return NotificationService(
                api: api,
                environment: Self.env,
                keychain: InMemoryKeychain(),
                deepLinks: deepLinks,
                backgroundSync: backgroundSync,
                defaults: defaults
            )
        }

        nonisolated static func okResponse(_ req: URLRequest, status: Int = 200) -> HTTPURLResponse {
            HTTPURLResponse(
                url: req.url!,
                statusCode: status,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
        }

        /// A request-body recorder shared with the off-actor `MockURLProtocol`
        /// handler. Drains the body stream so we can assert the encoded fields.
        private final class BodyRecorder: @unchecked Sendable {
            private let lock = NSLock()
            private var bodies: [Data] = []
            func record(_ data: Data) {
                lock.withLock { bodies.append(data) }
            }

            var count: Int {
                lock.withLock { bodies.count }
            }

            var isEmpty: Bool {
                lock.withLock { bodies.isEmpty }
            }

            var last: Data? {
                lock.withLock { bodies.last }
            }

            func decodedLast() -> [String: Any]? {
                guard let data = last,
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
                return obj
            }
        }

        // MARK: - Body carries liveActivityPushToken

        @Test("POST /api/devices includes liveActivityPushToken when a token is cached")
        func bodyIncludesLiveActivityToken() async {
            let recorder = BodyRecorder()
            MockURLProtocol.install { req in
                if let body = req.httpBody ?? req.bodyStreamData() {
                    recorder.record(body)
                }
                return (Self.okResponse(req), Data())
            }
            let svc = makeService(api: makeAPI(), defaults: makeDefaults())

            // Cache a per-activity update token BEFORE the APNs registration so
            // the registration body picks it up. (didReceiveActivityUpdateToken
            // also triggers a re-register, but there is no cached APNs token yet,
            // so that path is a no-op — the registration below is the first POST.)
            await svc.didReceiveActivityUpdateToken("deadbeefcafef00d", owner: Self.owner("med_abc"))
            #expect(recorder.isEmpty) // no APNs token yet → no POST

            // Now the APNs token arrives → first real POST carries the LA token.
            await svc.didRegister(deviceToken: Data(repeating: 0xAB, count: 64))

            #expect(recorder.count == 1)
            let body = recorder.decodedLast()
            #expect(body?["liveActivityPushToken"] as? String == "deadbeefcafef00d")
            #expect(body?["apnsToken"] is String)
        }

        @Test("POST /api/devices omits liveActivityPushToken when none is cached")
        func bodyOmitsTokenWhenAbsent() async {
            let recorder = BodyRecorder()
            MockURLProtocol.install { req in
                if let body = req.httpBody ?? req.bodyStreamData() {
                    recorder.record(body)
                }
                return (Self.okResponse(req), Data())
            }
            let svc = makeService(api: makeAPI(), defaults: makeDefaults())

            await svc.didRegister(deviceToken: Data(repeating: 0xAB, count: 64))

            #expect(recorder.count == 1)
            let body = recorder.decodedLast()
            // The field is omitted (not `null`) so pre-1.17.1 servers see the
            // unchanged body shape.
            #expect(body?.keys.contains("liveActivityPushToken") == false)
        }

        // MARK: - Locale follows the app language

        /// The push copy the server picks for this device must match the
        /// interface the person reads. `Locale.current` is the device
        /// language and can name one the app does not ship (or differ from a
        /// per-app language), so the body carries ``AppLanguage`` with the
        /// device region.
        @Test("POST /api/devices sends the app language, not the device locale", arguments: AppLanguage.allCases)
        func bodyLocaleIsAppLanguage(_ language: AppLanguage) async {
            let recorder = BodyRecorder()
            MockURLProtocol.install { req in
                if let body = req.httpBody ?? req.bodyStreamData() {
                    recorder.record(body)
                }
                return (Self.okResponse(req), Data())
            }
            let svc = makeService(api: makeAPI(), defaults: makeDefaults())

            await AppLanguage.$pinned.withValue(language) {
                await svc.didRegister(deviceToken: Data(repeating: 0xCD, count: 32))
            }

            #expect(recorder.count == 1)
            let locale = recorder.decodedLast()?["locale"] as? String
            #expect(locale == language.regionTag)
            #expect(locale?.hasPrefix(language.rawValue) == true)
        }

        // MARK: - Re-registration on token change

        @Test("A new LA token after APNs registration re-fires POST /api/devices")
        func newTokenReRegisters() async {
            let recorder = BodyRecorder()
            MockURLProtocol.install { req in
                if let body = req.httpBody ?? req.bodyStreamData() {
                    recorder.record(body)
                }
                return (Self.okResponse(req), Data())
            }
            let svc = makeService(api: makeAPI(), defaults: makeDefaults())

            // 1) First the APNs token registers (no LA token yet).
            await svc.didRegister(deviceToken: Data(repeating: 0xAB, count: 64))
            #expect(recorder.count == 1)
            #expect(recorder.decodedLast()?.keys.contains("liveActivityPushToken") == false)

            // 2) A LA update token arrives → idempotent re-register with the
            //    cached APNs token, now carrying the LA token.
            await svc.didReceiveActivityUpdateToken("aa11bb22cc33", owner: Self.owner("med_x"))
            #expect(recorder.count == 2)
            #expect(recorder.decodedLast()?["liveActivityPushToken"] as? String == "aa11bb22cc33")
        }

        @Test("An unchanged LA token does not re-fire POST /api/devices (idempotent)")
        func unchangedTokenDoesNotSpam() async {
            let recorder = BodyRecorder()
            MockURLProtocol.install { req in
                if let body = req.httpBody ?? req.bodyStreamData() {
                    recorder.record(body)
                }
                return (Self.okResponse(req), Data())
            }
            let svc = makeService(api: makeAPI(), defaults: makeDefaults())

            await svc.didRegister(deviceToken: Data(repeating: 0xAB, count: 64))
            #expect(recorder.count == 1)

            // Same token twice → first re-registers, second is deduped away.
            await svc.didReceiveActivityUpdateToken("aa11bb22cc33", owner: Self.owner("med_x"))
            #expect(recorder.count == 2)
            await svc.didReceiveActivityUpdateToken("aa11bb22cc33", owner: Self.owner("med_x"))
            #expect(recorder.count == 2) // unchanged → no extra POST
        }

        // MARK: - The push-to-start token outlives the process (device finding 25.11.)

        private func recordingPosts() -> BodyRecorder {
            let recorder = BodyRecorder()
            MockURLProtocol.install { req in
                if let body = req.httpBody ?? req.bodyStreamData() {
                    recorder.record(body)
                }
                return (Self.okResponse(req), Data())
            }
            return recorder
        }

        @Test("update path: a launch in which iOS reports no token still registers the one it reported before")
        func startTokenSurvivesRelaunch() async {
            let recorder = recordingPosts()
            let defaults = makeDefaults()
            let apns = Data(repeating: 0xAB, count: 64)

            // The old build's launch: iOS reported the token, the row got it.
            let earlier = makeService(api: makeAPI(), defaults: defaults)
            await earlier.didRegister(deviceToken: apns)
            await earlier.didReceivePushToStartToken("5747a27e")
            #expect(recorder.decodedLast()?["liveActivityPushToken"] as? String == "5747a27e")
            let sent = recorder.count

            // The update's launch: no token from iOS, and the server's row is
            // a new one. Nothing changed for the day's dedup, the POST goes out
            // all the same and carries the token.
            let updated = makeService(api: makeAPI(), defaults: defaults)
            await updated.didRegister(deviceToken: apns)
            #expect(recorder.count == sent + 1)
            #expect(recorder.decodedLast()?["liveActivityPushToken"] as? String == "5747a27e")

            // Once per launch: the next foreground of the same process is deduped.
            await updated.didRegister(deviceToken: apns)
            #expect(recorder.count == sent + 1)
        }

        @Test("a relaunch without any Live Activity token keeps the day's dedup")
        func relaunchWithoutTokenStaysDeduped() async {
            let recorder = recordingPosts()
            let defaults = makeDefaults()
            let apns = Data(repeating: 0xAB, count: 64)
            await makeService(api: makeAPI(), defaults: defaults).didRegister(deviceToken: apns)
            #expect(recorder.count == 1)
            await makeService(api: makeAPI(), defaults: defaults).didRegister(deviceToken: apns)
            #expect(recorder.count == 1)
        }

        @Test("a token iOS reports again unchanged is neither stored twice nor posted twice")
        func sameStartTokenAgain() async {
            let recorder = recordingPosts()
            let defaults = makeDefaults()
            let svc = makeService(api: makeAPI(), defaults: defaults)
            await svc.didRegister(deviceToken: Data(repeating: 0xAB, count: 64))
            await svc.didReceivePushToStartToken("5747a27e")
            let sent = recorder.count
            await svc.didReceivePushToStartToken("5747a27e")
            #expect(recorder.count == sent)
            #expect(defaults.string(forKey: NotificationService.liveActivityStartTokenDefaultsKey) == "5747a27e")
        }

        static func owner(_ medicationId: String, activity: String? = nil, slot: TimeInterval = 1_800_000_000) -> LiveActivityTokenOwner {
            LiveActivityTokenOwner(
                activityID: activity ?? "act-\(medicationId)",
                medicationId: medicationId,
                slot: Date(timeIntervalSince1970: slot)
            )
        }

        @Test("#188: the reported token is the running Activity's, ended ones drop out")
        func tokenOfRunningActivity() async {
            let svc = makeService(api: makeAPI(), defaults: makeDefaults())
            await svc.didReceivePushToStartToken("p2s")
            // Two medications: the earlier slot is the dose the plan surfaces.
            await svc.didReceiveActivityUpdateToken("late", owner: Self.owner("med_b", slot: 1_800_007_200))
            await svc.didReceiveActivityUpdateToken("early", owner: Self.owner("med_a", slot: 1_800_000_000))
            #expect(svc.currentLiveActivityPushToken == "early")
            // Ending it hands over to the remaining running Activity, never the ended one.
            await svc.didEndActivity(activityID: "act-med_a")
            #expect(svc.currentLiveActivityPushToken == "late")
            // At launch only the Activities still running keep a token.
            await svc.retainActivities(ids: [])
            #expect(svc.currentLiveActivityPushToken == "p2s")
        }

        @Test("#188: an ended Activity's token change re-registers without it")
        func endReRegisters() async {
            let recorder = BodyRecorder()
            MockURLProtocol.install { req in
                if let body = req.httpBody ?? req.bodyStreamData() { recorder.record(body) }
                return (Self.okResponse(req), Data())
            }
            let svc = makeService(api: makeAPI(), defaults: makeDefaults())
            await svc.didRegister(deviceToken: Data(repeating: 0xAB, count: 64))
            await svc.didReceiveActivityUpdateToken("aa11bb22cc33", owner: Self.owner("med_x"))
            #expect(recorder.decodedLast()?["liveActivityPushToken"] as? String == "aa11bb22cc33")
            await svc.didEndActivity(activityID: "act-med_x")
            #expect(recorder.count == 3)
            #expect(recorder.decodedLast()?.keys.contains("liveActivityPushToken") == false)
            // Unknown Activity: nothing to drop, no POST.
            await svc.didEndActivity(activityID: "gone")
            #expect(recorder.count == 3)
        }

        @Test("currentLiveActivityPushToken prefers update token, falls back to push-to-start")
        func tokenPreferenceOrder() async {
            let svc = makeService(api: makeAPI(), defaults: makeDefaults())

            // Only a push-to-start token cached → it is the current token.
            await svc.didReceivePushToStartToken("p2s-token")
            #expect(svc.currentLiveActivityPushToken == "p2s-token")

            // An update token takes precedence (it can push a *running* Activity).
            await svc.didReceiveActivityUpdateToken("update-token", owner: Self.owner("med_a"))
            #expect(svc.currentLiveActivityPushToken == "update-token")
        }

        // MARK: - Inbound silent-push verification (MEDICATION_INTAKE_SYNC)

        @Test("MEDICATION_INTAKE_SYNC silent push parses payload + triggers reconcile")
        func intakeSyncTriggersReconcile() async {
            MockURLProtocol.install { req in (Self.okResponse(req), Data()) }

            let coordinator = BackgroundSyncCoordinator(healthKit: nil)
            let reconcileRan = ReconcileFlag()
            coordinator.attachMedicationReconcileHook {
                await reconcileRan.set()
            }
            let svc = makeService(
                api: makeAPI(),
                defaults: makeDefaults(),
                backgroundSync: coordinator
            )

            // Exact payload shape the server (≥ 1.17.1) dispatches.
            let userInfo: [AnyHashable: Any] = [
                "aps": ["content-available": 1],
                "eventType": "MEDICATION_INTAKE_SYNC",
                "medicationId": "med_abc",
                "scheduledFor": "2026-06-14T09:00:00.000Z"
            ]
            // Confirm the parser extracts the fields the handler routes on.
            let parsed = APNsPayload.parse(userInfo: userInfo)
            #expect(parsed?.eventType == "MEDICATION_INTAKE_SYNC")
            #expect(parsed?.medicationId == "med_abc")
            #expect(parsed?.scheduledFor != nil)

            let result = await svc.didReceiveSilentNotification(
                userInfo: RemoteNotificationUserInfo(userInfo)
            )

            #expect(await reconcileRan.value == true)
            #expect(result == .newData)
        }

        /// Records the order the silent-push hooks ran in.
        private actor StepLog {
            private(set) var steps: [String] = []
            func add(_ step: String) {
                steps.append(step)
            }
        }

        @Test("#188 (3): intake sync reconciles meds, then awaits the Live Activity, then tops up")
        func intakeSyncOrder() async {
            MockURLProtocol.install { req in (Self.okResponse(req), Data()) }
            let coordinator = BackgroundSyncCoordinator(healthKit: nil)
            let log = StepLog()
            coordinator.attachReminderTopUpHook { await log.add("topUp") }
            coordinator.attachMedicationReconcileHook {
                // A slow reload: the Live Activity must still wait for it.
                try? await Task.sleep(for: .milliseconds(50))
                await log.add("meds")
            }
            coordinator.attachLiveActivityReconcileHook { await log.add("liveActivity") }
            let svc = makeService(api: makeAPI(), defaults: makeDefaults(), backgroundSync: coordinator)

            let result = await svc.didReceiveSilentNotification(userInfo: RemoteNotificationUserInfo([
                "aps": ["content-available": 1],
                "eventType": "MEDICATION_INTAKE_SYNC"
            ]))

            // Everything ran before the handler answered, in this order.
            #expect(await log.steps == ["meds", "liveActivity", "topUp"])
            #expect(result == .newData)
        }

        @Test("#188 (3): a non-intake push never runs the Live Activity reconcile")
        func otherPushSkipsLiveActivity() async {
            MockURLProtocol.install { req in (Self.okResponse(req), Data()) }
            let coordinator = BackgroundSyncCoordinator(healthKit: nil)
            let log = StepLog()
            coordinator.attachReminderTopUpHook { await log.add("topUp") }
            coordinator.attachLiveActivityReconcileHook { await log.add("liveActivity") }
            let svc = makeService(api: makeAPI(), defaults: makeDefaults(), backgroundSync: coordinator)
            _ = await svc.didReceiveSilentNotification(userInfo: RemoteNotificationUserInfo([
                "aps": ["content-available": 1],
                "eventType": "SOMETHING_ELSE"
            ]))
            #expect(await log.steps == ["topUp"])
        }

        @Test("Non-intake silent push does not trigger reconcile")
        func unrelatedSilentPushIsNoop() async {
            MockURLProtocol.install { req in (Self.okResponse(req), Data()) }

            let coordinator = BackgroundSyncCoordinator(healthKit: nil)
            let reconcileRan = ReconcileFlag()
            coordinator.attachMedicationReconcileHook {
                await reconcileRan.set()
            }
            let svc = makeService(
                api: makeAPI(),
                defaults: makeDefaults(),
                backgroundSync: coordinator
            )

            let userInfo: [AnyHashable: Any] = [
                "aps": ["content-available": 1],
                "eventType": "SOME_OTHER_EVENT"
            ]
            let result = await svc.didReceiveSilentNotification(
                userInfo: RemoteNotificationUserInfo(userInfo)
            )

            #expect(await reconcileRan.value == false)
            #expect(result == .noData)
        }
    }

    /// Actor flag so the off-isolation reconcile hook can flip + the test can
    /// read it without a data race.
    private actor ReconcileFlag {
        private(set) var value = false
        func set() {
            value = true
        }
    }

    // MARK: - URLRequest body-stream helper

    private extension URLRequest {
        /// `URLProtocol` pipes the POST body through `httpBodyStream`, leaving
        /// `httpBody` nil. Drain it synchronously — requests here are < 1 KB.
        func bodyStreamData() -> Data? {
            guard let stream = httpBodyStream else { return nil }
            stream.open()
            defer { stream.close() }
            var data = Data()
            let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
            defer { buf.deallocate() }
            while stream.hasBytesAvailable {
                let read = stream.read(buf, maxLength: 4096)
                if read <= 0 { break }
                data.append(buf, count: read)
            }
            return data.isEmpty ? nil : data
        }
    }

    // swiftlint:enable force_unwrapping
#endif
