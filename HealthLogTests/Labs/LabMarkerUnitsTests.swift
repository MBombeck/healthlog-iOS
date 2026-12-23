// Server 1.51 (#221) — further units per marker with a factor. Decoding
// is optional (an older server sends no `units`, and then nothing changes),
// the set is PUT whole like the aliases, and the three `biomarkers.units.*`
// refusals each get their own sentence. Drives the real store over the real
// `APIClient` on a `MockURLProtocolSession`, like `LabsMergeAliasesTests`.

// swiftlint:disable force_unwrapping

#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import Testing

    @Suite("#221 labs: further units per marker", .serialized)
    @MainActor
    struct LabMarkerUnitsTests {
        private nonisolated static let owner = "owner-labs-units"

        struct Seen {
            let method: String
            let path: String
            let query: String
            let body: String
        }

        private final class Recorder: @unchecked Sendable {
            private let lock = NSLock()
            private var seen: [Seen] = []

            func record(_ request: URLRequest) {
                let body = (request.httpBody ?? request.httpBodyStream.map(Self.read)).flatMap {
                    String(data: $0, encoding: .utf8)
                } ?? ""
                lock.withLock {
                    seen.append(Seen(
                        method: request.httpMethod ?? "", path: request.url?.path ?? "",
                        query: request.url?.query ?? "", body: body
                    ))
                }
            }

            var all: [Seen] {
                lock.withLock { seen }
            }

            private static func read(_ stream: InputStream) -> Data {
                stream.open()
                defer { stream.close() }
                var data = Data()
                var buffer = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let count = stream.read(&buffer, maxLength: buffer.count)
                    if count <= 0 { break }
                    data.append(buffer, count: count)
                }
                return data
            }
        }

        private func makeStore(_ session: MockURLProtocolSession) throws -> LabsStore {
            let keychain = InMemoryKeychain()
            try? keychain.setString("token", forKey: KeychainKey.authToken)
            let api = APIClient(
                environment: AppEnvironment(
                    baseURL: session.baseURL,
                    bundleID: "dev.healthlog.app",
                    appVersion: "1.3.0",
                    buildNumber: "1"
                ),
                keychain: keychain,
                sessionConfiguration: session.configuration
            )
            let repository = try LabsRepository(api: api, outbox: OutboxQueue(inMemory: true))
            let registry = AuthenticatedSessionLeaseRegistry()
            registry.activate(ownerID: Self.owner)
            let store = LabsStore(repository: repository)
            store.bindAuthenticatedSessionRegistry(registry, ownerIDProvider: { Self.owner })
            return store
        }

        private nonisolated static let catalog = Data(#"""
        {"data":{"biomarkers":[
          {"id":"bm_wbc","name":"Leukocytes","unit":"10^3/µL","hasContext":false,"createdAt":"","updatedAt":"","aliases":[],
           "units":[{"unit":"mil/mm3","factor":1000}]}]}}
        """#.utf8)

        private nonisolated static let emptyPage = Data(#"{"data":{"results":[],"meta":{"total":0,"limit":500,"offset":0}}}"#.utf8)

        private nonisolated static func response(_ request: URLRequest, _ status: Int) -> HTTPURLResponse {
            HTTPURLResponse(
                url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
        }

        private static func marker(_ json: String) throws -> BiomarkerDTO {
            try JSONDecoder().decode(BiomarkerDTO.self, from: Data(json.utf8))
        }

        // MARK: - Server 1.50: nothing changes

        @Test("Without units (server 1.50) there is no editor, no choice and no info line")
        func olderServerOffersNothing() throws {
            let old = try Self.marker(#"{"id":"bm","name":"Glucose","unit":"mg/dL","aliases":[]}"#)
            #expect(old.units == nil)
            #expect(!BiomarkerUnitFactor.editable(on: old))
            #expect(BiomarkerUnitFactor.offered(for: old).isEmpty)
            let info = BiomarkerDetailScreen.info(marker: old, analyte: "Glucose")
            #expect(!info.sections.contains { $0.title == String(localized: "labs.units.title") })
            let plain = try String(data: JSONEncoder.hlDefault.encode(BiomarkerPatch(name: "Glucose")), encoding: .utf8)
            #expect(plain?.contains("units") == false)
        }

        // MARK: - Server 1.51

        @Test("units decode oldest first; an empty list still means the server takes them")
        func decodesUnits() throws {
            let marker = try Self.marker(#"""
            {"id":"bm","name":"Leukocytes","unit":"10^3/µL","units":[{"unit":"mil/mm3","factor":1000},{"unit":"/nL","factor":1}]}
            """#)
            #expect(marker.units == [
                BiomarkerUnitFactor(unit: "mil/mm3", factor: 1000),
                BiomarkerUnitFactor(unit: "/nL", factor: 1)
            ])
            #expect(BiomarkerUnitFactor.editable(on: marker))
            let empty = try Self.marker(#"{"id":"bm","name":"Glucose","unit":"mg/dL","units":[]}"#)
            #expect(empty.units == [])
            #expect(BiomarkerUnitFactor.editable(on: empty))
            #expect(BiomarkerUnitFactor.offered(for: empty).isEmpty)
            let info = BiomarkerDetailScreen.info(marker: marker, analyte: "Leukocytes")
            #expect(info.sections.contains { $0.title == String(localized: "labs.units.title") })
        }

        @Test("A marker without a unit has nothing for a factor to point into")
        func noUnitMarker() throws {
            for unit in ["", "1"] {
                let marker = try Self.marker(#"{"id":"bm","name":"INR","unit":"\#(unit)","units":[]}"#)
                #expect(!BiomarkerUnitFactor.editable(on: marker))
            }
        }

        @Test("A factor is finite, above zero and at most 10^12; a unit is 1 to 32 characters")
        func draftRules() {
            #expect(BiomarkerUnitFactor.parseFactor("1000") == 1000)
            #expect(BiomarkerUnitFactor.parseFactor("0") == nil)
            #expect(BiomarkerUnitFactor.parseFactor("-2") == nil)
            #expect(BiomarkerUnitFactor.parseFactor("2000000000000") == nil)
            #expect(BiomarkerUnitFactor.parseFactor("") == nil)
            #expect(BiomarkerUnitFactor.cleanUnit("  mil/mm3 ") == "mil/mm3")
            #expect(BiomarkerUnitFactor.cleanUnit("   ") == nil)
            #expect(BiomarkerUnitFactor.cleanUnit(String(repeating: "x", count: 33)) == nil)
        }

        @Test("The marker's own unit and a listed one are refused before the server sees them")
        func clashes() {
            let units = [BiomarkerUnitFactor(unit: "mil/mm3", factor: 1000)]
            #expect(BiomarkerUnitFactor.clash("10^3/µl", markerUnit: "10^3/µL", units: units)
                == String(localized: "labs.units.sameAsMarker \("10³/µl")"))
            #expect(BiomarkerUnitFactor.clash("MIL/mm3", markerUnit: "10^3/µL", units: units)
                == String(localized: "labs.units.duplicate \("MIL/mm3")"))
            #expect(BiomarkerUnitFactor.clash("/nL", markerUnit: "10^3/µL", units: units) == nil)
            #expect(BiomarkerUnitFactor.match(" mil/mm3", in: units) == units.first)
            #expect(BiomarkerUnitFactor.match("", in: units) == nil)
        }

        @Test("The factor line reads 1 unit = factor marker unit")
        func factorLine() {
            let line = BiomarkerUnitFactor(unit: "mil/mm3", factor: 1000)
                .line(markerUnit: "10^3/µL", locale: Locale(identifier: "en_US"))
            #expect(line == String(localized: "labs.units.factorLine \("mil/mm3") \("1,000") \("10³/µL")"))
        }

        // MARK: - Display: a power of ten reads raised (web `labUnitDisplay`)

        @Test("A power of ten typed with a caret reads raised", arguments: [
            ("10^6/µL", "10⁶/µL"),
            ("10^12/L", "10¹²/L"),
            ("x10^-3", "x10⁻³"),
            ("10^3/µL", "10³/µL")
        ])
        func displayRaisesPowers(raw: String, shown: String) {
            #expect(LabUnit.display(raw) == shown)
            #expect(LabUnit.suffix(raw) == shown)
            #expect(LabUnit.appending(raw, to: "5") == "5 \(shown)")
        }

        @Test("Other units and the unity read as they did")
        func displayLeavesOthers() {
            #expect(LabUnit.display("mg/dL") == "mg/dL")
            #expect(LabUnit.display("1").isEmpty)
            #expect(LabUnit.display(" 10^ ") == "10^")
            #expect(LabUnit.display(nil).isEmpty)
            #expect(LabUnit.suffix("1") == nil)
        }

        @Test("The wire keeps the caret: a reading in a raised unit is sent as typed")
        func wireKeepsCaret() throws {
            #expect(LabUnit.wire(typed: " 10^3/µL ", noUnit: false) == "10^3/µL")
            #expect(LabPrintedUnit.sent("10^9/L", markerUnit: "10^3/µL") == "10^9/L")
            let body = try String(
                data: JSONEncoder.hlDefault.encode(BiomarkerPatch(units: [BiomarkerUnitFactor(unit: "10^9/L", factor: 1)])),
                encoding: .utf8
            ) ?? ""
            #expect(body.contains("10^9"))
            #expect(!body.contains("⁹"))
        }

        @Test("Saving PUTs the whole set as units and nothing else")
        func unitsPut() async throws {
            let session = MockURLProtocolSession()
            defer { session.invalidate() }
            let recorder = Recorder()
            session.install { request in
                recorder.record(request)
                switch request.url?.path ?? "" {
                case "/api/biomarkers": return (Self.response(request, 200), Self.catalog)
                case "/api/labs/overview": return (Self.response(request, 404), Data(#"{"data":null,"error":"x"}"#.utf8))
                case "/api/biomarkers/bm_wbc":
                    return (Self.response(request, 200), Data(#"""
                    {"data":{"id":"bm_wbc","name":"Leukocytes","unit":"10^3/µL","hasContext":false,"createdAt":"","updatedAt":"",
                     "aliases":[],"units":[{"unit":"mil/mm3","factor":1000}]}}
                    """#.utf8))
                default: return (Self.response(request, 200), Self.emptyPage)
                }
            }
            let store = try makeStore(session)
            let ok = await store.setUnits([BiomarkerUnitFactor(unit: "mil/mm3", factor: 1000)], for: "bm_wbc")
            #expect(ok)
            let put = try #require(recorder.all.first { $0.method == "PUT" })
            #expect(put.path == "/api/biomarkers/bm_wbc")
            let object = try #require(JSONSerialization.jsonObject(with: Data(put.body.utf8)) as? [String: Any])
            #expect(Set(object.keys) == ["units"])
            let decoded = try JSONDecoder().decode([String: [BiomarkerUnitFactor]].self, from: Data(put.body.utf8))
            #expect(decoded["units"] == [BiomarkerUnitFactor(unit: "mil/mm3", factor: 1000)])
            #expect(store.biomarkers.first?.units == [BiomarkerUnitFactor(unit: "mil/mm3", factor: 1000)])
        }

        @Test("The sheet's save applies its edit onto the set the server holds right then")
        func unitsSaveReadsTheSetAfresh() async throws {
            let session = MockURLProtocolSession()
            defer { session.invalidate() }
            let recorder = Recorder()
            session.install { request in
                recorder.record(request)
                switch request.url?.path ?? "" {
                case "/api/biomarkers": return (Self.response(request, 200), Self.catalog)
                case "/api/labs/overview": return (Self.response(request, 404), Data(#"{"data":null,"error":"x"}"#.utf8))
                case "/api/biomarkers/bm_wbc":
                    // A scan review on another device added /pL meanwhile.
                    return (Self.response(request, 200), Data(#"""
                    {"data":{"id":"bm_wbc","name":"Leukocytes","unit":"10^3/µL","hasContext":false,"createdAt":"","updatedAt":"",
                     "aliases":[],"units":[{"unit":"mil/mm3","factor":1000},{"unit":"/pL","factor":1000}]}}
                    """#.utf8))
                default: return (Self.response(request, 200), Self.emptyPage)
                }
            }
            let store = try makeStore(session)
            let original = [BiomarkerUnitFactor(unit: "mil/mm3", factor: 1000)]
            let edited = [BiomarkerUnitFactor(unit: "mil/mm3", factor: 1000), BiomarkerUnitFactor(unit: "G/L", factor: 1)]
            #expect(await store.setUnits(edited, editedFrom: original, for: "bm_wbc"))
            let methods = recorder.all.filter { $0.path == "/api/biomarkers/bm_wbc" }.map(\.method)
            #expect(methods.prefix(2) == ["GET", "PUT"])
            let put = try #require(recorder.all.first { $0.method == "PUT" })
            let decoded = try JSONDecoder().decode([String: [BiomarkerUnitFactor]].self, from: Data(put.body.utf8))
            #expect(decoded["units"] == [
                BiomarkerUnitFactor(unit: "mil/mm3", factor: 1000),
                BiomarkerUnitFactor(unit: "/pL", factor: 1000),
                BiomarkerUnitFactor(unit: "G/L", factor: 1)
            ])
        }

        @Test("An edit removes what it removed, re-factors what it changed, keeps what others added")
        func applyingAnEdit() {
            let mil = BiomarkerUnitFactor(unit: "mil/mm3", factor: 1000)
            let pico = BiomarkerUnitFactor(unit: "/pL", factor: 1000)
            let giga = BiomarkerUnitFactor(unit: "G/L", factor: 1)
            // Removed here, added elsewhere meanwhile.
            #expect(BiomarkerUnitFactor.applying([], from: [mil], onto: [mil, pico]) == [pico])
            // A corrected factor wins, case and spaces aside.
            let corrected = BiomarkerUnitFactor(unit: "MIL/mm3", factor: 1_000_000)
            #expect(BiomarkerUnitFactor.applying([corrected], from: [mil], onto: [mil, pico]) == [corrected, pico])
            // Nothing changed here: the fresh set goes back as it is.
            #expect(BiomarkerUnitFactor.applying([mil], from: [mil], onto: [mil, pico, giga]) == [mil, pico, giga])
            // Never more than the server's ten.
            let many = (0 ..< 10).map { BiomarkerUnitFactor(unit: "u\($0)", factor: 1) }
            #expect(BiomarkerUnitFactor.applying([giga], from: [], onto: many).count == BiomarkerUnitFactor.limit)
        }

        @Test("Update path: a marker an earlier build kept from a 1.50 server reads without units, a 1.51 one keeps them")
        func cachedMarkerUpdatePath() throws {
            let old = try Self
                .marker(#"{"id":"bm_wbc","name":"Leukocytes","unit":"10^3/µL","hasContext":false,"createdAt":"","updatedAt":""}"#)
            #expect(old.units == nil)
            #expect(!BiomarkerUnitFactor.editable(on: old))
            #expect(BiomarkerUnitFactor.offered(for: old).isEmpty)
            let current = try Self
                .marker(#"{"id":"bm_wbc","name":"Leukocytes","unit":"10^3/µL","units":[{"unit":"mil/mm3","factor":1000}]}"#)
            #expect(BiomarkerUnitFactor.editable(on: current))
            #expect(BiomarkerUnitFactor.offered(for: current) == [BiomarkerUnitFactor(unit: "mil/mm3", factor: 1000)])
        }

        @Test("Each 422 biomarkers.units refusal says what is wrong", arguments: [
            (#"{"errorCode":"biomarkers.units.same_as_marker_unit","unit":"mg/dL"}"#, "same"),
            (#"{"errorCode":"biomarkers.units.duplicate","unit":"mg/dL"}"#, "duplicate"),
            (#"{"errorCode":"biomarkers.units.marker_unit_unset"}"#, "unset"),
            (#"{"errorCode":"biomarkers.units.duplicate"}"#, "duplicateUnnamed")
        ])
        func unitsRefusals(meta: String, kind: String) async throws {
            let session = MockURLProtocolSession()
            defer { session.invalidate() }
            session.install { request in
                (Self.response(request, 422), Data(#"{"data":null,"error":"Invalid units","meta":\#(meta)}"#.utf8))
            }
            let store = try makeStore(session)
            let ok = await store.setUnits([BiomarkerUnitFactor(unit: "mg/dL", factor: 1)], for: "bm_wbc")
            #expect(!ok)
            let expected = switch kind {
            case "same": String(localized: "labs.units.sameAsMarker \("mg/dL")")
            case "duplicate": String(localized: "labs.units.duplicate \("mg/dL")")
            case "unset": String(localized: "labs.units.markerUnitUnset")
            default: String(localized: "labs.units.duplicate.unnamed")
            }
            #expect(store.lastError == expected)
        }
    }

#endif
