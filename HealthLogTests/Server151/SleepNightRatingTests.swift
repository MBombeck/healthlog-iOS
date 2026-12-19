import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping file_length

/// **Server 1.51 (#236, HealthLog#2047): the own rating of a night.**
///
/// `GET /api/sleep/night` carries `rating` (5 very good to 1 very poor, `null`
/// when unrated); `PUT /api/sleep/rating {date, rating}` answers `201` for a
/// first rating, `200` for a replaced one and `422 sleep.rating.future_night`
/// for a night after today. The start page may ask for last night
/// (`kind: "sleep_rating"`, `sleep.rate` and `ask.later:<key>`), but to an app
/// only when the digest read names `sleep_rating` in
/// `X-HealthLog-Hero-Item-Kinds`. Everything sits behind the feature key
/// `sleep.night-rating`; against 1.50 nothing changes.
@Suite("Server 1.51 — own night rating", .serialized, .mockURLSession)
struct SleepNightRatingTests {
    static let key = "daily.asks\nsleep.night-rating"

    private func makeAPI() -> APIClient {
        let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "1.7.2",
            buildNumber: "1"
        )
        return APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
    }

    private static func night(rating: String?) -> String {
        let field = rating.map { #","rating":\#($0)"# } ?? ""
        return #"""
        {"main":{"night":"2026-12-12","source":"APPLE_HEALTH","start":"2026-12-11T22:10:00Z","end":"2026-12-12T06:30:00Z",
          "asleepMinutes":432,"inBedMinutes":500,"awakeMinutes":24,"awakenings":3,"stages":{"CORE":432},
          "segments":[{"stage":"CORE","start":"2026-12-11T22:18:00Z","end":"2026-12-12T06:30:00Z","minutes":432}]},
         "naps":[],"overlays":null\#(field)}
        """#
    }

    private static func ok(_ req: URLRequest, _ body: String, status: Int = 200) -> (HTTPURLResponse, Data) {
        (HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
    }

    private static func body(of req: URLRequest) -> [String: Any] {
        let data = req.httpBody ?? req.httpBodyStream.map { stream in
            stream.open()
            defer { stream.close() }
            var data = Data()
            let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 1024)
            defer { buffer.deallocate() }
            while stream.hasBytesAvailable {
                let read = stream.read(buffer, maxLength: 1024)
                if read <= 0 { break }
                data.append(buffer, count: read)
            }
            return data
        }
        return (data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
    }

    // MARK: - Decode

    @Test("rating decodes: null and absent are unrated, 1 to 5 are the levels, anything else unrated")
    func decodesRating() throws {
        func decode(_ rating: String?) throws -> Int? {
            try JSONDecoder.hlDefault.decode(SleepNightDTO.self, from: Data(Self.night(rating: rating).utf8)).rating
        }
        #expect(try decode("null") == nil)
        for level in 1 ... 5 {
            #expect(try decode("\(level)") == level)
        }
        #expect(try decode("0") == nil)
        #expect(try decode("6") == nil)
        #expect(try decode(#""good""#) == nil)
        // The night itself survives a malformed rating.
        #expect(try JSONDecoder.hlDefault.decode(SleepNightDTO.self, from: Data(Self.night(rating: "9").utf8)).main != nil)
        #expect(SleepRatingLevel.shownOrder.map(\.rawValue) == [5, 4, 3, 2, 1])
    }

    @Test("update path: a night cached before 1.51 has no rating key and reads as unrated, round trip included")
    func oldCacheWithoutRating() throws {
        let old = try JSONDecoder.hlDefault.decode(SleepNightDTO.self, from: Data(Self.night(rating: nil).utf8))
        #expect(old.rating == nil)
        #expect(old.main?.asleepMinutes == 432)
        let reencoded = try JSONDecoder.hlDefault.decode(SleepNightDTO.self, from: JSONEncoder.hlDefault.encode(old))
        #expect(reencoded == old)
        let rated = old.with(rating: 4)
        #expect(rated.rating == 4)
        #expect(rated.main == old.main)
        #expect(try JSONDecoder.hlDefault.decode(SleepNightDTO.self, from: JSONEncoder.hlDefault.encode(rated)).rating == 4)
    }

    // MARK: - Write

    @Test("PUT sends {date, rating}: 201 is a first rating, 200 a replaced one, and the cached night takes it")
    func putCreatesAndReplaces() async throws {
        let repo = SleepNightRepository(api: makeAPI())
        let status = StatusBox()
        let sent = BodyRecorder()
        MockURLProtocol.install { req in
            if req.targets("/api/sleep/night", method: "GET") {
                return Self.ok(req, #"{"data":\#(Self.night(rating: "null")),"error":null}"#)
            }
            #expect(req.targets(SleepNightRepository.ratingPath, method: "PUT"))
            sent.append(Self.body(of: req))
            return Self.ok(req, #"{"data":{"date":"2026-12-12","rating":4},"error":null}"#, status: status.next())
        }
        _ = try await repo.night(forDayKey: nil)
        #expect(await repo.cachedNight(forDayKey: "2026-12-12")?.rating == nil)

        #expect(try await repo.rate(dayKey: "2026-12-12", rating: .good) == .created)
        #expect(try await repo.rate(dayKey: "2026-12-12", rating: .veryGood) == .replaced)
        #expect(sent.values.count == 2)
        #expect(sent.values.first?["date"] as? String == "2026-12-12")
        #expect(sent.values.first?["rating"] as? Int == 4)
        #expect(sent.values.last?["rating"] as? Int == 5)
        // Both cached copies of the night (by its day and as the latest).
        #expect(await repo.cachedNight(forDayKey: "2026-12-12")?.rating == 5)
        #expect(await repo.cachedNight(forDayKey: nil)?.rating == 5)
    }

    @Test("422 sleep.rating.future_night: the face falls back to the stored rating and the line says why")
    func futureNightRollsBack() async {
        let repo = SleepNightRepository(api: makeAPI())
        MockURLProtocol.install { req in
            Self.ok(
                req,
                #"{"data":null,"error":"A night in the future cannot be rated","meta":{"errorCode":"sleep.rating.future_night"}}"#,
                status: 422
            )
        }
        let model = await SleepNightRatingModel()
        let saved = SavedBox()
        let landed = await model.select(.veryGood, dayKey: "2026-12-14", stored: 2) { day, level in
            try await repo.rate(dayKey: day, rating: level)
        } onSaved: { _, _ in saved.mark() }
        #expect(!landed)
        #expect(!saved.value)
        await MainActor.run {
            #expect(model.shown(stored: 2, dayKey: "2026-12-14") == .poor)
            #expect(model.failure(for: "2026-12-14") == .futureNight)
            #expect(model.failure(for: "2026-12-13") == nil)
            #expect(!model.isSaving)
        }
        #expect(SleepRatingSaveFailure(HLError.offline) == .other)
        #expect(SleepRatingSaveFailure(HLError.server(status: 422, code: "sleep.rating.too_old", message: "")) == .other)
    }

    @Test("a tap shows at once, a landed rating stays, the chosen face again sends nothing")
    @MainActor
    func optimisticSelect() async {
        let model = SleepNightRatingModel()
        var applied: [SleepRatingLevel] = []
        var calls = 0
        let landed = await model.select(.fair, dayKey: "2026-12-12", stored: nil) { _, level in
            #expect(level == .fair)
            return .created
        } onSaved: { _, level in
            applied.append(level)
            calls += 1
        }
        #expect(landed)
        #expect(applied == [.fair])
        #expect(model.shown(stored: 3, dayKey: "2026-12-12") == .fair)
        let again = await model.select(.fair, dayKey: "2026-12-12", stored: 3) { _, _ in
            Issue.record("the chosen face again must not save")
            return .replaced
        }
        #expect(!again)
        #expect(calls == 1)
    }

    @Test("the loader takes a landed rating only for the night it shows")
    @MainActor
    func loaderAppliesRating() throws {
        let night = try JSONDecoder.hlDefault.decode(SleepNightDTO.self, from: Data(Self.night(rating: "null").utf8))
        let loader = SleepHypnogramLoader(initialNight: night)
        loader.applyRating(.good, dayKey: "2026-12-11")
        #expect(loader.night?.rating == nil)
        loader.applyRating(.good, dayKey: "2026-12-12")
        #expect(loader.night?.rating == 4)
    }

    // MARK: - Feature key off

    @Test("without sleep.night-rating nothing shows and the category is never named")
    func keyOffShowsNothing() {
        for keys in [nil, "daily.asks", "daily.asks\ndaily.ask-emergency-wallet\ndashboard.hero-item-kinds-declared"] {
            #expect(!SleepNightRatingGate.isShown(featureKeys: keys, active: nil))
            #expect(!TodayHomeD.offeredAskKinds(featureKeys: keys).contains(.sleepRating))
            #expect(!TodayHomeD.sendable(HeroItemKind.allCases, featureKeys: keys, stored: nil).contains(.sleepRating))
            #expect(!HeroItemKind.declaredHeaderValue(featureKeys: keys).contains("sleep_rating"))
            #expect(DailyDigestRepository.digestHeaders(featureKeys: keys).isEmpty)
        }
        #expect(!HeroItemKind.railKinds.contains(.sleepRating))
        // With the key: the faces, the switch (last, as on the web) and the token.
        #expect(SleepNightRatingGate.isShown(featureKeys: Self.key, active: nil))
        #expect(TodayHomeD.offeredAskKinds(featureKeys: Self.key).last == .sleepRating)
        #expect(TodayHomeD.sendable([.doseWindow, .sleepRating], featureKeys: Self.key, stored: nil) == [.doseWindow, .sleepRating])
        // A stored token from a 1.51 server is kept even before the key is read.
        #expect(TodayHomeD.sendable([.sleepRating], featureKeys: nil, stored: ["sleep_rating"]) == [.sleepRating])
        #expect(ServerFeatureKey(rawValue: "sleep.night-rating") == .sleepNightRating)
        #expect(HeroItemKind.sleepRating.label != "settings.dashboard.asks.kind.sleepRating")
    }

    @Test("a reader who may not write the record's measurements gets no faces")
    func readOnlyDelegateGetsNoFaces() throws {
        func entry(_ level: String, canWrite: Bool) throws -> AccountAccessEntry {
            let json = #"{"accountId":"a1","username":"robin","level":"\#(level)","recordKind":"shared","sections":null,"canWrite":\#(canWrite)}"#
            return try JSONDecoder.hlDefault.decode(AccountAccessEntry.self, from: Data(json.utf8))
        }
        #expect(try !SleepNightRatingGate.isShown(featureKeys: Self.key, active: entry("read", canWrite: false)))
        #expect(try SleepNightRatingGate.isShown(featureKeys: Self.key, active: entry("write", canWrite: true)))
    }

    // MARK: - The ask

    static let ask = DailyAsk(
        kind: "sleep_rating",
        tier: "due",
        itemKey: "sleep_rating:2026-12-13",
        title: "Letzte Nacht",
        body: "6 Std. 25 Min.",
        actions: [
            .init(labelKey: "daily.action.rate", intent: "sleep.rate", href: nil),
            .init(labelKey: "daily.action.later", intent: "ask.later:ask-later:2026-12-13:sleep_rating:2026-12-13", href: nil)
        ]
    )

    @Test("sleep.rate opens the sheet; Later sets the ask aside through the dismiss route as usual")
    func askRoutes() throws {
        let rate = try #require(Self.ask.primaryAction)
        let later = try #require(Self.ask.secondaryAction)
        #expect(TodayAskRoute.resolve(rate, kind: Self.ask.kind) == .rateSleep)
        #expect(!TodayAskRoute.resolve(rate, kind: Self.ask.kind).takesRowAway)
        #expect(TodayAskRoute.resolve(rate) == .rateSleep)
        #expect(
            TodayAskRoute.resolve(later, kind: Self.ask.kind) == .later(dismissKey: "ask-later:2026-12-13:sleep_rating:2026-12-13")
        )
        #expect(TodayAskRoute.laterAction(of: Self.ask) == later)
        #expect(Self.ask.kindToken == .sleepRating)
        #expect(TodayAsksPresentation.label(rate) != "daily.action.rate")
        #expect(TodayAskRoute.sleepRatingDay(of: Self.ask) == "2026-12-13")
    }

    @Test("a tap in the sheet saves today's night and then takes the ask off; a refusal leaves it and says why")
    @MainActor
    func askSheetSaves() async throws {
        let saved = BodyRecorder()
        let settled = SavedBox()
        let failure = await SleepRatingAsk.rate(Self.ask, .poor) { day, level in
            saved.append(["date": day, "rating": level.rawValue])
            return .created
        } settled: {
            settled.mark()
        }
        #expect(failure == nil)
        #expect(settled.value)
        #expect(saved.values.first?["date"] as? String == "2026-12-13")
        #expect(saved.values.first?["rating"] as? Int == 2)

        let refusedSettle = SavedBox()
        let refused = await SleepRatingAsk.rate(Self.ask, .poor) { _, _ in
            throw HLError.server(status: 422, code: "sleep.rating.future_night", message: "")
        } settled: {
            refusedSettle.mark()
        }
        #expect(refused == .futureNight)
        #expect(!refusedSettle.value)

        // An ask whose key names no day rates today's night in the profile zone.
        let bare = DailyAsk(kind: "sleep_rating", tier: "due", itemKey: "sleep_rating:x", title: "t", body: nil, actions: [])
        let now = Date(timeIntervalSince1970: 1_797_000_000)
        let zone = try #require(TimeZone(identifier: "Europe/Berlin"))
        #expect(TodayAskRoute.sleepRatingDay(of: bare, now: now, timeZone: zone) == ProfileDay.key(for: now, timeZone: zone))
    }

    @Test("the ask decodes from a 1.51 digest and the card shows it")
    func askDecodes() throws {
        let json = #"""
        {"asks":[{"kind":"sleep_rating","tier":"due","itemKey":"sleep_rating:2026-12-13","title":"Letzte Nacht",
          "body":"6 Std. 25 Min.","subject":null,"actions":[{"labelKey":"daily.action.rate","intent":"sleep.rate"},
          {"labelKey":"daily.action.later","intent":"ask.later:ask-later:2026-12-13:sleep_rating:2026-12-13"}],"learnMore":null}]}
        """#
        struct Page: Decodable {
            let asks: [DailyAsk]
        }
        let ask = try #require(JSONDecoder.hlDefault.decode(Page.self, from: Data(json.utf8)).asks.first)
        #expect(ask == Self.ask)
    }

    // MARK: - Header

    @Test("the digest read names sleep_rating in X-HealthLog-Hero-Item-Kinds only with the key")
    func digestHeader() async throws {
        let headers = HeaderBox()
        MockURLProtocol.install { req in
            headers.append(req.value(forHTTPHeaderField: HeroItemKind.declaredHeader))
            return Self.ok(req, #"{"data":\#(HomeDHermeticFixtures.digestJSON),"error":null}"#)
        }
        _ = try await DailyDigestRepository(api: makeAPI(), featureKeys: { Self.key }).fetch()
        _ = try await DailyDigestRepository(api: makeAPI(), featureKeys: { "daily.asks" }).fetch()
        #expect(headers.values.count == 2)
        let named = try #require(headers.values.first.flatMap { $0 })
        #expect(named.split(separator: ",").map(String.init) == HeroItemKind.allCases.map(\.rawValue))
        #expect(named.hasSuffix("feature_offer,sleep_rating"))
        #expect(headers.values.last == .some(nil))
    }

    // MARK: - The measurement

    @Test("SLEEP_QUALITY_SELF lists with its name, no unit, in sleep, and is deleted like any reading")
    func measurementType() throws {
        let row = #"{"id":"r1","type":"SLEEP_QUALITY_SELF","value":4,"unit":"score","measuredAt":"2026-12-12T06:30:00Z","source":"MANUAL","externalId":"sleep-rating:2026-12-12"}"#
        let page = try JSONDecoder.hlDefault.decode(
            MeasurementListWireResponse.self,
            from: Data(#"{"measurements":[\#(row)],"meta":{"total":1,"limit":50,"offset":0}}"#.utf8)
        )
        let domain = try #require(page.measurements.first?.toDomain())
        #expect(domain.kind == .sleepQualitySelf)
        #expect(MetricKind.sleepQualitySelf.unit.isEmpty)
        #expect(MetricKind.sleepQualitySelf.descriptor.formatStyle == .integer)
        #expect(MetricKind.sleepQualitySelf.descriptor.trendPolarity == .neutral)
        #expect(MetricKind.sleepQualitySelf.descriptor.sfSymbol == "moon")
        #expect(CategoryAssignmentMap.bundledFallback.categoryId(forRawType: "SLEEP_QUALITY_SELF") == "sleep")
        #expect(MeasurementRanges.range(for: .sleepQualitySelf) == nil)
        var title = MetricKind.sleepQualitySelf.descriptor.title
        title.locale = Locale(identifier: "de")
        #expect(String(localized: title) == "Schlafqualität (eigene Bewertung)")
        title.locale = Locale(identifier: "en")
        #expect(String(localized: title) == "Sleep quality (own rating)")
    }

    @Test("the level names are the web's, in German and English")
    func levelNames() {
        let english = ["Very good", "Good", "Fair", "Poor", "Very poor"]
        let german = ["Sehr gut", "Gut", "Mittelmäßig", "Schlecht", "Sehr schlecht"]
        for (index, level) in SleepRatingLevel.shownOrder.enumerated() {
            let key = "sleep.rating.level\(level.rawValue)"
            var en = LocalizedStringResource(String.LocalizationValue(key))
            en.locale = Locale(identifier: "en")
            var de = LocalizedStringResource(String.LocalizationValue(key))
            de.locale = Locale(identifier: "de")
            #expect(String(localized: en) == english[index])
            #expect(String(localized: de) == german[index])
        }
    }
}

// MARK: - Recorders

private final class StatusBox: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        return count == 1 ? 201 : 200
    }
}

private final class BodyRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [[String: Any]] = []

    func append(_ body: [String: Any]) {
        lock.lock()
        defer { lock.unlock() }
        stored.append(body)
    }

    var values: [[String: Any]] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
}

private final class HeaderBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String?] = []

    func append(_ value: String?) {
        lock.lock()
        defer { lock.unlock() }
        stored.append(value)
    }

    var values: [String?] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
}

private final class SavedBox: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    func mark() {
        lock.lock()
        defer { lock.unlock() }
        flag = true
    }

    var value: Bool {
        lock.lock()
        defer { lock.unlock() }
        return flag
    }
}
