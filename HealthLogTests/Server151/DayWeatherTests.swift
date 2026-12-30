import Foundation
@testable import HealthLog
import Testing

/// Server 1.51 (#246, HealthLog#2146): the optional `weather` block of
/// `GET /api/day/{date}`, shown below "Unterwegs" as the web's day view does.
@Suite("Day weather — server 1.51")
struct DayWeatherTests {
    private static let full = #"""
    {"date":"2026-12-18","movement":null,
     "weather":{"temperature":{"unit":"celsius","min":-0.5,"max":6.9},
                "precipitation":{"unit":"mm","total":1.2},
                "pressureSwingHpa":3.6,
                "flags":{"hotNight":false,"veryPoorAir":true,"highPollen":["grass","birch"]}}}
    """#

    private static func payload(_ json: String) throws -> DayMovementPayload {
        try JSONDecoder.hlDefault.decode(DayMovementPayload.self, from: Data(json.utf8))
    }

    private static let de = Locale(identifier: "de_DE")

    @Test("The block decodes as sent: units, values and the server's flags")
    func decodesTheBlock() throws {
        let weather = try #require(try Self.payload(Self.full).weather)
        #expect(weather.temperatureUnit == "celsius")
        #expect(weather.low == -0.5)
        #expect(weather.high == 6.9)
        #expect(weather.precipitationUnit == "mm")
        #expect(weather.precipitation == 1.2)
        #expect(weather.pressureSwingHpa == 3.6)
        #expect(weather.flags == DayWeather.Flags(hotNight: false, veryPoorAir: true, highPollen: ["grass", "birch"]))
    }

    @Test("Without the block (1.50, a delegate, the module off, no stored row) there is no weather")
    func absentBlockIsNoWeather() throws {
        let old = try Self.payload(#"{"date":"2026-12-18","movement":null}"#)
        #expect(old.weather == nil)
        #expect(old.blockPresent)
        let broken = try Self.payload(#"{"date":"2026-12-18","movement":null,"weather":"x"}"#)
        #expect(broken.weather == nil, "a malformed block costs the weather, never the movement")
        #expect(broken.blockPresent)
    }

    @Test("A null field is left out, never shown as zero; nothing at all hides the section")
    func nullsAreLeftOut() throws {
        let json = #"""
        {"movement":null,"weather":{"temperature":{"unit":"fahrenheit","min":null,"max":44.4},
         "precipitation":{"unit":"in","total":null},"pressureSwingHpa":null,
         "flags":{"hotNight":true,"veryPoorAir":false,"highPollen":[]}}}
        """#
        let weather = try #require(try Self.payload(json).weather)
        let rows = EnvironmentMovementSection.weatherRows(weather, locale: Self.de)
        #expect(rows.map(\.id) == ["high"])
        #expect(rows.first?.value == "44,4\u{00A0}°F")
        #expect(EnvironmentMovementSection.weatherFlags(weather).count == 1)
        let empty = DayWeather()
        #expect(!empty.hasContent)
        #expect(EnvironmentMovementSection.weatherRows(empty).isEmpty)
        #expect(EnvironmentMovementSection.weatherFlags(empty).isEmpty)
    }

    @Test("Rows in the web's order with the units as sent")
    func rowsInOrder() throws {
        let weather = try #require(try Self.payload(Self.full).weather)
        let rows = EnvironmentMovementSection.weatherRows(weather, locale: Self.de)
        #expect(rows.map(\.id) == ["low", "high", "precip", "pressure"])
        #expect(rows.map(\.value) == ["-0,5\u{00A0}°C", "6,9\u{00A0}°C", "1,2\u{00A0}mm", "3,6\u{00A0}hPa"])
        let inches = DayWeather(precipitationUnit: "in", precipitation: 0.05)
        #expect(EnvironmentMovementSection.weatherRows(inches, locale: Self.de).first?.value == "0,05\u{00A0}in")
    }

    @Test("Flags are the server's, in the web's order; an unknown pollen kind reads as sent")
    func flagsAsSent() {
        let weather = DayWeather(flags: .init(hotNight: true, veryPoorAir: true, highPollen: ["grass", "cedar"]))
        let lines = EnvironmentMovementSection.weatherFlags(weather)
        #expect(lines.count == 3)
        #expect(lines.first == String(localized: "environment.weather.flag.hotNight"))
        #expect(lines.last == String(localized: "environment.weather.flag.veryPoorAir"))
        #expect(lines[1].contains("cedar"))
        #expect(lines[1].contains(String(localized: "environment.weather.pollen.grass")))
    }

    @Test("The store carries each day's weather and drops it on a day without")
    @MainActor
    func storeFollowsTheDay() async {
        let sunny = DayWeather(low: 1, high: 5)
        let store = MovementStore(
            fetchStatus: { DawarichStatus(connected: true, oldestDay: "2026-12-01", latestDay: "2026-12-18") },
            fetchDayRead: { day in DayRead(movement: nil, weather: day == "2026-12-18" ? sunny : nil) },
            today: { "2026-12-19" }
        )
        await store.load()
        #expect(store.weather == sunny)
        await store.step(by: -1)
        #expect(store.weather == nil)
        await store.step(by: 1)
        #expect(store.weather == sunny)
    }

    @Test("Update path: the movement-only store an earlier build built shows no weather and the same days")
    @MainActor
    func movementOnlyStoreUnchanged() async {
        let movement = DayMovement(distance: nil, placesVisited: 3, awayFromHomeMinutes: nil, travel: nil)
        let store = MovementStore(
            fetchStatus: { DawarichStatus(connected: true, latestDay: "2026-12-18") },
            fetchDay: { _ in movement },
            today: { "2026-12-19" }
        )
        await store.load()
        #expect(store.phase == .ready)
        #expect(store.dayPhase == .loaded(movement))
        #expect(store.weather == nil)
    }

    // MARK: - Without Dawarich

    private actor Reads {
        private(set) var days: [String] = []
        func note(_ day: String) {
            days.append(day)
        }
    }

    private static func context(days: Int = 3, latest: String? = "2027-01-03") -> EnvironmentContextSummaryDTO {
        EnvironmentContextSummaryDTO(days: days, latestDate: latest, latestFetchedAt: nil)
    }

    @Test("Without a movement day the weather opens on the last stored day and steps back past a day without one")
    @MainActor
    func weatherAloneStepsThroughDays() async {
        let weather = DayWeather(low: 1, high: 5)
        let store = DayWeatherStore(
            fetch: { $0 == "2027-01-02" ? nil : weather },
            isServed: { true },
            today: { "2027-01-03" }
        )
        // The server counts rows, so the missing 2 January is not in there.
        await store.load(context: Self.context(days: 2))
        #expect(store.selectedDay == "2027-01-03")
        #expect(store.phase == .loaded(weather))
        #expect(!store.canGoForward, "never into the future")
        await store.step(by: -1)
        #expect(store.phase == .loaded(nil), "a day without a stored row says so and keeps the switcher")
        await store.step(by: -1)
        #expect(store.selectedDay == "2027-01-01")
        #expect(store.phase == .loaded(weather))
    }

    @Test("A gap of weeks in the stored days locks no older day away")
    @MainActor
    func olderDaysStayReachableAcrossAGap() async {
        let weather = DayWeather(low: 1, high: 5)
        let stored = ["2027-01-03", "2027-01-02", "2026-12-01"]
        let store = DayWeatherStore(
            fetch: { stored.contains($0) ? weather : nil },
            isServed: { true },
            today: { "2027-01-03" }
        )
        await store.load(context: Self.context(days: stored.count))
        for _ in 0 ..< 33 {
            await store.step(by: -1)
        }
        #expect(store.selectedDay == "2026-12-01")
        #expect(store.phase == .loaded(weather))
    }

    @Test("A movement read that works on the second try brings the weather with it")
    @MainActor
    func weatherFollowsAMovementRetry() async {
        struct Down: Error {}
        actor Attempts {
            private var count = 0
            func next() -> Int {
                count += 1
                return count
            }
        }
        let attempts = Attempts()
        let movement = MovementStore(
            fetchStatus: {
                if await attempts.next() == 1 { throw Down() }
                return DawarichStatus(connected: false)
            },
            fetchDayRead: { _ in DayRead(movement: nil, weather: nil) },
            today: { "2027-01-03" }
        )
        let weather = DayWeatherStore(
            fetch: { _ in DayWeather(low: 1) },
            isServed: { true },
            today: { "2027-01-03" }
        )
        await movement.load()
        await weather.follow(movement.phase, context: Self.context())
        #expect(movement.phase == .failed)
        #expect(weather.phase == .hidden)
        await movement.retry()
        await weather.follow(movement.phase, context: Self.context())
        #expect(movement.phase == .notConnected)
        #expect(weather.phase == .loaded(DayWeather(low: 1)))
        await weather.follow(.ready, context: Self.context())
        #expect(weather.phase == .hidden, "a movement day carries the weather itself")
    }

    @Test("A server before 1.51 gets no extra request and shows nothing")
    @MainActor
    func olderServerIsNotAsked() async {
        let reads = Reads()
        let store = DayWeatherStore(
            fetch: { day in await reads.note(day)
                return DayWeather(low: 1)
            },
            isServed: { false },
            today: { "2027-01-03" }
        )
        await store.load(context: Self.context())
        #expect(store.phase == .hidden)
        #expect(await reads.days.isEmpty)
    }

    @Test("No block, no stored day or a failed first read keeps the section away")
    @MainActor
    func nothingToShowStaysAway() async {
        struct Down: Error {}
        let none = DayWeatherStore(fetch: { _ in nil }, isServed: { true }, today: { "2027-01-03" })
        await none.load(context: Self.context())
        #expect(none.phase == .hidden)
        let empty = DayWeatherStore(fetch: { _ in DayWeather(low: 1) }, isServed: { true }, today: { "2027-01-03" })
        await empty.load(context: Self.context(days: 0, latest: nil))
        #expect(empty.phase == .hidden)
        let down = DayWeatherStore(fetch: { _ in throw Down() }, isServed: { true }, today: { "2027-01-03" })
        await down.load(context: Self.context())
        #expect(down.phase == .hidden)
    }

    @Test("A day that fails can be read again; a day already read stays on screen")
    @MainActor
    func failedDayCanBeRetried() async {
        struct Down: Error {}
        actor Switch {
            var isDown = false
            func set(_ value: Bool) {
                isDown = value
            }
        }
        let network = Switch()
        let store = DayWeatherStore(
            fetch: { _ in
                if await network.isDown { throw Down() }
                return DayWeather(low: 1)
            },
            isServed: { true },
            today: { "2027-01-03" }
        )
        await store.load(context: Self.context())
        await network.set(true)
        await store.load(context: Self.context())
        #expect(store.phase == .loaded(DayWeather(low: 1)))
        await store.step(by: -1)
        #expect(store.phase == .failed)
        await network.set(false)
        await store.retry()
        #expect(store.phase == .loaded(DayWeather(low: 1)))
    }
}
