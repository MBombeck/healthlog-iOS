import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// **Server 1.50.0 (#200)**: `GET /api/insights/context` against the
/// `ChartContext` shape of `release/v1.50.0` (merge 822ddb7b1), the gate on
/// `insights.chart-context` (a 1.49 server shows the plain chart), the
/// placement of the marks on the chart window read in the profile zone, and
/// the fold of a dose change into the start on the start day.
@Suite("Server 1.50: chart context marks", .serialized, .mockURLSession)
struct ChartContextTests {
    /// An answer as `ChartContextEnvelope` describes it: every medication
    /// kind, an estimated start, a closed and an open illness, a cycle.
    static let body = #"""
    {"data":{
      "today":"2026-11-25",
      "medications":[
        {"id":"m1","medicationId":"med_lisinopril","kind":"start","date":"2026-11-03","estimated":false,
         "name":"Lisinopril","dose":"2.5 mg","href":"/medications/med_lisinopril"},
        {"id":"m2","medicationId":"med_lisinopril","kind":"doseChange","date":"2026-11-10","estimated":false,
         "name":"Lisinopril","dose":"5 mg","href":"/medications/med_lisinopril?tab=history"},
        {"id":"m3","medicationId":"med_vitd","kind":"start","date":"2026-11-04","estimated":true,
         "name":"Vitamin D","dose":null,"href":"/medications/med_vitd"},
        {"id":"m4","medicationId":"med_vitd","kind":"pause","date":"2026-11-12","estimated":false,
         "name":"Vitamin D","dose":null,"href":"/medications/med_vitd"},
        {"id":"m5","medicationId":"med_vitd","kind":"resume","date":"2026-11-15","estimated":false,
         "name":"Vitamin D","dose":null,"href":"/medications/med_vitd"},
        {"id":"m6","medicationId":"med_ibu","kind":"stop","date":"2026-11-20","estimated":false,
         "name":"Naproxen","dose":null,"href":"/medications/med_ibu"}
      ],
      "illnesses":[
        {"id":"ep_flu","start":"2026-11-06","end":"2026-11-08","label":"Grippe","href":"/illness/ep_flu"},
        {"id":"ep_cold","start":"2026-11-22","end":null,"label":"Erkältung","href":"/illness/ep_cold"}
      ],
      "cyclePhases":[
        {"phase":"MENSTRUAL","start":"2026-11-01","end":"2026-11-05"},
        {"phase":"FOLLICULAR","start":"2026-11-06","end":"2026-11-13"},
        {"phase":"OVULATORY","start":"2026-11-14","end":"2026-11-16"},
        {"phase":"LUTEAL","start":"2026-11-17","end":"2026-11-25"}
      ]
    },"error":null}
    """#

    private struct Envelope: Decodable {
        let data: ChartContext
    }

    private static func decode(_ json: String) throws -> ChartContext {
        try JSONDecoder.hlDefault.decode(Envelope.self, from: Data(json.utf8)).data
    }

    /// The profile zone of the placement tests: far from UTC and from any
    /// zone a test machine runs in, so a day read in the wrong zone moves.
    static let zone = TimeZone(identifier: "Pacific/Auckland")!

    private static func calendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }

    /// An instant in the profile zone.
    private static func at(_ day: Int, _ hour: Int = 0, month: Int = 11) -> Date {
        calendar().date(from: DateComponents(year: 2026, month: month, day: day, hour: hour))!
    }

    /// A month window that ends at 09:00 on the record's today.
    private static let window = at(26, month: 10) ... at(25, 9)

    private static func resolve(
        _ context: ChartContext?,
        rangeDays: Int = 30,
        showCycle: Bool = false
    ) -> ChartContextMarks? {
        ChartContextLayout.resolve(context, window: window, rangeDays: rangeDays, showCycle: showCycle, timeZone: zone)
    }

    // MARK: - Wire contract

    @Test("decodes the OpenAPI shape: every kind, estimated start, open illness, phases")
    func decodesShape() throws {
        let context = try Self.decode(Self.body)
        #expect(context.today == "2026-11-25")
        #expect(context.medications.map(\.kind) == [.start, .doseChange, .start, .pause, .resume, .stop])
        #expect(context.medications[0].dose == "2.5 mg")
        #expect(context.medications[2].estimated)
        #expect(context.medications[3].dose == nil)
        #expect(context.medications[1].href == "/medications/med_lisinopril?tab=history")
        #expect(context.illnesses.map(\.end) == ["2026-11-08", nil])
        #expect(context.cyclePhases.map(\.phase) == [.menstrual, .follicular, .ovulatory, .luteal])
    }

    @Test("a row this build cannot read drops alone, empty parts stay empty")
    func lossyRows() throws {
        let json = #"""
        {"data":{"today":"2026-11-25",
          "medications":[
            {"id":"x","medicationId":"m","kind":"taper","date":"2026-11-03","estimated":false,"name":"A","dose":null,"href":"/medications/m"},
            {"id":"y","medicationId":"m","kind":"stop","date":"2026-11-04","estimated":false,"name":"A","dose":null,"href":"/medications/m"}],
          "illnesses":[],
          "cyclePhases":[{"phase":"FORECAST","start":"2026-11-01","end":"2026-11-02"}]
        },"error":null}
        """#
        let context = try Self.decode(json)
        #expect(context.medications.map(\.id) == ["y"])
        #expect(context.illnesses.isEmpty)
        #expect(context.cyclePhases.isEmpty)
    }

    @Test("the repository reads the whole record, no window, and the route takes the whole record")
    func repositoryReadsWholeRecord() async throws {
        let api = Self.makeAPI()
        let seen = SeenURLs()
        let body = Data(Self.body.utf8)
        MockURLProtocol.install { req in
            seen.append(req.url!)
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, body)
        }
        let context = try await ChartContextRepository(api: api).fetch()
        #expect(context.medications.count == 6)
        let urls = seen.all
        #expect(urls.map(\.path) == ["/api/insights/context"])
        #expect(urls.allSatisfy { $0.query == nil })
        #expect(APIClient.recordRoute(for: ChartContextRepository.path) == .wholeRecord)
    }

    /// #204: every page with marks asks for the same whole record. On
    /// production three of them did within a quarter of a second.
    @Test("pages that ask for the marks at the same moment share one request, another account does not")
    func simultaneousReadsShareOneRequest() async throws {
        let keychain = InMemoryKeychain()
        try keychain.setString("one", forKey: KeychainKey.authToken)
        let api = APIClient(
            environment: AppEnvironment(
                baseURL: URL(string: "https://test.healthlog.local"),
                bundleID: "dev.healthlog.app",
                appVersion: "1.7.0",
                buildNumber: "1"
            ),
            keychain: keychain,
            sessionConfiguration: .mock()
        )
        let seen = SeenURLs()
        let body = Data(Self.body.utf8)
        MockURLProtocol.install { req in
            seen.append(req.url!)
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, body)
        }
        let repo = ChartContextRepository(api: api)
        async let first = repo.fetch()
        async let second = repo.fetch()
        async let third = repo.fetch()
        let answers = try await [first, second, third]
        #expect(answers.map(\.medications.count) == [6, 6, 6])
        #expect(seen.all.count == 1)

        // The answer is kept under the bearer that asked for it.
        try keychain.setString("two", forKey: KeychainKey.authToken)
        _ = try await repo.fetch()
        #expect(seen.all.count == 2)
    }

    // MARK: - Gate

    /// The `features` of beta-day on 1.49.0 (25.11.2026): no chart context.
    static let features149 = [
        "medication.intake-recorded-push", "day.dose-offset", "push.device-diagnostics",
        "documents.lab-values-extract", "sleep.night-overlays", "insights.same-time-daily-total"
    ]

    @Test("1.49 shows the plain chart; with the key the five web charts draw marks")
    func gate() {
        let old = ServerFeatureKeys.joined(Self.features149)
        let new = ServerFeatureKeys.joined(Self.features149 + ["insights.chart-context"])
        let charted: [MetricKind] = [.bloodPressure, .restingHeartRate, .hrv, .weight, .sleep]
        for kind in charted {
            #expect(!InsightsMetricScreen.drawsChartContext(kind: kind, featureKeys: old))
            #expect(!InsightsMetricScreen.drawsChartContext(kind: kind, featureKeys: nil))
            #expect(InsightsMetricScreen.drawsChartContext(kind: kind, featureKeys: new))
        }
        for kind in [MetricKind.pulse, .glucose, .steps, .spo2] {
            #expect(!InsightsMetricScreen.drawsChartContext(kind: kind, featureKeys: new))
        }
        #expect(ServerFeatureKey(rawValue: "insights.chart-context") == .chartContext)
    }

    // MARK: - Placement in the profile zone

    @Test("a medication mark stands in the middle of its day in the profile zone")
    func lineInProfileZone() throws {
        let marks = try #require(Self.resolve(Self.decode(Self.body)))
        let lines = Dictionary(uniqueKeysWithValues: marks.lines.map { ($0.id, $0.at) })
        #expect(lines["m1"] == Self.at(3, 12))
        #expect(lines["m2"] == Self.at(10, 12))
        #expect(lines["m6"] == Self.at(20, 12))
        // Noon in Auckland is the evening before in UTC: the day is the zone's.
        let utc = try #require(TimeZone(identifier: "UTC"))
        let start = try #require(lines["m1"])
        #expect(ProfileDay.key(for: start, timeZone: utc) == "2026-11-02")
        #expect(marks.lines.count == 6)
    }

    @Test("an illness covers its days, an open one runs to the window's end")
    func illnessAreas() throws {
        let marks = try #require(Self.resolve(Self.decode(Self.body)))
        let areas = Dictionary(uniqueKeysWithValues: marks.areas.map { ($0.id, $0.range) })
        #expect(areas["ep_flu"] == Self.at(6) ... Self.at(9))
        // Open since the 22nd, today is the 25th: cut at the window's end.
        #expect(areas["ep_cold"] == Self.at(22) ... Self.window.upperBound)
    }

    @Test("marks outside the window are left out, a span over an edge is cut, today stays in")
    func windowEdges() throws {
        let context = ChartContext(
            today: "2026-11-25",
            medications: [
                Self.mark("old", kind: .start, date: "2026-09-01"),
                Self.mark("today", kind: .stop, date: "2026-11-25")
            ],
            illnesses: [ChartContextIllnessSpan(id: "long", start: "2026-10-01", end: "2026-10-30", label: "A", href: "/illness/long")]
        )
        let marks = try #require(Self.resolve(context))
        #expect(marks.lines.map(\.id) == ["today"])
        // Today runs from midnight to 09:00 in the window: the mark stands inside it.
        let today = try #require(marks.lines.first?.at)
        #expect(today == Self.at(25, 4).addingTimeInterval(30 * 60))
        #expect(today <= Self.window.upperBound)
        #expect(marks.areas.first?.range == Self.window.lowerBound ... Self.at(31, month: 10))
        #expect(Self.resolve(ChartContext(today: "2026-11-25", medications: [Self.mark("old", kind: .start, date: "2026-09-01")])) == nil)
    }

    @Test("a single day's chart and an empty answer draw no marks")
    func noMarks() throws {
        let context = try Self.decode(Self.body)
        #expect(Self.resolve(context, rangeDays: 1) == nil)
        #expect(Self.resolve(ChartContext(today: "2026-11-25")) == nil)
        #expect(Self.resolve(nil) == nil)
    }

    @Test("cycle phases: switch offered on a chart of days, drawn only when on")
    func cyclePhases() throws {
        let context = try Self.decode(Self.body)
        let off = try #require(Self.resolve(context))
        #expect(off.hasCycle)
        #expect(off.phases.isEmpty)
        let on = try #require(Self.resolve(context, showCycle: true))
        #expect(on.phases.map(\.phase) == [.menstrual, .follicular, .ovulatory, .luteal])
        #expect(on.phases.first?.range == Self.at(1) ... Self.at(6))
        // Half a year is weeks, not days: no ribbon, no switch.
        let long = try #require(Self.resolve(context, rangeDays: 180, showCycle: true))
        #expect(!long.hasCycle)
        #expect(long.phases.isEmpty)
        // Only phases, no other mark: the switch still shows.
        let cycleOnly = ChartContext(today: "2026-11-25", cyclePhases: context.cyclePhases)
        #expect(Self.resolve(cycleOnly)?.hasCycle == true)
    }

    @Test("marks closer than a fingertip share one place on the rail, in time order")
    func railGroups() throws {
        let marks = try #require(Self.resolve(Self.decode(Self.body)))
        // 30 days over 300 pt: 44 pt is about four and a half days.
        let groups = marks.groups(plotWidth: 300, minimumGap: 44)
        #expect(groups.first?.entries.map(\.id) == ["medication:m1", "medication:m3", "illness:ep_flu"])
        #expect(groups.flatMap(\.entries).count == 8)
        #expect(groups.map(\.position) == groups.map(\.position).sorted())
        // Wide enough, every mark stands alone.
        #expect(marks.groups(plotWidth: 10000, minimumGap: 44).count == 8)
    }

    // MARK: - Fold on the start day

    @Test("a dose change on the start day folds into the start as its dose: one line")
    func foldOnStartDay() throws {
        let context = ChartContext(
            today: "2026-11-25",
            medications: [
                Self.mark("s", kind: .start, date: "2026-11-10"),
                Self.mark("d", kind: .doseChange, date: "2026-11-10", dose: "5 mg"),
                Self.mark("later", kind: .doseChange, date: "2026-11-14", dose: "10 mg")
            ]
        )
        let marks = try #require(Self.resolve(context))
        #expect(marks.lines.map(\.id) == ["s", "later"])
        guard case let .medication(start)? = marks.anchors.first?.entry else {
            Issue.record("the start is the first mark")
            return
        }
        #expect(start.kind == .start)
        #expect(start.dose == "5 mg")
        #expect(ChartContextWording.text(.medication(start)) == String(localized: "chartContext.startDose \("Lisinopril") \("5 mg")"))
        // As the server sends it (already folded), nothing changes.
        let folded = [Self.mark("s", kind: .start, date: "2026-11-10", dose: "5 mg")]
        #expect(ChartContextLayout.foldingStartDoses(folded) == folded)
    }

    // MARK: - Words and links

    @Test("each kind takes the web's wording")
    func wording() throws {
        let context = try Self.decode(Self.body)
        let texts = context.medications.map { ChartContextWording.text(.medication($0)) }
        #expect(texts == [
            String(localized: "chartContext.startDose \("Lisinopril") \("2.5 mg")"),
            String(localized: "chartContext.doseChange \("Lisinopril") \("5 mg")"),
            String(localized: "chartContext.startEstimated \("Vitamin D")"),
            String(localized: "chartContext.pause \("Vitamin D")"),
            String(localized: "chartContext.resume \("Vitamin D")"),
            String(localized: "chartContext.stop \("Naproxen")")
        ])
        let bare = Self.mark("b", kind: .doseChange, date: "2026-11-10")
        #expect(ChartContextWording.text(.medication(bare)) == String(localized: "chartContext.doseChangeBare \("Lisinopril")"))
        let plain = Self.mark("p", kind: .start, date: "2026-11-10")
        #expect(ChartContextWording.text(.medication(plain)) == String(localized: "chartContext.start \("Lisinopril")"))
        let open = ChartContextWording.text(.illness(context.illnesses[1]), dayText: { $0 })
        #expect(open == String(localized: "chartContext.illnessOpen \("Erkältung")"))
        let closed = ChartContextWording.text(.illness(context.illnesses[0]), dayText: { $0 })
        #expect(closed == String(localized: "chartContext.illness \("Grippe") \("2026-11-08")"))
        let spoken = ChartContextWording.spoken([.illness(context.illnesses[0])], dayText: { $0 })
        #expect(spoken == "2026-11-06, \(closed)")
    }

    @Test("an href opens the medication or the illness episode, anything else nothing")
    func links() throws {
        let context = try Self.decode(Self.body)
        let change = try #require(ChartContextWording.link(for: .medication(context.medications[1])))
        #expect(change.kind == .medication)
        #expect(change.recordID == "med_lisinopril")
        let flu = try #require(ChartContextWording.link(for: .illness(context.illnesses[0])))
        #expect(flu.kind == .conditionEpisode)
        #expect(flu.recordID == "ep_flu")
        #expect(ChartContextWording.target(href: "/cycle") == nil)
        #expect(ChartContextWording.target(href: "//evil.example/medications/x") == nil)
        #expect(ChartContextWording.target(href: "/medications/a b") == nil)
        #expect(ChartContextWording.target(href: "https://x.example/illness/ep") == nil)
    }

    private static func makeAPI() -> APIClient {
        let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "1.7.0",
            buildNumber: "1"
        )
        return APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
    }

    private static func mark(
        _ id: String,
        kind: ChartContextMedicationMark.Kind,
        date: String,
        dose: String? = nil
    ) -> ChartContextMedicationMark {
        ChartContextMedicationMark(
            id: id,
            medicationId: "med_lisinopril",
            kind: kind,
            date: date,
            name: "Lisinopril",
            dose: dose,
            href: "/medications/med_lisinopril"
        )
    }
}

private final class SeenURLs: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []

    func append(_ url: URL) {
        lock.lock()
        urls.append(url)
        lock.unlock()
    }

    var all: [URL] {
        lock.lock()
        defer { lock.unlock() }
        return urls
    }
}
