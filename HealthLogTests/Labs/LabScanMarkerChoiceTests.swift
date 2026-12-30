import Foundation
@testable import HealthLog
import Testing

/// The scan review's link between a printed line and a marker the person
/// keeps (#362): a suggestion that never joins two samples, and any marker
/// by hand, with the printed unit kept beside it.
@Suite("#362 scan review: the marker of a row", .mockURLSession)
struct LabScanMarkerChoiceTests {
    private static func marker(
        _ name: String,
        unit: String = "mg/dL",
        panel: String? = nil,
        aliases: [String] = []
    ) -> BiomarkerDTO {
        BiomarkerDTO(
            id: "bm_\(name)", name: name, unit: unit, lowerBound: nil, upperBound: nil, panel: panel,
            hasContext: false, context: nil, createdAt: "", updatedAt: "", aliases: aliases
        )
    }

    private static func row(unit: String?, value: Double = 5.5) -> LabScanRow {
        LabScanRow(
            candidate: LabScanCandidate(analyte: "Glukose", value: value, unit: unit, rawLine: "Glukose"),
            biomarkerId: nil,
            isLowConfidence: false
        )
    }

    @Test("a printed name states its sample, blood values stay unnamed", arguments: [
        ("Urin-pH", LabSpecimen.urine), ("pH (Urin)", .urine), ("Protein im Spontanurin", .urine),
        ("Kreatinin i.U.", .urine), ("Calprotectin im Stuhl", .stool), ("Glucose, urine", .urine),
        ("Harnzucker", .urine), ("Harneiweiß", .urine), ("Glukose (U)", .urine), ("尿蛋白", .urine), ("소변단백", .urine),
        ("Eiweiß (CSF)", .cerebrospinalFluid)
    ])
    func statedSpecimen(name: String, specimen: LabSpecimen) {
        #expect(LabSpecimen.stated(in: name) == specimen)
    }

    @Test("names that only look like urine", arguments: [
        "Harnstoff", "Harnsäure", "Purine", "Urinezuur", "Insulin 8 I.U./l", "Insulin 8 I.U. / l", "Taurin", "G-CSF",
        "GM-CSF", "尿素氮", "尿酸", "요산", "pH", "Leukozyten"
    ])
    func noSpecimen(name: String) {
        #expect(LabSpecimen.stated(in: name) == nil)
    }

    @MainActor
    @Test("an automatic match never joins two samples")
    func neverMixesSamples() {
        let blood = [Self.marker("Glukose")]
        #expect(LabScanStore.match(analyte: "Glukose", in: blood).biomarkerId == "bm_Glukose")
        // The line names the sample beside the name.
        let urineLine = LabScanStore.match(analyte: "Glukose", rawLine: "Glukose Urin negativ", in: blood)
        #expect(urineLine.biomarkerId == nil)
        #expect(urineLine.canonicalName == nil, "the catalogue's name is the blood value")
        // A blood value does not go to the urine marker of another spelling.
        let urine = [Self.marker("Glucose", panel: "Urinstatus")]
        #expect(LabScanStore.match(analyte: "Glukose", in: urine).biomarkerId == nil)
        // The heading names the sample ("Urinstatus" over "Glukose").
        #expect(LabScanStore.match(analyte: "Glukose", section: "Urinstatus", in: blood).biomarkerId == nil)
        // Two markers of one name: the sample decides, not the order.
        let both = [Self.marker("Glukose (Urin)"), Self.marker("Glukose")]
        #expect(LabScanStore.match(analyte: "Glukose", section: "Urinstatus", in: both).biomarkerId == "bm_Glukose (Urin)")
        #expect(LabScanStore.match(analyte: "Glukose", in: both).biomarkerId == "bm_Glukose")
    }

    @MainActor
    @Test("a value of another sample goes out under a name the server does not file with the blood value")
    func bodyKeepsSamplesApart() throws {
        let blood = Self.marker("Glukose")
        let scan = try Self.scan(markers: [blood])
        scan.ingest(candidates: [
            LabScanCandidate(analyte: "Glukose", value: 15, unit: "mg/dl", rawLine: "Glukose Urin 15 mg/dl"),
            LabScanCandidate(analyte: "Kreatinin", value: 90, unit: "mg/dl", rawLine: "Kreatinin 90 mg/dl", section: "Urinstatus")
        ])
        let bodies = scan.rows.map { LabScanStore.body(for: $0, takenAt: "2026-12-23", landing: scan.landing(of: $0)) }
        #expect(bodies.allSatisfy { $0.biomarkerId == nil })
        for (body, name) in zip(bodies, ["Glukose", "Kreatinin"]) {
            let sent = try #require(body.analyte)
            #expect(sent != name)
            #expect(LabSpecimen.stated(in: sent) == .urine)
            #expect(LabScanStore.landing(ofName: sent, in: [blood]) == nil)
        }
    }

    @MainActor
    @Test("\"None\" by hand with a marker's own name says where the value goes")
    func noneStillLandsByName() throws {
        let scan = try Self.scan(markers: [Self.marker("Glukose")])
        scan.ingest(candidates: [LabScanCandidate(analyte: "Glukose", value: 95, unit: "mg/dl", rawLine: "Glukose 95 mg/dl")])
        #expect(scan.landing(of: scan.rows[0]) == nil, "a linked row shows its marker")
        scan.rows[0].link(to: nil)
        #expect(scan.landing(of: scan.rows[0])?.name == "Glukose")
        scan.rows[0].analyte = "Glukose Praxis"
        #expect(scan.landing(of: scan.rows[0]) == nil)
    }

    @MainActor
    @Test("only the marker names a sample: the row asks for a look instead of joining quietly")
    func markerSampleOnlyIsFlagged() throws {
        let scan = try Self.scan(markers: [Self.marker("pH", unit: "", panel: "Urinstatus")])
        scan.ingest(candidates: [LabScanCandidate(analyte: "pH", value: 7.4, unit: "mmHg", rawLine: "pH 7,4")])
        #expect(scan.rows[0].isLowConfidence)
        scan.ingest(candidates: [LabScanCandidate(analyte: "pH", value: 6, unit: "mmHg", rawLine: "pH 6,0", section: "Urinstatus")])
        #expect(scan.rows[0].biomarkerId == "bm_pH")
        #expect(!scan.rows[0].isLowConfidence)
    }

    @MainActor
    @Test("only the heading takes a value away from a blood marker: the row asks for a look")
    func headingAloneIsFlagged() throws {
        let scan = try Self.scan(markers: [Self.marker("Glukose")])
        scan.ingest(lines: ["Urinstatus", "Glukose 15 mg/dl", "Nitrit negativ", "Glukose Urin 15 mg/dl"])
        #expect(scan.rows.map(\.specimen) == [.urine, .urine, .urine])
        #expect(scan.rows.map(\.isLowConfidence) == [true, false, false], "no blood marker, or the line says it itself")

        // The tubes of the whole report: linked as ever, nothing to look at.
        scan.ingest(lines: ["Material: Serum, Urin", "Glukose 95 mg/dl"])
        #expect(scan.rows[0].biomarkerId == "bm_Glukose")
        #expect(!scan.rows[0].isLowConfidence)

        let read = LabsOCRRow(analyte: "Glukose", value: 95, unit: "mg/dl", biomarkerId: "bm_Glukose", markerUnit: "mg/dL")
        scan.ingest(server: LabsOCRExtractResult(rows: [read]), lines: ["Urinstatus", "Allergie", "Glukose 95 mg/dl"])
        #expect(scan.rows[0].biomarkerId == "bm_Glukose")
        #expect(scan.rows[0].isLowConfidence, "under a heading that says nothing about the sample")
    }

    @MainActor
    @Test("a server read keeps the sample too, and a marker of another sample does not learn the name")
    func serverReadKeepsSamples() throws {
        let blood = Self.marker("Glukose")
        let scan = try Self.scan(markers: [blood])
        let read = LabsOCRRow(analyte: "Glukose", value: 15, unit: "mg/dl", biomarkerId: blood.id, markerUnit: "mg/dL")
        scan.ingest(server: LabsOCRExtractResult(rows: [read]), lines: ["Urinstatus", "Glukose 15 mg/dl"])
        let row = scan.rows[0]
        #expect(!row.isLinked)
        let sent = LabScanStore.commitRow(for: row, takenAt: "2026-12-23", landing: scan.landing(of: row))
        #expect(sent.biomarkerId == nil)
        #expect(LabSpecimen.stated(in: sent.analyte) == .urine)

        // By hand the person may still choose it; the name stays out of its spellings.
        scan.rows[0].link(to: blood)
        #expect(LabScanStore.commitRow(for: scan.rows[0], takenAt: "2026-12-23").rememberAlias == false)
        scan.ingest(server: LabsOCRExtractResult(rows: [read]))
        #expect(LabScanStore.commitRow(for: scan.rows[0], takenAt: "2026-12-23").rememberAlias == nil)
    }

    @MainActor
    @Test("a bound in another unit takes its unit along, a word does not")
    func boundKeepsItsUnit() {
        func bound(_ text: String, unit: String?) -> LabScanRow {
            LabScanRow(
                candidate: LabScanCandidate(analyte: "Glukose", valueText: text, unit: unit, rawLine: "Glukose"),
                biomarkerId: nil,
                isLowConfidence: false
            )
        }
        var row = bound("< 0,5", unit: "mmol/l")
        row.link(to: Self.marker("Glukose"))
        #expect(row.showsPrintedUnit && row.takesUnit)
        #expect(LabScanStore.body(for: row, takenAt: "2026-12-23").valueText == "< 0,5 mmol/l")
        #expect(LabScanStore.commitRow(for: row, takenAt: "2026-12-23").valueText == "< 0,5 mmol/l")

        var own = bound("< 0,5", unit: "mg/dl")
        own.link(to: Self.marker("Glukose"))
        #expect(LabScanStore.body(for: own, takenAt: "2026-12-23").valueText == "< 0,5", "the marker's own unit")

        var word = bound("negativ", unit: "mmol/l")
        word.link(to: Self.marker("Glukose"))
        #expect(!word.takesUnit)
        #expect(LabScanStore.body(for: word, takenAt: "2026-12-23").valueText == "negativ")

        // Without a link the unit starts the new marker, unless the name
        // already has one in another unit.
        let free = bound("< 0,5", unit: "mmol/l")
        let new = LabScanStore.commitRow(for: free, takenAt: "2026-12-23")
        #expect(new.valueText == "< 0,5")
        #expect(new.unit == "mmol/l")
        let filed = LabScanStore.commitRow(for: free, takenAt: "2026-12-23", landing: Self.marker("Glukose"))
        #expect(filed.valueText == "< 0,5 mmol/l")
    }

    @Test("the case of a unit counts, except the litre's", arguments: [
        ("mg/dl", "mg/dL", true), ("μg/l", "µg/L", true), ("mmol / l", "mmol/L", true),
        ("MIU/L", "mIU/L", false), ("G/L", "g/L", false)
    ])
    func unitSpelling(lhs: String, rhs: String, same: Bool) {
        #expect(LabUnit.sameSpelling(lhs, rhs) == same)
    }

    @MainActor
    @Test("a refused row says why; a saved batch leaves nothing behind", .mockURLSession)
    func refusedRowSaysWhy() async throws {
        MockURLProtocol.install { request in
            let url = try #require(request.url)
            let refuses = request.httpMethod == "POST" && url.path == "/api/labs"
            let json = refuses
                ? #"{"data":null,"error":"no","meta":{"errorCode":"labs.unit.mismatch","reason":"unknown_unit"}}"#
                : #"{"data":null,"error":"not here"}"#
            let status = refuses ? 422 : 404
            return try (#require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)), Data(json.utf8))
        }
        let scan = try Self.scan(markers: [Self.marker("Glukose")])
        scan.ingest(candidates: [LabScanCandidate(analyte: "Glukose", value: 5.5, unit: "mmol/x", rawLine: "Glukose 5,5 mmol/x")])
        #expect(await !scan.commit())
        #expect(scan.rows.first?.refusal == LabsRefusal.unitMismatchSentence(reason: "unknown_unit"))
        // Another marker is another try.
        scan.rows[0].link(to: nil)
        #expect(scan.rows[0].refusal == nil)
        #expect(LabsRefusal.skippedSentence(reason: "unit_mismatch") != nil)
        #expect(LabsRefusal.skippedSentence(reason: "duplicate") == nil, "the badge says it")
    }

    @MainActor
    private static func scan(markers: [BiomarkerDTO]) throws -> LabScanStore {
        let environment = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local"),
            bundleID: "dev.healthlog.app",
            appVersion: "1.7.0",
            buildNumber: "1"
        )
        let keychain = InMemoryKeychain()
        try keychain.setString("session-token", forKey: KeychainKey.authToken)
        let api = APIClient(environment: environment, keychain: keychain, sessionConfiguration: .mock())
        let labs = try LabsStore(repository: LabsRepository(api: api, outbox: OutboxQueue(inMemory: true)))
        labs.seedForTesting(labs: [], biomarkers: markers)
        return LabScanStore(labsStore: labs, tableReader: { _, _ in [] })
    }

    @MainActor
    @Test("another spelling the person gave the marker counts as its name")
    func aliasMatches() {
        let markers = [Self.marker("RDW-CV", unit: "%", aliases: ["Red cell distribution width (RDW)"])]
        #expect(LabScanStore.match(analyte: "Red cell distribution width (RDW)", in: markers).biomarkerId == "bm_RDW-CV")
    }

    @MainActor
    @Test("chosen by hand: a printed unit that differs stays visible and goes out")
    func printedUnitGoesOut() {
        var row = Self.row(unit: "mmol/l")
        row.link(to: Self.marker("Glukose"))
        #expect(row.isLinked)
        #expect(row.showsPrintedUnit)
        let body = LabScanStore.body(for: row, takenAt: "2026-12-23")
        #expect(body.biomarkerId == "bm_Glukose")
        #expect(body.unit == "mmol/l")
    }

    @MainActor
    @Test("the marker's own unit in another spelling stays out of sight; taking the link off restores the report's name")
    func ownUnitAndBack() {
        var row = Self.row(unit: "mg/dl")
        row.link(to: Self.marker("Glukose"))
        #expect(!row.showsPrintedUnit)
        // The server knows the spelling; which case counts is its business.
        #expect(LabScanStore.body(for: row, takenAt: "2026-12-23").unit == "mg/dl")
        row.link(to: nil)
        let body = LabScanStore.body(for: row, takenAt: "2026-12-23")
        #expect(body.biomarkerId == nil)
        #expect(body.analyte == "Glukose")
        #expect(body.unit == "mg/dl")
    }
}
