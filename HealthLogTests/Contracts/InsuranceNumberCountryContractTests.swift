import Foundation
@testable import HealthLog
import PDFKit
import Testing

// swiftlint:disable file_length

/// The insurance number by country (server 1.50.0, `profile.insurance-number-
/// country`, #203 comment of 28 Nov 2026 09:18), held to the server's
/// `src/lib/validations/insurance-number.ts` and `profile-update.ts` on
/// `release/v1.50.0` (merge cd06947be).
@Suite("Insurance number by country")
struct InsuranceNumberCountryContractTests {
    static func decodeEnvelope<T: Decodable & Sendable>(_: T.Type, _ json: String) throws -> T {
        let envelope = try JSONDecoder.hlDefault.decode(APIEnvelope<T>.self, from: Data(json.utf8))
        return try #require(envelope.data)
    }

    static func encode(_ patch: ProfilePatch) throws -> [String: Any] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(patch)
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}

// MARK: - Decoding

extension InsuranceNumberCountryContractTests {
    @Suite("Decoding with and without the key")
    struct Decoding {
        /// `GET /api/user/profile` of a 1.50 server for an Austrian number.
        static let withKey = #"""
        {"data":{"username":"anna","displayName":"Anna","email":"anna@example.com",
          "dateOfBirth":null,"gender":null,"heightCm":170,"locale":"de","timezone":"Europe/Vienna",
          "fullName":"Anna Beispiel","insurerName":"ÖGK","insurerIkNumber":null,
          "insuranceNumber":"1237010180","insuranceNumberCountry":"AT",
          "insuranceNumberDisplay":"1237 010180","insuranceGroupNumber":null,"modules":{}},"error":null}
        """#

        /// The same read of a 1.49 server: none of the three keys.
        static let withoutKey = #"""
        {"data":{"username":"anna","displayName":"Anna","email":"anna@example.com",
          "dateOfBirth":null,"gender":null,"heightCm":170,"locale":"de","timezone":"Europe/Berlin",
          "fullName":null,"insurerName":"AOK","insurerIkNumber":null,
          "insuranceNumber":"A123456780","modules":{}},"error":null}
        """#

        @Test("A 1.50 profile carries country, display form and group number")
        func decodesWithKey() throws {
            let profile = try InsuranceNumberCountryContractTests.decodeEnvelope(UserProfile.self, Self.withKey)
            #expect(profile.insuranceNumber == "1237010180")
            #expect(profile.insuranceNumberCountry == "AT")
            #expect(profile.insuranceNumberDisplay == "1237 010180")
            #expect(profile.insuranceGroupNumber == nil)
            #expect(profile.insuranceNumberForDisplay == "1237 010180")
        }

        @Test("A 1.49 profile decodes whole; the number shows as stored")
        func decodesWithoutKey() throws {
            let profile = try InsuranceNumberCountryContractTests.decodeEnvelope(UserProfile.self, Self.withoutKey)
            #expect(profile.insuranceNumber == "A123456780")
            #expect(profile.insuranceNumberCountry == nil)
            #expect(profile.insuranceNumberDisplay == nil)
            #expect(profile.insuranceGroupNumber == nil)
            #expect(profile.insuranceNumberForDisplay == "A123456780")
        }

        @Test("A US profile carries the group number")
        func decodesGroupNumber() throws {
            let json = Self.withKey
                .replacingOccurrences(of: #""insuranceNumber":"1237010180""#, with: #""insuranceNumber":"XZW 1234 5678""#)
                .replacingOccurrences(of: #""insuranceNumberCountry":"AT""#, with: #""insuranceNumberCountry":"US""#)
                .replacingOccurrences(of: #""1237 010180""#, with: #""XZW 1234 5678""#)
                .replacingOccurrences(of: #""insuranceGroupNumber":null"#, with: #""insuranceGroupNumber":"G-77""#)
            let profile = try InsuranceNumberCountryContractTests.decodeEnvelope(UserProfile.self, json)
            #expect(profile.insuranceNumberCountry == "US")
            #expect(profile.insuranceGroupNumber == "G-77")
        }

        /// Update path: a profile the app cached before 1.50 (no new keys)
        /// still decodes from the SWR cache.
        @Test("A profile cached by the previous build decodes")
        func cachedProfileDecodes() throws {
            let old = UserProfile(
                username: "anna", displayName: "Anna", dateOfBirth: nil, gender: nil, heightCm: 170,
                locale: "de", timezone: "Europe/Berlin", insuranceNumber: "A123456780"
            )
            var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as? [String: Any])
            json.removeValue(forKey: "insuranceNumberCountry")
            json.removeValue(forKey: "insuranceNumberDisplay")
            json.removeValue(forKey: "insuranceGroupNumber")
            let data = try JSONSerialization.data(withJSONObject: json)
            let decoded = try JSONDecoder().decode(UserProfile.self, from: data)
            #expect(decoded == old)
        }

        @Test("The PATCH answer of a 1.50 server carries country and group number")
        func patchAnswerCarriesCountry() throws {
            let json = #"""
            {"data":{"username":"anna","displayName":"Anna","heightCm":170,"locale":"de",
              "timezone":"Europe/Berlin","hasInsuranceNumber":true,
              "insuranceNumberCountry":"US","insuranceGroupNumber":"G-77"},"error":null}
            """#
            let result = try InsuranceNumberCountryContractTests.decodeEnvelope(ProfilePatchResult.self, json)
            #expect(result.carriesInsuranceCountry)
            let merged = result.merged(onto: nil, patch: ProfilePatch(insuranceNumberCountry: .some("US")))
            #expect(merged.insuranceNumberCountry == "US")
            #expect(merged.insuranceGroupNumber == "G-77")
        }

        @Test("The PATCH answer of a 1.49 server leaves the held country standing")
        func oldPatchAnswerKeepsCountry() throws {
            let json = #"""
            {"data":{"username":"anna","displayName":"Anna","heightCm":170,"locale":"de",
              "timezone":"Europe/Berlin","hasInsuranceNumber":true},"error":null}
            """#
            let result = try InsuranceNumberCountryContractTests.decodeEnvelope(ProfilePatchResult.self, json)
            #expect(!result.carriesInsuranceCountry)
            let held = try InsuranceNumberCountryContractTests.decodeEnvelope(UserProfile.self, Self.withKey)
            let merged = result.merged(onto: held, patch: ProfilePatch(displayName: .some("Anna")))
            #expect(merged.insuranceNumberCountry == "AT")
            #expect(merged.insuranceNumberDisplay == "1237 010180")
        }
    }
}

// MARK: - PATCH body

extension InsuranceNumberCountryContractTests {
    @Suite("PATCH body with and without the key")
    struct PatchBody {
        static let baseline = ProfileFormState(
            displayName: "Anna", dateOfBirth: nil, gender: .unspecified, heightCm: "",
            fullName: "", insurerName: "", insuranceNumber: "A123456780", insurerIkNumber: "",
            insuranceCountry: "DE", insuranceGroupNumber: ""
        )

        static func diff(
            number: String = "A123456780",
            country: String = "DE",
            group: String = "",
            offersCountry: Bool
        ) -> (dirty: Bool, patch: ProfilePatch) {
            var patch = ProfilePatch()
            let dirty = EditProfileScreen.insuranceDiff(
                number: number, country: country, groupNumber: group,
                baseline: baseline, offersCountry: offersCountry, into: &patch
            )
            return (dirty, patch)
        }

        @Test("Without the key no country and no group number is sent")
        func withoutKeySendsNoCountry() throws {
            let result = Self.diff(number: "1237 010180", country: "AT", group: "G-1", offersCountry: false)
            #expect(result.dirty)
            let json = try InsuranceNumberCountryContractTests.encode(result.patch)
            #expect(json["insuranceNumber"] as? String == "1237 010180")
            #expect(json["insuranceNumberCountry"] == nil)
            #expect(json["insuranceGroupNumber"] == nil)
        }

        @Test("With the key the country goes with the number in one body")
        func withKeySendsCountryAndNumber() throws {
            let result = Self.diff(number: "1237 010180", country: "AT", offersCountry: true)
            let json = try InsuranceNumberCountryContractTests.encode(result.patch)
            #expect(json["insuranceNumber"] as? String == "1237 010180")
            #expect(json["insuranceNumberCountry"] as? String == "AT")
            #expect(json["insuranceGroupNumber"] == nil)
        }

        @Test("An unchanged country is not sent")
        func unchangedCountryIsOmitted() throws {
            let result = Self.diff(number: "B987654321", offersCountry: true)
            let json = try InsuranceNumberCountryContractTests.encode(result.patch)
            #expect(json["insuranceNumberCountry"] == nil)
            #expect(json["insuranceNumber"] as? String == "B987654321")
        }

        @Test("Nothing changed, nothing sent")
        func noDiff() {
            #expect(!Self.diff(offersCountry: true).dirty)
            #expect(!Self.diff(offersCountry: false).dirty)
        }

        @Test("ProfilePatch encodes the two new keys only when set")
        func encodingOfNewKeys() throws {
            #expect(try InsuranceNumberCountryContractTests.encode(ProfilePatch()).isEmpty)
            let cleared = try InsuranceNumberCountryContractTests.encode(
                ProfilePatch(insuranceNumberCountry: .some(nil), insuranceGroupNumber: .some(nil))
            )
            #expect(cleared["insuranceNumberCountry"] is NSNull)
            #expect(cleared["insuranceGroupNumber"] is NSNull)
            #expect(!ProfilePatch(insuranceGroupNumber: .some("G")).isEmpty)
            #expect(ProfilePatch(insuranceNumberCountry: .some("US")).touchesInsuranceNumber)
            #expect(!ProfilePatch(displayName: .some("A")).touchesInsuranceNumber)
        }
    }
}

// MARK: - US group number

extension InsuranceNumberCountryContractTests {
    @Suite("US group number on and off")
    struct GroupNumber {
        @Test("Only the US carries a group number")
        func onlyUS() {
            #expect(InsuranceNumberCountry.hasGroupNumber("US"))
            for country in ["DE", "AT", "CH", "NL", "FR", "GB", "CA"] {
                #expect(!InsuranceNumberCountry.hasGroupNumber(country))
            }
        }

        @Test("Switching to the US sends the typed group number")
        func groupNumberGoesWithUS() throws {
            let result = PatchBody.diff(number: "XZW123", country: "US", group: " G-77 ", offersCountry: true)
            let json = try InsuranceNumberCountryContractTests.encode(result.patch)
            #expect(json["insuranceNumberCountry"] as? String == "US")
            #expect(json["insuranceGroupNumber"] as? String == "G-77")
        }

        @Test("Any other country never sends a group number")
        func groupNumberStaysOffElsewhere() throws {
            let result = PatchBody.diff(number: "1237 010180", country: "AT", group: "G-77", offersCountry: true)
            let json = try InsuranceNumberCountryContractTests.encode(result.patch)
            #expect(json["insuranceGroupNumber"] == nil)
        }

        @Test("Clearing the group number of a US plan sends null")
        func clearingGroupNumber() throws {
            var baseline = PatchBody.baseline
            baseline.insuranceCountry = "US"
            baseline.insuranceGroupNumber = "G-77"
            var patch = ProfilePatch()
            _ = EditProfileScreen.insuranceDiff(
                number: "A123456780", country: "US", groupNumber: "  ",
                baseline: baseline, offersCountry: true, into: &patch
            )
            #expect(try InsuranceNumberCountryContractTests.encode(patch)["insuranceGroupNumber"] is NSNull)
        }

        @Test("The cover prints a group number only for a US plan")
        func coverGroupLine() {
            func cover(_ country: String?) -> DoctorReportSpec.Cover {
                DoctorReportSpec.Cover(
                    patientName: "Anna", insuranceNumber: "XZW123", insuranceNumberCountry: country,
                    insuranceGroupNumber: "G-77", periodStart: .now, periodEnd: .now,
                    generatedAt: .now, appVersion: "1", locale: .en
                )
            }
            #expect(cover("US").insuranceGroupNumberLine == "G-77")
            #expect(cover("AT").insuranceGroupNumberLine == nil)
            #expect(cover(nil).insuranceGroupNumberLine == nil)
        }
    }
}

// MARK: - Refusal codes

extension InsuranceNumberCountryContractTests {
    @Suite("Every refusal code under its field")
    struct Refusals {
        static let codes: [(code: String, key: String)] = [
            ("invalid_kvnr", "profile.rejected.reason.invalidKvnr"),
            ("invalid_svnr", "profile.rejected.reason.invalidSvnr"),
            ("invalid_ahv", "profile.rejected.reason.invalidAhv"),
            ("invalid_bsn", "profile.rejected.reason.invalidBsn"),
            ("invalid_nir", "profile.rejected.reason.invalidNir"),
            ("invalid_member_id", "profile.rejected.reason.invalidMemberId")
        ]

        static let paths = ["insuranceNumber", "insuranceNumberCountry", "insuranceGroupNumber"]

        @Test("Each code has its own sentence, none the generic one", arguments: codes)
        func ownSentence(_ entry: (code: String, key: String)) {
            let field = ProfileRejectedField(path: "insuranceNumber", code: entry.code)
            #expect(field.reasonText == String(localized: String.LocalizationValue(entry.key)))
            #expect(field.reasonText != String(localized: "profile.rejected.reason.invalid"))
            let others = Self.codes.filter { $0.code != entry.code }
                .map { ProfileRejectedField(path: "insuranceNumber", code: $0.code).reasonText }
            #expect(!others.contains(field.reasonText))
        }

        @Test("The German sentences are the web's")
        func germanWording() throws {
            let bundle = try #require(Bundle(for: SettingsStore.self).path(forResource: "de", ofType: "lproj")
                .flatMap(Bundle.init(path:)))
            func de(_ key: String) -> String {
                bundle.localizedString(forKey: key, value: nil, table: "Localizable")
            }
            #expect(de("profile.rejected.reason.invalidKvnr")
                == "Das ist keine gültige KVNR. Bitte den Buchstaben und die neun Ziffern prüfen.")
            #expect(de("profile.rejected.reason.invalidAhv")
                == "Das ist keine gültige AHV-Nummer. Sie hat 13 Ziffern und beginnt mit 756.")
            #expect(de("profile.rejected.reason.invalidMemberId")
                == "Erlaubt sind 3 bis 30 Buchstaben, Ziffern, Leerzeichen, Bindestriche oder Punkte.")
        }

        @Test("The three insurance paths are shown at their rows, not in the notice")
        func pathsStayAtTheirRows() {
            for path in Self.paths {
                #expect(EditProfileScreen.isInsurancePath(path))
            }
            #expect(!EditProfileScreen.isInsurancePath("heightCm"))
            #expect(ProfileRejectedField(path: "insuranceNumberCountry", code: "x").fieldLabel
                == String(localized: "editProfile.insurance.country"))
            #expect(ProfileRejectedField(path: "insuranceGroupNumber", code: "x").fieldLabel
                == String(localized: "editProfile.insurance.groupNumber"))
        }

        /// The 422 `profile.update.nothingSaved` when the number alone was
        /// sent and refused.
        static func nothingSavedBody(path: String, code: String) -> Data {
            Data("""
            {"data":null,"error":"Nothing was saved. Fix the \\"\(path)\\" field and try again.",
             "details":{"issues":[{"path":"\(path)","code":"\(code)","message":"x"}]},
             "meta":{"errorCode":"profile.update.nothingSaved"}}
            """.utf8)
        }

        @Test("A 422 of the profile route names each refused field")
        func refusalParsesEveryPath() throws {
            for path in Self.paths {
                for entry in Self.codes {
                    let refusal = try #require(ProfileWriteRefusal.from(
                        path: "/api/user/profile", status: 422,
                        body: Self.nothingSavedBody(path: path, code: entry.code)
                    ))
                    #expect(refusal.fields == [ProfileRejectedField(path: path, code: entry.code, message: "x")])
                }
            }
            #expect(ProfileWriteRefusal.from(
                path: "/api/other", status: 422, body: Self.nothingSavedBody(path: "a", code: "b")
            ) == nil)
            #expect(ProfileWriteRefusal.from(
                path: "/api/user/profile", status: 400, body: Self.nothingSavedBody(path: "a", code: "b")
            ) == nil)
        }

        @MainActor
        @Test("A refused save lands in the store's fields, not the banner", arguments: paths)
        func storeHoldsTheRefusal(_ path: String) async throws {
            let api = StubAPIClient()
            await api.setHandler { _ in
                throw ProfileWriteRefusal(fields: [ProfileRejectedField(path: path, code: "invalid_svnr")])
            }
            let store = try SettingsStore(
                repo: SettingsRepository(api: api),
                defaults: #require(UserDefaults(suiteName: "InsuranceCountry.\(UUID().uuidString)"))
            )
            #expect(await store.updateProfile(ProfilePatch(insuranceNumber: .some("123"))) == false)
            #expect(store.error == nil)
            #expect(store.rejectedProfileFields.map(\.path) == [path])
            #expect(store.rejectedProfileFields.first?.reasonText
                == String(localized: "profile.rejected.reason.invalidSvnr"))
        }

        @Test("A partial 200 puts the refusal under its field as well")
        func partialSave() throws {
            let json = #"""
            {"data":{"username":"anna","hasInsuranceNumber":true,"insuranceNumberCountry":"DE",
              "insuranceGroupNumber":null,
              "rejectedFields":[{"path":"insuranceNumber","code":"invalid_bsn","message":"x"}]},"error":null}
            """#
            let result = try InsuranceNumberCountryContractTests.decodeEnvelope(ProfilePatchResult.self, json)
            #expect(result.rejectedFields.first?.reasonText == String(localized: "profile.rejected.reason.invalidBsn"))
        }
    }
}

// MARK: - Reading back the display form

extension InsuranceNumberCountryContractTests {
    @MainActor
    @Suite("A save that touched the number reads the display form back")
    struct Reread {
        static func store(offered: Bool) async throws -> (SettingsStore, StubAPIClient) {
            let api = StubAPIClient()
            let patchAnswer = try InsuranceNumberCountryContractTests.decodeEnvelope(ProfilePatchResult.self, #"""
            {"data":{"username":"anna","hasInsuranceNumber":true,"insuranceNumberCountry":"AT",
              "insuranceGroupNumber":null},"error":null}
            """#)
            let read = try InsuranceNumberCountryContractTests.decodeEnvelope(UserProfile.self, Decoding.withKey)
            await api.setHandler { request in
                if request is APIRequest<ProfilePatchResult> { return patchAnswer }
                return read
            }
            let store = try SettingsStore(
                repo: SettingsRepository(api: api),
                defaults: #require(UserDefaults(suiteName: "InsuranceCountry.\(UUID().uuidString)"))
            )
            store.insuranceCountryOffered = { offered }
            return (store, api)
        }

        @Test("With the key the display form comes from the read")
        func rereadWithKey() async throws {
            let (store, _) = try await Self.store(offered: true)
            let patch = ProfilePatch(insuranceNumber: .some("1237 010180"), insuranceNumberCountry: .some("AT"))
            #expect(await store.updateProfile(patch))
            #expect(store.profile?.insuranceNumberDisplay == "1237 010180")
            #expect(store.profile?.insuranceNumber == "1237010180")
            #expect(store.profile?.insuranceNumberCountry == "AT")
        }

        @Test("Without the key nothing is read back")
        func noRereadWithoutKey() async throws {
            let (store, _) = try await Self.store(offered: false)
            #expect(await store.updateProfile(ProfilePatch(insuranceNumber: .some("A123456780"))))
            #expect(store.profile?.insuranceNumberDisplay == nil)
            #expect(store.profile?.insuranceNumber == "A123456780")
        }
    }
}

// MARK: - PDF

extension InsuranceNumberCountryContractTests {
    @MainActor
    @Suite("The PDF prints the display form")
    struct PDF {
        static func renderedText(_ snapshot: DoctorReportSpecBuilder.Snapshot) async throws -> String {
            let end = Date(timeIntervalSince1970: 1_790_000_000)
            let spec = DoctorReportSpecBuilder.build(
                snapshot: snapshot, periodStart: end.addingTimeInterval(-30 * 86400),
                periodEnd: end, generatedAt: end, locale: .en
            )
            let data = try await DoctorReportRenderer().renderData(spec)
            let document = try #require(PDFDocument(data: data))
            return (0 ..< document.pageCount).compactMap { document.page(at: $0)?.string }.joined(separator: "\n")
        }

        static func snapshot(
            number: String, display: String?, country: String?, group: String? = nil
        ) -> DoctorReportSpecBuilder.Snapshot {
            DoctorReportSpecBuilder.Snapshot(
                patientName: "Anna", insuranceNumber: number, insuranceNumberDisplay: display,
                insuranceNumberCountry: country, insuranceGroupNumber: group,
                appVersion: "1.7.0 (1)", measurements: [], medications: [], moodEntries: []
            )
        }

        @Test("The cover prints the server's display form, not the stored value")
        func coverUsesDisplay() async throws {
            let text = try await Self.renderedText(Self.snapshot(
                number: "7569217076985", display: "756.9217.0769.85", country: "CH"
            ))
            #expect(text.contains("756.9217.0769.85"))
            #expect(!text.contains("7569217076985"))
        }

        @Test("Without a display form the stored number prints")
        func coverFallsBack() async throws {
            let text = try await Self.renderedText(Self.snapshot(number: "A123456780", display: nil, country: nil))
            #expect(text.contains("A123456780"))
        }

        @Test("A US plan prints its group number beside the member ID")
        func coverPrintsGroup() async throws {
            let text = try await Self.renderedText(Self.snapshot(
                number: "XZW123", display: "XZW123", country: "US", group: "G-77"
            ))
            #expect(text.contains("XZW123"))
            #expect(text.contains("G-77"))
        }

        @Test("The store hands the display form to the snapshot")
        func storeSnapshot() throws {
            let profile = try InsuranceNumberCountryContractTests.decodeEnvelope(UserProfile.self, Decoding.withKey)
            let snapshot = try Self.snapshot(
                number: #require(profile.insuranceNumber), display: profile.insuranceNumberDisplay,
                country: profile.insuranceNumberCountry
            )
            let spec = DoctorReportSpecBuilder.build(
                snapshot: snapshot, periodStart: .now.addingTimeInterval(-86400), periodEnd: .now
            )
            #expect(spec.cover.insuranceNumberLine == "1237 010180")
            #expect(spec.cover.insuranceNumber == "1237010180")
        }
    }
}

// MARK: - FHIR

extension InsuranceNumberCountryContractTests {
    @Suite("FHIR identifier by country")
    struct FHIRIdentifier {
        @Test("A checked country uses its national system", arguments: [
            ("DE", "http://fhir.de/sid/gkv/kvid-10"),
            ("AT", "urn:oid:1.2.40.0.10.1.4.3.1"),
            ("CH", "urn:oid:2.16.756.5.32"),
            ("NL", "http://fhir.nl/fhir/NamingSystem/bsn"),
            ("FR", "urn:oid:1.2.250.1.213.1.4.8")
        ])
        func nationalSystem(_ entry: (String, String)) {
            let identifier = DoctorReportToFHIRBundle.insuranceIdentifier(value: "X", country: entry.0)
            #expect(identifier.system?.value?.url.absoluteString == entry.1)
            #expect(identifier.type == nil)
        }

        @Test("A number without a country is a KVNR; any other country a member number")
        func fallbacks() {
            let german = DoctorReportToFHIRBundle.insuranceIdentifier(value: "A123456780", country: nil)
            #expect(german.system?.value?.url.absoluteString == "http://fhir.de/sid/gkv/kvid-10")
            let member = DoctorReportToFHIRBundle.insuranceIdentifier(value: "XZW123", country: "US")
            #expect(member.system == nil)
            #expect(member.type?.coding?.first?.code?.value?.string == "MB")
        }
    }
}
