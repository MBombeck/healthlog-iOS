import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

// Paket „Server 1.50 A“: the three additive contracts of server 1.50.0 and the
// update path against a 1.49 server that sends none of the new fields.
//
// Payloads follow `docs/api/openapi.yaml` on `release/v1.50.0` (the push
// wire of #198, the `SAME_TIME_BASELINE` `daily_total` value of #194, the
// `ocr-failed` outcome and `InboundLabValuesEnvelope`).

// MARK: - SYNC_STALLED (#198)

@Suite("Server 1.50: SYNC_STALLED")
@MainActor
struct Server150ASyncStalledTests {
    /// The direct APNs userInfo (`aps.alert`, `aps.category`, `eventType`, `source`, `url`).
    private func directPayload(source: String) -> APNsPayload? {
        APNsPayload.parse(userInfo: [
            "aps": [
                "alert": ["title": "Apple Health has gone quiet", "body": "Opening HealthLog once is enough."],
                "category": "SYNC_STALLED",
                "thread-id": "SYNC_STALLED"
            ],
            "eventType": "SYNC_STALLED",
            "source": source,
            "url": "/settings/integrations#\(source)"
        ])
    }

    /// The relay envelope `t: SYNC_STALLED`, `d: { source }`, no url, as the
    /// extension rebuilds it.
    private func relayPayload(source: String) throws -> APNsPayload? {
        let object: [String: Any] = [
            "v": 1, "t": "SYNC_STALLED", "id": "01JTESTSYNCSTALLED000000000", "iat": 1, "exp": 2,
            "d": ["source": source],
            "n": ["title": "Garmin has gone quiet", "body": "Garmin has sent nothing since yesterday."],
            "ui": ["category": "SYNC_STALLED", "level": "active"]
        ]
        let json = try #require(RelayJSON(any: object))
        let plaintext = RelayPlaintext(
            version: 1,
            type: "SYNC_STALLED",
            id: "01JTESTSYNCSTALLED000000000",
            issuedAt: 1,
            expiresAt: 2,
            json: json
        )
        let info = RelayNotificationRebuilder.userInfo(from: plaintext)
        #expect(info["url"] == nil)
        return APNsPayload.parse(userInfo: info)
    }

    @Test("Apple Health only opens the app, directly and over the relay")
    func appleHealthOpensApp() throws {
        let direct = try #require(directPayload(source: "apple-health"))
        #expect(direct.source == "apple-health")
        #expect(NotificationService.bodyTapTarget(for: direct) == nil)
        let relay = try #require(try relayPayload(source: "apple-health"))
        #expect(relay.eventType == "SYNC_STALLED")
        #expect(NotificationService.bodyTapTarget(for: relay) == nil)
    }

    @Test("Other sources open the integrations page, directly and over the relay", arguments: [
        "garmin", "oura", "whoop", "withings", "google-health", "polar", "nightscout"
    ])
    func otherSourcesOpenIntegrations(source: String) throws {
        let direct = try #require(directPayload(source: source))
        #expect(NotificationService.bodyTapTarget(for: direct) == .route(.settingsIntegrations))
        let relay = try #require(try relayPayload(source: source))
        #expect(NotificationService.bodyTapTarget(for: relay) == .route(.settingsIntegrations))
    }

    @Test("An unknown or missing source opens the app and nothing else")
    func unknownSource() {
        #expect(SyncStalledPush.target(source: nil) == .openApp)
        #expect(SyncStalledPush.target(source: "fitbit") == .openApp)
    }

    @Test("The relay shows the template, without actions, at the active level")
    func relayTemplate() {
        #expect(RelayTemplate.syncStalled == SyncStalledPush.eventType)
        #expect(RelayTemplate.isKnownAlert("SYNC_STALLED"))
        #expect(!RelayTemplate.isKnownSilent("SYNC_STALLED"))
        #expect(RelayTemplate.level("active", type: "SYNC_STALLED") == .active)
        // Never time-sensitive, whatever the plaintext says.
        #expect(RelayTemplate.level("time-sensitive", type: "SYNC_STALLED") == .active)
        #expect(NotificationService.categorySyncStalled == "SYNC_STALLED")
    }

    @Test("The notification settings name the event, with the web's hint")
    func settingsRow() {
        #expect(NotificationEventLocalization.title(for: "SYNC_STALLED") == String(localized: "notifications.event.syncStalled"))
        #expect(NotificationEventLocalization.hint(for: "SYNC_STALLED") != nil)
        #expect(NotificationEventLocalization.listed(["SYNC_STALLED", "SYSTEM_ALERT"]) == ["SYNC_STALLED", "SYSTEM_ALERT"])
    }

    @Test("Update path: a 1.49 push without source keeps routing by url")
    func pushWithoutSource() throws {
        let anomaly = try #require(APNsPayload.parse(userInfo: ["eventType": "SECURITY_ALERT", "url": "/settings/security"]))
        #expect(anomaly.source == nil)
        #expect(NotificationService.bodyTapTarget(for: anomaly) == .route(.settingsSecurity))
    }

    @Test("quietDevices decodes from the GET; a 1.49 answer without it stays nil")
    func quietDevices() throws {
        let with = #"""
        {"entries":[],"lastSyncedAt":"2026-11-24T08:00:00.000Z",
         "quietDevices":[{"model":"iPhone17,1","quietSince":"2026-11-23T07:30:00.000Z"},{"model":null,"quietSince":"2026-11-22T07:30:00.000Z"}]}
        """#
        let config = try JSONDecoder.hlDefault.decode(HealthKitSyncConfig.self, from: Data(with.utf8))
        #expect(config.quietDevices?.count == 2)
        #expect(config.quietDevices?.first?.model == "iPhone17,1")
        #expect(config.quietDevices?.last?.model == nil)
        let line = try AppleHealthIntegrationDetailScreen.quietDeviceLine(#require(config.quietDevices?.last))
        #expect(line.contains(String(localized: "integration.health.quietDevice.unnamed")))

        let old = #"{"entries":[],"lastSyncedAt":"2026-11-24T08:00:00.000Z"}"#
        let oldConfig = try JSONDecoder.hlDefault.decode(HealthKitSyncConfig.self, from: Data(old.utf8))
        #expect(oldConfig.quietDevices == nil)
        // The PATCH echo keeps the GET's list and never sends it back.
        let echo = HealthKitSyncConfig(entries: [], lastSyncedAt: nil).keepingReadFields(of: config)
        #expect(echo.quietDevices == config.quietDevices)
        let body = try #require(String(data: JSONEncoder.hlDefault.encode(echo), encoding: .utf8))
        #expect(!body.contains("quietDevices"))
    }
}

// MARK: - SAME_TIME_BASELINE daily_total (#194)

@Suite("Server 1.50: SAME_TIME_BASELINE daily_total")
@MainActor
struct Server150ADailyTotalTests {
    private static func decode(_ json: String) throws -> DerivedMetricDTO {
        try JSONDecoder.hlDefault.decode(DerivedMetricDTO.self, from: Data(json.utf8))
    }

    private static func ok(_ value: String) -> String {
        #"""
        {"metric":"SAME_TIME_BASELINE","status":"ok","value":\#(value),
         "coverage":{"requiredInputs":1,"presentInputs":1,"historyDays":14,"missing":[]},
         "confidence":{"score":80,"band":"high"},
         "provenance":{"inputs":["ACTIVITY_STEPS"],"source":"live","windowDays":14,"computedAt":"2026-12-05T10:00:00+01:00"},
         "reason":null}
        """#
    }

    private static func gated(_ reason: String, historyDays: Int) -> String {
        #"""
        {"metric":"SAME_TIME_BASELINE","status":"insufficient","value":null,
         "coverage":{"requiredInputs":1,"presentInputs":1,"historyDays":\#(historyDays),"missing":[]},
         "confidence":null,
         "provenance":{"inputs":[],"source":"live","windowDays":14,"computedAt":"2026-12-05T10:00:00+01:00"},
         "reason":"\#(reason)"}
        """#
    }

    static let dailyValue = #"""
    {"mode":"daily_total","type":"ACTIVITY_STEPS","unit":"count","timezone":"Europe/Berlin","dateKey":"2026-12-05",
     "todayValue":4200,"typicalValue":8100,"typicalLow":6200,"typicalHigh":9800,"percentOfTypical":52,
     "dayRangeReached":"not_yet","source":"GARMIN","updatedAt":"2026-12-05T09:12:00.000Z",
     "baselineDays":14,"windowDays":14}
    """#

    static let hourlyValue = #"""
    {"type":"ACTIVITY_STEPS","unit":"count","timezone":"Europe/Berlin","dateKey":"2026-12-05","asOfHour":2,
     "todayValue":300,"typicalValue":250,"typicalLow":200,"typicalHigh":320,"delta":50,"percentOfTypical":120,
     "band":"within","todayCurve":[0,100,300],"typicalCurve":[0,90,250],"baselineDays":20,"windowDays":28}
    """#

    @Test("daily_total decodes every field into its own projection, never into the hourly one")
    func decodesDailyTotal() throws {
        let dto = try Self.decode(Self.ok(Self.dailyValue))
        #expect(dto.sameTimeBaseline == nil)
        let total = try #require(dto.sameTimeDailyTotal)
        #expect(total.type == .activitySteps)
        #expect(total.todayValue == 4200)
        #expect(total.typicalValue == 8100)
        #expect(total.typicalLow == 6200)
        #expect(total.typicalHigh == 9800)
        #expect(total.percentOfTypical == 52)
        #expect(total.dayRangeReached == .notYet)
        #expect(total.source == "GARMIN")
        #expect(total.updatedAt == APNsPayload.parseISO8601("2026-12-05T09:12:00.000Z"))
        #expect(total.baselineDays == 14)
        #expect(total.windowDays == 14)
    }

    @Test("A nullable percentage and every dayRangeReached value decode", arguments: ["not_yet", "within", "above"])
    func reachedValues(raw: String) throws {
        let value = Self.dailyValue
            .replacingOccurrences(of: #""dayRangeReached":"not_yet""#, with: #""dayRangeReached":"\#(raw)""#)
            .replacingOccurrences(of: #""percentOfTypical":52"#, with: #""percentOfTypical":null"#)
        let total = try #require(try Self.decode(Self.ok(value)).sameTimeDailyTotal)
        #expect(total.dayRangeReached.rawValue == raw)
        #expect(total.percentOfTypical == nil)
    }

    @Test("Update path: a 1.49 hourly value without mode still decodes as before")
    func hourlyWithoutMode() throws {
        let dto = try Self.decode(Self.ok(Self.hourlyValue))
        #expect(dto.value?.mode == nil)
        #expect(dto.sameTimeBaseline?.asOfHour == 2)
        #expect(dto.sameTimeDailyTotal == nil)
    }

    @Test("1.50 hourly carries mode hourly and still decodes")
    func hourlyWithMode() throws {
        let value = Self.hourlyValue.replacingOccurrences(of: "{\"type\"", with: "{\"mode\":\"hourly\",\"type\"")
        let dto = try Self.decode(Self.ok(value))
        #expect(dto.sameTimeBaseline != nil)
        #expect(dto.sameTimeDailyTotal == nil)
    }

    @Test("An unknown mode shows neither form")
    func unknownMode() throws {
        let value = Self.hourlyValue.replacingOccurrences(of: "{\"type\"", with: "{\"mode\":\"weekly\",\"type\"")
        let dto = try Self.decode(Self.ok(value))
        #expect(dto.sameTimeBaseline == nil)
        #expect(dto.sameTimeDailyTotal == nil)
    }

    @Test("learning_usual_total counts toward 7 days, no_total_today hides the card")
    func gates() throws {
        let learning = try Self.decode(Self.gated("learning_usual_total", historyDays: 4))
        #expect(learning.sameTimeBaselineGate == .learningUsualTotal(historyDays: 4))
        #expect(learning.sameTimeBaselineGate?.reason == "learning_usual_total")
        let progress = try #require(SameTimeBaselineBlock.learningProgress(learning.sameTimeBaselineGate))
        #expect(progress.historyDays == 4)
        #expect(progress.target == 7)

        let none = try Self.decode(Self.gated("no_total_today", historyDays: 14))
        #expect(none.sameTimeBaselineGate == .noTotalToday)
        #expect(SameTimeBaselineBlock.learningProgress(none.sameTimeBaselineGate) == nil)

        // The hourly learning gate keeps its 14-day floor.
        let hourly = try Self.decode(Self.gated("learning_usual_day", historyDays: 9))
        #expect(SameTimeBaselineBlock.learningProgress(hourly.sameTimeBaselineGate)?.target == 14)
    }

    @Test("The track places band, median and fill on one scale from zero")
    func trackPlacement() throws {
        let placement = try #require(SameTimeDayTrackScale.placement(today: 4200, low: 6200, median: 8100, high: 9800))
        let scale = 9800 * 1.25
        #expect(abs(placement.bandStart - 6200 / scale) < 1e-9)
        #expect(abs(placement.bandEnd - 9800 / scale) < 1e-9)
        #expect(abs(placement.median - 8100 / scale) < 1e-9)
        #expect(abs(placement.today - 4200 / scale) < 1e-9)
        // A day past its usual range widens the scale so the fill never ends flush.
        let past = try #require(SameTimeDayTrackScale.placement(today: 20000, low: 6200, median: 8100, high: 9800))
        #expect(past.today < 1)
        #expect(SameTimeDayTrackScale.placement(today: .nan, low: 1, median: 2, high: 3) == nil)
    }

    @Test("Framing and stamp use the web's words with the source label")
    func texts() throws {
        let total = try #require(try Self.decode(Self.ok(Self.dailyValue)).sameTimeDailyTotal)
        let framing = SameTimeBaselineBlock.dailyFraming(total)
        #expect(!framing.contains("–"))
        let now = try #require(APNsPayload.parseISO8601("2026-12-05T11:00:00.000Z"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Berlin"))
        let stamp = SameTimeBaselineBlock.dailyStamp(total, now: now, calendar: calendar)
        #expect(stamp.contains("Garmin"))
        let tomorrow = now.addingTimeInterval(24 * 3600)
        let yesterdayStamp = SameTimeBaselineBlock.dailyStamp(total, now: tomorrow, calendar: calendar)
        #expect(yesterdayStamp.contains(String(localized: "insights.sameTimeBaseline.daily.updatedYesterday")))
    }
}

// MARK: - Documents: ocr-failed and lab values without AI

@Suite("Server 1.50: documents ocr-failed and lab values", .serialized, .mockURLSession, .timeLimit(.minutes(1)))
@MainActor
struct Server150ADocumentTests {
    private static func detailJSON(
        status: String = "STORED",
        kind: String = "LAB_RESULT",
        hasContentIndex: Bool = true,
        outcome: String? = nil,
        facts: String = "[]",
        providerType: String = "null"
    ) -> String {
        let outcomeField = outcome.map { #","lastIndexOutcome":"\#($0)""# } ?? ""
        return #"""
        {"id":"d1","kind":"\#(kind)","title":"Labor","filename":"labor.pdf","mimeType":"application/pdf",
         "byteSize":10,"status":"\#(status)","providerType":\#(providerType),"reportDate":null,"documentDate":null,
         "errorReason":null,"factCount":0,"pendingCount":0,"conditionLinks":[],"servingClass":"inline",
         "hasContentIndex":\#(hasContentIndex),
         "createdAt":"2026-11-01T09:00:00.000Z","updatedAt":"2026-11-01T09:00:00.000Z","facts":\#(facts)\#(outcomeField)}
        """#
    }

    private static let pendingFact = #"""
    {"id":"f1","factType":"OBSERVATION","status":"PENDING","confidence":0.9,"needsReview":false,
     "data":{"name":"Hämoglobin","value":14.1,"unit":"g/dL"},"provenance":{"sourceText":"Hb 14,1 g/dL","page":1,"confidence":0.9}}
    """#

    private func decodeDetail(_ json: String) throws -> InboundDocumentDetail {
        try JSONDecoder.hlDefault.decode(InboundDocumentDetail.self, from: Data(json.utf8))
    }

    @Test("ocr-failed is its own flag and its own notice; 1.49 outcomes stay as they were")
    func ocrFailed() throws {
        let doc = try decodeDetail(Self.detailJSON(hasContentIndex: false, outcome: "ocr-failed")).document
        #expect(doc.ocrFailed)
        #expect(!doc.isTooLargeToRead)
        #expect(DocumentReadNotice.ocrFailed.message == String(localized: "documents.read.ocrFailed"))
        let old = try decodeDetail(Self.detailJSON(outcome: "resource-limit")).document
        #expect(!old.ocrFailed)
        #expect(old.isTooLargeToRead)
        let none = try decodeDetail(Self.detailJSON()).document
        #expect(!none.ocrFailed)
    }

    @Test("The read without AI is offered only where the server names it and nothing is staged")
    func offerGate() throws {
        let doc = try decodeDetail(Self.detailJSON()).document
        func offers(_ document: InboundDocument, facts: [ExtractedFact] = [], open: Bool = true, labs: Bool = true) -> Bool {
            DocumentDetailScreen.offersLabValuesRead(document: document, facts: facts, featureOpen: open, labsModuleEnabled: labs)
        }
        #expect(offers(doc))
        // Update path: a 1.49 server names no key, so nothing is offered.
        #expect(!offers(doc, open: false))
        #expect(!offers(doc, labs: false))
        #expect(try !offers(decodeDetail(Self.detailJSON(kind: "DOCTOR_REPORT")).document))
        #expect(try !offers(decodeDetail(Self.detailJSON(hasContentIndex: false)).document))
        #expect(try !offers(decodeDetail(Self.detailJSON(status: "CONFIRMED")).document))
        let staged = try decodeDetail(Self.detailJSON(facts: "[\(Self.pendingFact)]"))
        #expect(!offers(staged.document, facts: staged.facts))
    }

    @Test("The feature key opens from /api/version features and stays closed without it")
    func featureKey() {
        #expect(ServerFeatureKey.documentLabValues.rawValue == "documents.lab-values-extract")
        let stored = ServerFeatureKeys.joined(["day.dose-offset", "documents.lab-values-extract"])
        #expect(ServerFeatureKeys.isOpen(.documentLabValues, in: stored))
        let old = ServerFeatureKeys.joined(["day.dose-offset", "push.live-activity-start-id"])
        #expect(!ServerFeatureKeys.isOpen(.documentLabValues, in: old))
        // Only the exact key opens it.
        #expect(!ServerFeatureKeys.isOpen(.documentLabValues, in: ServerFeatureKeys.joined(["documents.lab-values"])))
    }

    @Test("POST …/lab-values decodes the InboundLabValuesEnvelope with its staged facts")
    func readLabValues() async throws {
        let body = #"{"data":\#(Self.detailJSON(status: "EXTRACTED", facts: "[\(Self.pendingFact)]", providerType: "\"local-parser\"")),"error":null,"meta":{"requestId":"r1"}}"#
        MockURLProtocol.install { req in
            #expect(req.url?.path == "/api/documents/inbound/d1/lab-values")
            #expect(req.httpMethod == "POST")
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }
        let baseURL = try #require(URL(string: "https://test.healthlog.local"))
        let env = AppEnvironment(
            baseURL: baseURL,
            bundleID: "dev.healthlog.app",
            appVersion: "1.7.0",
            buildNumber: "1"
        )
        let keychain = InMemoryKeychain()
        try? keychain.setString("token", forKey: KeychainKey.authToken)
        let repo = DocumentsRepository(api: APIClient(environment: env, keychain: keychain, sessionConfiguration: .mock()))
        let detail = try await repo.readLabValues(id: "d1")
        #expect(detail.document.providerType == "local-parser")
        #expect(detail.facts.count == 1)
        #expect(InboundDocumentDetail.labFactCount(in: detail.facts) == 1)
    }
}
