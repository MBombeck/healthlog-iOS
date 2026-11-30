import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// BUGHUNT-3 (a review kept with the maintainer): the
/// app findings H2, M3, M4, M5, M6, M12, M13 and F1, each held to the server
/// side it was read against (`origin/main` 1.49.x and `release/v1.50.0`).
@Suite("BUGHUNT-3 contract")
struct BugHunt3ContractTests {}

// MARK: - H2 Körpergröße mit Nachkommastelle

extension BugHunt3ContractTests {
    @MainActor
    @Suite("H2: heightCm is a Float on the server")
    struct HeightIsFractional {
        /// `GET /api/user/profile` for an account whose height the web stored
        /// from feet and inches (70 in = 177.8 cm).
        static let profileEnvelope = #"""
        {"data":{
          "username":"anna","displayName":"Anna","email":"anna@example.com",
          "dateOfBirth":"1990-04-02T00:00:00.000Z","gender":"FEMALE","heightCm":177.8,
          "locale":"de","timezone":"Europe/Berlin","timeFormat":"H24","dateFormat":"DMY",
          "moodReminderEnabled":true,"fullName":"Anna Beispiel","insurerName":"AOK",
          "insurerIkNumber":"109519005","insuranceNumber":"A123456780","modules":{}
        },"error":null}
        """#

        @Test("A fractional height decodes, and the whole profile with it")
        func fractionalHeightDecodes() throws {
            let envelope = try JSONDecoder.hlDefault.decode(
                APIEnvelope<UserProfile>.self, from: Data(Self.profileEnvelope.utf8)
            )
            let profile = try #require(envelope.data)
            #expect(profile.heightCm.map { Double($0) } == 177.8)
            #expect(profile.heightCmRounded == 178)
            #expect(profile.displayName == "Anna")
            #expect(profile.insuranceNumber == "A123456780")
            #expect(profile.timeFormat == "H24")
        }

        @Test("The PATCH answer with a fractional height decodes")
        func fractionalHeightInPatchAnswer() throws {
            let json = #"""
            {"data":{"username":"anna","displayName":"Anna","email":null,"dateOfBirth":null,
              "gender":null,"heightCm":165.1,"locale":"de","timezone":"Europe/Berlin",
              "timeFormat":"AUTO","dateFormat":"AUTO","moodReminderEnabled":false,"fullName":null,
              "insurerName":null,"insurerIkNumber":null,"hasInsuranceNumber":false},"error":null}
            """#
            let envelope = try JSONDecoder.hlDefault.decode(
                APIEnvelope<ProfilePatchResult>.self, from: Data(json.utf8)
            )
            let result = try #require(envelope.data)
            #expect(result.profile.heightCmRounded == 165)
        }

        /// Update path: the profile row the previous build cached (its
        /// encoder wrote the height as an integer) is what the new build
        /// reads first on launch, through the same SWR call the settings
        /// store makes.
        @Test("A profile cached by the previous build still paints from the cache")
        func previousBuildCacheStillDecodes() async throws {
            let previousBuildRow = Data(#"""
            {"username":"anna","displayName":"Anna","email":"anna@example.com",
             "dateOfBirth":"1990-04-02T00:00:00Z","gender":"FEMALE","heightCm":175,
             "locale":"de","timezone":"Europe/Berlin","moodReminderEnabled":true,
             "insuranceNumber":"A123456780","timeFormat":"H24","dateFormat":"DMY"}
            """#.utf8)
            let cache = try SWRCache(modelContainer: SWRCache.makeInMemory())
            try await cache.write(.userProfile, payload: previousBuildRow)
            let coordinator = SWRCoordinator(cache: cache, reachability: OfflineReachability())

            let stream = await coordinator.observe(.userProfile, decoding: UserProfile.self) {
                throw HLError.offline
            }
            var painted: UserProfile?
            for await state in stream {
                if case let .cached(value, _) = state {
                    painted = value
                    break
                }
                if case .failed = state { break }
            }
            let profile = try #require(painted, "the cached profile of the previous build did not decode")
            #expect(profile.heightCm == 175)
            #expect(profile.heightCmRounded == 175)
            #expect(profile.insuranceNumber == "A123456780")

            // And the row the new build writes reads back unrounded.
            let fresh = try #require(JSONDecoder.hlDefault.decode(
                APIEnvelope<UserProfile>.self, from: Data(Self.profileEnvelope.utf8)
            ).data)
            let roundTrip = try JSONDecoder.hlDefault.decode(
                UserProfile.self, from: JSONEncoder.hlDefault.encode(fresh)
            )
            #expect(roundTrip.heightCm.map { Double($0) } == 177.8)
        }
    }
}

// MARK: - M3 Notiz am Messwert nicht löschbar

extension BugHunt3ContractTests {
    @Suite("M3: an emptied note goes out as null")
    struct MeasurementNoteClears {
        static func row(note: String?) -> HealthLog.Measurement {
            HealthLog.Measurement(
                id: "m-1",
                kind: .weight,
                recordedAt: Date(timeIntervalSince1970: 1_700_000_000),
                value: .scalar(72.4),
                note: note
            )
        }

        static func json(_ patch: MeasurementPatch) throws -> [String: Any] {
            let data = try JSONEncoder.hlDefault.encode(patch)
            return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }

        static func edit(_ row: HealthLog.Measurement, notes: String?) -> MeasurementPatch {
            MeasurementPatch.edit(
                row, to: .scalar(72.4), at: row.recordedAt, notes: notes, context: nil,
                serverTakesContext: false
            )
        }

        @Test("Emptying a note the row had sends notes: null")
        func emptiedNoteSendsNull() throws {
            let body = try Self.json(Self.edit(Self.row(note: "nach dem Kaffee"), notes: nil))
            #expect(body.keys.contains("notes"))
            #expect(body["notes"] is NSNull)
        }

        @Test("A row without a note and an empty field leave the key out")
        func noNoteNoKey() throws {
            let body = try Self.json(Self.edit(Self.row(note: nil), notes: nil))
            #expect(!body.keys.contains("notes"))
        }

        @Test("A changed note is still sent as text")
        func changedNoteIsText() throws {
            let body = try Self.json(Self.edit(Self.row(note: "alt"), notes: "neu"))
            #expect(body["notes"] as? String == "neu")
        }

        @Test("The clear survives the outbox round trip")
        func clearSurvivesOutbox() throws {
            let patch = Self.edit(Self.row(note: "alt"), notes: nil)
            let payload = OutboxQueue.Payloads.UpdateMeasurement(id: "m-1", patch: patch, kind: .weight)
            let stored = try JSONEncoder.hlDefault.encode(payload)
            let replayed = try JSONDecoder.hlDefault.decode(
                OutboxQueue.Payloads.UpdateMeasurement.self, from: stored
            )
            #expect(try Self.json(replayed.patch)["notes"] is NSNull)
        }
    }
}

// MARK: - M4 Allergie-Beginn „heute“

extension BugHunt3ContractTests {
    @Suite("M4: an onset today is never in the future")
    struct AllergyOnsetToday {
        static let berlin: Calendar = {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
            return calendar
        }()

        static func parse(_ raw: String) -> Date? {
            ISO8601DateFormatter.plain.date(from: raw) ?? ISO8601DateFormatter.fractional.date(from: raw)
        }

        @Test("Today at 08:00 Berlin time sends no instant after now")
        func todayMorningIsNotFuture() throws {
            // 2026-11-25 08:00 CET = 07:00Z; noon UTC would be five hours ahead.
            let now = try #require(ISO8601DateFormatter.plain.date(from: "2026-11-25T07:00:00Z"))
            let sent = try #require(Self.parse(
                RecordsDateFormat.onsetInstant(forDay: now, calendar: Self.berlin, now: now)
            ))
            #expect(sent <= now.addingTimeInterval(5 * 60), "the server refuses more than five minutes ahead")
            #expect(Self.berlin.isDate(sent, inSameDayAs: now))
        }

        @Test("An earlier day keeps the noon-UTC anchor")
        func earlierDayKeepsNoon() throws {
            let now = try #require(ISO8601DateFormatter.plain.date(from: "2026-11-25T07:00:00Z"))
            let day = try #require(ISO8601DateFormatter.plain.date(from: "2026-11-20T10:00:00Z"))
            let sent = RecordsDateFormat.onsetInstant(forDay: day, calendar: Self.berlin, now: now)
            #expect(Self.parse(sent) == ISO8601DateFormatter.plain.date(from: "2026-11-20T12:00:00Z"))
        }
    }
}

// MARK: - M5 Backup-Passphrase

extension BugHunt3ContractTests {
    @Suite("M5: the encrypted backup takes 12 characters, like the server")
    struct BackupPassphrase {
        @Test("Eleven characters keep the button off, twelve turn it on")
        func twelveIsTheFloor() {
            #expect(EncryptedBackupPassphrase.minLength == 12)
            let eleven = "elf-zeichen", twelve = "zwoelf-zeich"
            #expect(eleven.count == 11 && twelve.count == 12)
            #expect(!EncryptedBackupPassphrase.isAcceptable(eleven, confirmation: eleven))
            #expect(EncryptedBackupPassphrase.isAcceptable(twelve, confirmation: twelve))
            #expect(!EncryptedBackupPassphrase.isAcceptable(twelve, confirmation: eleven + "x"))
        }
    }
}

// MARK: - M6 Profil speichern: KVNR und Avatar

extension BugHunt3ContractTests {
    @MainActor
    @Suite("M6: a profile save merges, it does not replace")
    struct ProfileSaveMerges {
        static let avatar = "/api/user/avatar/u1?v=1700000000000"

        static func held() -> UserProfile {
            UserProfile(
                username: "anna", displayName: "Anna", email: "anna@example.com",
                avatarUrl: avatar, dateOfBirth: nil, gender: nil, heightCm: 170,
                locale: "de", timezone: "Europe/Berlin", moodReminderEnabled: false,
                fullName: "Anna Beispiel", insurerName: "AOK", insuranceNumber: "A123456780",
                insurerIkNumber: "109519005", timeFormat: "AUTO", dateFormat: "AUTO"
            )
        }

        /// The real PATCH answer: no `avatarUrl`, no `insuranceNumber`, only
        /// `hasInsuranceNumber` (`src/app/api/user/profile/route.ts`).
        static func answer(timeFormat: String = "H24", hasInsuranceNumber: Bool) throws -> ProfilePatchResult {
            let json = """
            {"data":{"username":"anna","displayName":"Anna","email":"anna@example.com",
              "dateOfBirth":null,"gender":null,"heightCm":170,"locale":"de","timezone":"Europe/Berlin",
              "timeFormat":"\(timeFormat)","dateFormat":"AUTO","moodReminderEnabled":false,
              "fullName":"Anna Beispiel","insurerName":"AOK","insurerIkNumber":"109519005",
              "hasInsuranceNumber":\(hasInsuranceNumber)},"error":null}
            """
            let envelope = try JSONDecoder.hlDefault.decode(
                APIEnvelope<ProfilePatchResult>.self, from: Data(json.utf8)
            )
            return try #require(envelope.data)
        }

        /// A store holding ``held()`` whose next save answers `next`.
        static func store(answering next: ProfilePatchResult) async throws -> SettingsStore {
            let api = StubAPIClient()
            let queue = AnswerQueue([ProfilePatchResult(profile: held()), next])
            await api.setHandler { _ in await queue.next() }
            let store = try SettingsStore(
                repo: SettingsRepository(api: api),
                defaults: #require(UserDefaults(suiteName: "BugHunt3.M6.\(UUID().uuidString)"))
            )
            #expect(await store.updateProfile(ProfilePatch(displayName: .some("Anna"))))
            #expect(store.profile == held())
            return store
        }

        @Test("Switching the time format keeps the KVNR and the photo")
        func timeFormatKeepsKvnrAndAvatar() async throws {
            let store = try await Self.store(answering: Self.answer(hasInsuranceNumber: true))
            #expect(await store.updateProfile(ProfilePatch(timeFormat: .some("H24"))))
            #expect(store.profile?.timeFormat == "H24")
            #expect(store.profile?.insuranceNumber == "A123456780")
            #expect(store.profile?.avatarUrl == Self.avatar)
        }

        @Test("Clearing the KVNR clears it, the photo stays")
        func clearedKvnrIsGone() async throws {
            let store = try await Self.store(answering: Self.answer(hasInsuranceNumber: false))
            #expect(await store.updateProfile(ProfilePatch(insuranceNumber: .some(nil))))
            #expect(store.profile?.insuranceNumber == nil)
            #expect(store.profile?.avatarUrl == Self.avatar)
        }

        @Test("A new KVNR shows in the server's stored form")
        func newKvnrShows() async throws {
            let store = try await Self.store(answering: Self.answer(hasInsuranceNumber: true))
            #expect(await store.updateProfile(ProfilePatch(insuranceNumber: .some(" b 987654321 "))))
            #expect(store.profile?.insuranceNumber == "B987654321")
        }
    }
}

// MARK: - M12 Teilen mit leerer Auswahl

extension BugHunt3ContractTests {
    @MainActor
    @Suite("M12: ZIP and link need a section", .serialized, .mockURLSession)
    struct EmptySelectionSharing {
        private typealias Inputs = SharingWireFixtureTests.Inputs

        private func loadedStore(form: UnifiedSharingStore.OutputForm) async -> UnifiedSharingStore {
            MockURLProtocol.install { req in
                if req.url?.path == "/api/meta/capabilities" {
                    return SharingWire.jsonOK(req, SharingWire.capabilitiesJSON(leaves: Inputs.vocabulary))
                }
                return SharingWire.jsonOK(req, #"{"profile":null}"#)
            }
            let api = SharingWire.makeAPI()
            let store = UnifiedSharingStore(
                profile: ReportSelectionStore(
                    capabilities: ServerCapabilitiesRepository(api: api),
                    profiles: ReportSelectionRepository(api: api)
                ),
                form: form,
                now: { Inputs.anchor },
                calendar: Inputs.calendar
            )
            await store.load()
            store.periodDays = Inputs.periodDays
            store.linkLabel = Inputs.linkLabel
            store.expiresAt = Inputs.expiresAt
            return store
        }

        @Test("An empty ZIP is not requested: the route answers 422 export.selection.empty")
        func emptyZipIsRefused() async {
            let store = await loadedStore(form: .zip)
            #expect(store.currentSelection.leaves.isEmpty)
            #expect(store.packageRequest() == nil)
            #expect(!store.canProduce)
            #expect(store.needsSectionChoice)
            store.selectAll()
            #expect(store.packageRequest() != nil)
        }

        @Test("An empty link is not minted: it would show the doctor nothing")
        func emptyLinkIsRefused() async {
            let store = await loadedStore(form: .link)
            #expect(store.shareLinkBody() == nil)
            #expect(!store.canProduce)
            #expect(store.needsSectionChoice)
            store.selectAll()
            #expect(store.shareLinkBody() != nil)
            #expect(!store.needsSectionChoice)
        }
    }
}

// MARK: - M13 Registrierung

extension BugHunt3ContractTests {
    @Suite("M13: registration follows registerSchema")
    struct RegistrationRules {
        @Test("A display name with a space is no username")
        func usernameCharset() {
            #expect(!RegistrationFormRules.isValidUsername("Alex Example"))
            #expect(!RegistrationFormRules.isValidUsername("Märc"))
            #expect(!RegistrationFormRules.isValidUsername("ab"))
            #expect(!RegistrationFormRules.isValidUsername(String(repeating: "a", count: 31)))
            #expect(!RegistrationFormRules.isValidUsername("managed-anna"))
            #expect(RegistrationFormRules.isValidUsername("alex_example-2"))
            #expect(RegistrationFormRules.isValidUsername("  alex  "))
        }

        @Test("The password needs 12 characters, as on the server")
        func passwordFloor() {
            #expect(RegistrationFormRules.passwordMinLength == 12)
            let issue = RegistrationFormRules.firstIssue(
                email: "anna@example.com", username: "anna", password: "elf-zeichen"
            )
            #expect(issue == .password)
            #expect(RegistrationFormRules.firstIssue(
                email: "anna@example.com", username: "anna", password: "zwoelf-zeich"
            ) == nil)
            #expect(RegistrationFormRules.firstIssue(
                email: "anna@example.com", username: "Anna Beispiel", password: "zwoelf-zeich"
            ) == .username)
        }
    }
}

// MARK: - F1 Erstes Konto auf einem 1.50-Server

extension BugHunt3ContractTests {
    @Suite("F1: the first account on a 1.50 server carries the setup token")
    struct FirstAccountSetupToken {
        static func status(_ json: String) throws -> RegistrationStatus {
            let envelope = try JSONDecoder.hlDefault.decode(
                APIEnvelope<RegistrationStatus>.self, from: Data(json.utf8)
            )
            return try #require(envelope.data)
        }

        @Test("setupRequired is read from registration-status, absent means no")
        func statusCapability() throws {
            let fresh = try Self.status(#"""
            {"data":{"registrationEnabled":true,"sessionCookieSecure":true,
              "setupRequired":true,"setupProven":false},"error":null}
            """#)
            #expect(fresh.setupRequired)
            let older = try Self.status(#"{"data":{"registrationEnabled":true},"error":null}"#)
            #expect(!older.setupRequired)
            #expect(older.registrationEnabled)
        }

        @Test("The token is asked for only where the server reports it")
        func tokenOnlyWhenRequired() {
            let ask = RegistrationFormRules.firstIssue(
                email: "anna@example.com", username: "anna", password: "zwoelf-zeich",
                setupRequired: true, setupToken: "  "
            )
            #expect(ask == .setupToken)
            #expect(RegistrationFormRules.firstIssue(
                email: "anna@example.com", username: "anna", password: "zwoelf-zeich",
                setupRequired: false, setupToken: ""
            ) == nil)
        }

        @Test("The register body carries setupToken, and leaves it out when absent")
        func registerBody() throws {
            func keys(_ body: RegisterRequestBody) throws -> [String: Any] {
                let data = try JSONEncoder.hlDefault.encode(body)
                return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            }
            let first = try keys(RegisterRequestBody(
                email: "anna@example.com", username: "anna", password: "zwoelf-zeich",
                timezone: "Europe/Berlin", inviteToken: nil, setupToken: "hlu_abc"
            ))
            #expect(first["setupToken"] as? String == "hlu_abc")
            #expect(!first.keys.contains("inviteToken"))
            let later = try keys(RegisterRequestBody(
                email: "anna@example.com", username: "anna", password: "zwoelf-zeich",
                timezone: "Europe/Berlin", inviteToken: nil, setupToken: nil
            ))
            #expect(!later.keys.contains("setupToken"))
        }

        @Test("The 403 setup_required refusal is recognised")
        func refusalRecognised() {
            #expect(RegistrationFormRules.isSetupRequiredRefusal(
                .server(status: 403, code: "auth.register.setup_required", message: "This server has no account yet.")
            ))
            #expect(!RegistrationFormRules.isSetupRequiredRefusal(
                .server(status: 403, code: nil, message: "Registration is disabled")
            ))
        }
    }
}

/// Hands out queued profile answers in order (the last one repeats).
private actor AnswerQueue {
    private var answers: [ProfilePatchResult]

    init(_ answers: [ProfilePatchResult]) {
        self.answers = answers
    }

    func next() -> ProfilePatchResult {
        answers.count > 1 ? answers.removeFirst() : answers[0]
    }
}
