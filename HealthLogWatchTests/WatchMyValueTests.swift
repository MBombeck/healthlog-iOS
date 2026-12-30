import Foundation
import SwiftUI
import Testing
import WidgetKit

/// **"My value" on the Watch (#369).** The face shows the value that was
/// picked or says that it is missing, never another one; a widget from before
/// the settings keeps showing the last reading.
@Suite("Watch: my value (#369)")
@MainActor
struct WatchMyValueTests {
    private final class BundleToken {}

    /// 23 December 2026, 14:00 in Berlin.
    private static let now = Date(timeIntervalSince1970: 1_798_030_800)
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin") ?? .current
        return calendar
    }()

    private static func words(_ language: String) throws -> WatchWidgetWords {
        let path = try #require(Bundle(for: BundleToken.self).path(forResource: language, ofType: "lproj"))
        return try WatchWidgetWords(
            bundle: #require(Bundle(path: path)), locale: Locale(identifier: language), calendar: calendar
        )
    }

    private static func reading(
        _ id: String, _ value: String, title: String = "", unit: String = "", daysAgo: Double = 0, trend: [Double] = []
    ) -> WatchReading {
        WatchReading(
            latest: .init(
                kindRaw: id, title: title, formattedValue: value, unit: unit, symbol: "heart",
                recordedAt: now.addingTimeInterval(-daysAgo * 86400)
            ),
            trend: trend.enumerated().map { .init(at: now.addingTimeInterval(Double($0 - trend.count) * 86400), value: $1) }
        )
    }

    private static let own = WidgetValueChoice.own("m1")

    private static func snapshot(
        latest: WatchReading? = nil, readings: [WatchReading]? = nil, personal: [WatchReading]? = nil, off: [String]? = nil,
        named: [WatchValueKind]? = nil
    ) -> WatchSnapshot {
        WatchSnapshot(
            doses: [], scheduledCount: 0, takenCount: 0, recentMoodScore: nil, signedIn: true, latestMeasurement: latest?.latest,
            generatedAt: now, extras: .init(readings: readings, personal: personal, kindsWithoutReading: named, disabledModules: off)
        )
    }

    private static let full = snapshot(
        latest: reading("weight", "72,4", title: "Gewicht", unit: "kg"),
        readings: [
            reading("bloodPressure", "128/82", title: "Blutdruck", unit: "mmHg", daysAgo: 1, trend: [130, 126, 128]),
            reading("weight", "72,4", title: "Gewicht", unit: "kg", trend: [73, 72.6, 72.4]),
            reading("glucose", "98", title: "Glukose", unit: "mg/dL")
        ],
        personal: [reading(own, "31", title: "Griffkraft", unit: "kg", trend: [29, 31]), reading(WidgetValueChoice.mood, "4")]
    )

    // MARK: What a choice shows

    @Test("Each choice shows its own reading, no choice the last one")
    func choices() {
        for id in ["bloodPressure", "weight", "glucose", Self.own, WidgetValueChoice.mood] {
            guard case let .reading(reading) = Self.full.value(for: id) else {
                Issue.record("\(id) is missing")
                continue
            }
            #expect(reading.id == id)
        }
        #expect(Self.full.value(for: nil) == Self.full.value(for: "weight"))
        #expect(Self.full.value(for: WidgetValueChoice.latest) == Self.full.value(for: nil))
    }

    @Test("A choice without data is missing, also one of a later version")
    func missing() {
        for id in ["pulse", WidgetValueChoice.own("gone"), "later"] {
            #expect(Self.full.value(for: id) == .missing, "\(id)")
        }
        #expect(WatchSnapshot.placeholder.value(for: nil) == .missing)
    }

    @Test("An older iPhone sends the last reading alone; it stands for its own kind only")
    func olderPhone() {
        var old = Self.snapshot(latest: Self.reading("weight", "72,4"))
        old.extras = nil
        #expect(old.value(for: "weight") == .reading(Self.reading("weight", "72,4")))
        #expect(old.value(for: "bloodPressure") == .missing)
    }

    @Test("The newer of two readings of one kind stands")
    func newerWins() {
        let snapshot = Self.snapshot(
            latest: Self.reading("weight", "71,9"), readings: [Self.reading("weight", "72,4", daysAgo: 1, trend: [73, 72.4])]
        )
        guard case let .reading(reading) = snapshot.value(for: "weight") else {
            Issue.record("the weight is missing")
            return
        }
        #expect(reading.latest.formattedValue == "71,9")
        #expect(reading.trend.count == 2)
    }

    @Test("A module that is switched off hides its values and leaves the list")
    func modulesOff() {
        var snapshot = Self.full
        snapshot.extras?.disabledModules = ["mood", "glucose"]
        #expect(snapshot.value(for: WidgetValueChoice.mood) == .switchedOff)
        #expect(snapshot.value(for: "glucose") == .switchedOff)
        #expect(snapshot.choosableValues.flatMap(\.items).map(\.id) == ["bloodPressure", "weight", Self.own])
    }

    @Test("The list has the phone's order and headings")
    func list() {
        let groups = Self.full.choosableValues
        #expect(groups.map(\.group) == [.body, .restAndMood, .own])
        #expect(groups.map { $0.items.map(\.id) } == [["bloodPressure", "weight", "glucose"], [WidgetValueChoice.mood], [Self.own]])
    }

    @Test("A value that is missing or switched off keeps the phone's name for it", arguments: WatchWidgetPictureTests.languages)
    func namesStay(language: String) throws {
        let words = try Self.words(language)
        func empty(_ choice: String, _ snapshot: WatchSnapshot) -> WidgetReadingEmpty {
            WatchValueGlance(snapshot: snapshot, choice: choice, now: Self.now, words: words).empty
        }
        let named = WatchValueKind(id: "sleep", title: "Schlaf", symbol: "bed.double")
        let missing = Self.snapshot(readings: [Self.reading("weight", "72,4", title: "Gewicht")], named: [named])
        #expect(missing.value(for: "sleep") == .missing)
        #expect(empty("sleep", missing).title == "Schlaf")
        #expect(empty("sleep", missing).symbol == "bed.double")
        #expect(missing.valueName(of: "sleep") == named, "the sheet of the watch app asks the same")

        // Switched off with a reading still at hand, and without one.
        for off in [
            Self.snapshot(readings: [Self.reading("sleep", "7h", title: "Schlaf")], off: ["sleep"]),
            Self.snapshot(off: ["sleep"], named: [named])
        ] {
            #expect(off.value(for: "sleep") == .switchedOff)
            #expect(empty("sleep", off).title == "Schlaf")
            #expect(empty("sleep", off).text == words.switchedOff)
        }
        // An older iPhone names none.
        #expect(empty("sleep", Self.full).title == words.measurement)
        #expect(Self.full.valueName(of: WidgetValueChoice.mood) == nil, "the mood has its name on the wrist")
    }

    // MARK: The wire

    @Test("The new field travels, and a snapshot without it reads as before")
    func wire() throws {
        let sent = WatchTransport.encode(snapshot: Self.full)
        #expect(WatchTransport.decodeSnapshot(sent)?.extras?.personal == Self.full.extras?.personal)

        let data = try #require(sent[WatchTransport.snapshotKey])
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var extras = try #require(object["extras"] as? [String: Any])
        extras["personal"] = nil
        object["extras"] = extras
        let old = try WatchTransport.decodeSnapshot([WatchTransport.snapshotKey: JSONSerialization.data(withJSONObject: object)])
        #expect(old?.extras?.personal == nil)
        #expect(old?.extras?.readings == Self.full.extras?.readings)
        let named = Self.snapshot(named: [.init(id: "sleep", title: "Schlaf", symbol: "bed.double")])
        #expect(WatchTransport.decodeSnapshot(WatchTransport.encode(snapshot: named))?.extras?.kindsWithoutReading?.count == 1)
        extras["personal"] = "not a list"
        object["extras"] = extras
        let broken = try WatchTransport.decodeSnapshot([WatchTransport.snapshotKey: JSONSerialization.data(withJSONObject: object)])
        #expect(broken?.extras?.readings == Self.full.extras?.readings, "a field that cannot be read costs only itself")
    }

    @Test("A metric measured rarely is not pushed out by newer ones, and the snapshot stays small")
    func rareKindTravels() {
        let trend = (0 ..< WatchReading.maxPoints).map { 70 + Double($0) / 7 }
        let many = (0 ..< 39).map { Self.reading("kind\($0)", "100,5", title: "Ein langer Name \($0)", unit: "mmHg", trend: trend) }
        let selected = WatchReading.selected(from: many + [Self.reading("waistCircumference", "84", daysAgo: 60, trend: trend)])
        #expect(selected.contains { $0.id == "waistCircumference" })
        let personal = (0 ..< 24).map { Self.reading(WidgetValueChoice.own("m\($0)"), "31", title: "Name \($0)", trend: trend) }
        let fitted = Self.snapshot(readings: selected, personal: personal).fitted()
        #expect(fitted.wireBytes <= WatchSnapshot.maxWireBytes)
        #expect(fitted.extras?.readings?.count == 40, "the lines go first, the readings stay")
        #expect(fitted.extras?.personal?.count == 24)
        #expect(fitted.extras?.readings?.first?.trend.isEmpty == false)
    }

    @Test("Only a changed value draws this widget again")
    func reloads() {
        var changed = Self.full
        changed.extras?.personal = [Self.reading(Self.own, "32")]
        #expect(WatchWidgetReload.kinds(from: Self.full, to: changed) == [WatchWidgetKind.latestMeasurement])
        #expect(WatchWidgetReload.kinds(from: Self.full, to: Self.full).isEmpty)
    }

    // MARK: The tap

    @Test("Blood pressure leads straight into its entry, what the wrist cannot record is shown")
    func links() throws {
        func url(_ choice: String?, _ tap: WidgetValueTap) throws -> URL {
            try #require(WatchRoute.value(choice, tap: tap).url)
        }
        for kind in WatchMeasurementKind.allCases {
            let link = try url(kind.rawValue, .log)
            #expect(WatchRoute(url: link) == .measure(kind))
            #expect(WatchDeepLinkTarget(url: link) == .measure)
        }
        // The widget from before the settings: the list of kinds.
        #expect(try url(nil, .log).absoluteString == "healthlog://measure")
        #expect(try WatchDeepLinkTarget(url: url(WidgetValueChoice.mood, .log)) == .mood)
        for id in [Self.own, "sleep", WidgetValueChoice.own("a_b-1")] {
            #expect(try WatchRoute(url: url(id, .log)) == .value(id))
        }
        #expect(try WatchRoute(url: url("weight", .view)) == .value("weight"))
        #expect(try WatchRoute(url: url(nil, .view)) == .value(WidgetValueChoice.latest))
        #expect(try WatchRoute(url: #require(URL(string: "healthlog://measure/weight"))) == .measure(.weight))
    }

    // MARK: The words

    @Test("Every language names a missing, a hidden and a switched-off value", arguments: WatchWidgetPictureTests.languages)
    func words(language: String) throws {
        let words = try Self.words(language)
        func glance(_ choice: String, _ snapshot: WatchSnapshot) -> WatchValueGlance {
            WatchValueGlance(snapshot: snapshot, choice: choice, now: Self.now, words: words)
        }
        let keys = [
            words.latestValue, words.measurement, words.mood, words.ownMetric, words.noValue, words.switchedOff
        ] + (1 ... 5).map(words.moodLevel) + ["weight", "glucose", "pulse"].compactMap(words.kindName)
        #expect(keys.allSatisfy { !$0.isEmpty && !$0.hasPrefix("widget.") })

        let pulse = glance("pulse", Self.full)
        #expect(pulse.content == nil)
        #expect(pulse.empty.title == words.kindName("pulse"))
        #expect(pulse.empty.text == words.noValue)

        let mood = glance(WidgetValueChoice.mood, Self.full)
        #expect(mood.content?.value == words.moodLevel(4))
        #expect(mood.content?.symbolIsValue == true)
        var off = Self.full
        off.extras?.disabledModules = ["mood"]
        #expect(glance(WidgetValueChoice.mood, off).content == nil)
        #expect(glance(WidgetValueChoice.mood, off).empty.text == words.switchedOff)

        let own = glance(Self.own, Self.full)
        #expect(own.content?.spoken.text(isHidden: true) == words.ownMetric, "the name is as private as the value")
        #expect(own.content?.spoken.text(isHidden: false).contains("Griffkraft") == true)
    }

    @Test("The setting decides on the line; the last reading has none unless it is asked for")
    func looks() {
        func trend(_ choice: String?, _ look: WidgetValueLook) -> Int {
            WatchValueGlance(snapshot: Self.full, choice: choice, look: look, now: Self.now).trend.count
        }
        #expect(trend(nil, .automatic) == 0)
        #expect(trend(nil, .withTrend) == 3)
        #expect(trend("bloodPressure", .automatic) == 3)
        #expect(trend("bloodPressure", .valueOnly) == 0)
        #expect(trend("glucose", .withTrend) == 0, "no days, no line")
    }

    // MARK: Pictures

    private static let rectangles = [CGSize(width: 152, height: 69.5), CGSize(width: 198, height: 81.5)]

    private static func picture(_ glance: WatchValueGlance, _ form: WidgetReadingForm, size: CGSize, hidden: Bool = false) -> CGImage? {
        let view = WatchValueBlock(glance: glance, form: form)
            .frame(width: form == .circular ? size.width : nil, height: form == .circular ? size.height : nil)
            .environment(\.colorScheme, .dark)
            .environment(\.redactionReasons, hidden ? .privacy : [])
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        renderer.proposedSize = ProposedViewSize(size)
        return renderer.cgImage
    }

    @Test("No state is taller than the smallest Watch", arguments: WatchWidgetPictureTests.languages)
    func rectanglesFit(language: String) throws {
        let words = try Self.words(language)
        var off = Self.full
        off.extras?.disabledModules = ["mood"]
        let choices: [(String?, WatchSnapshot)] = [
            (nil, Self.full), ("bloodPressure", Self.full), (Self.own, Self.full), (WidgetValueChoice.mood, Self.full),
            ("pulse", Self.full), (WidgetValueChoice.own("gone"), Self.full), (WidgetValueChoice.mood, off), (nil, .placeholder)
        ]
        for (choice, snapshot) in choices {
            for size in Self.rectangles {
                let glance = WatchValueGlance(snapshot: snapshot, choice: choice, look: .withTrend, now: Self.now, words: words)
                let height = try CGFloat(#require(Self.picture(glance, .rectangular, size: size)).height) / 2
                #expect(height <= size.height.rounded(.up), "\(language) \(choice ?? "latest") \(size.width): \(height)")
            }
        }
    }

    @Test("A hidden own metric looks the same whatever its name, value and days are")
    func hiddenPicturesAreEqual() throws {
        func data(_ name: String, _ value: String, _ trend: [Double], unit: String = "kg", hidden: Bool) throws -> Data {
            let snapshot = Self.snapshot(personal: [Self.reading(Self.own, value, title: name, unit: unit, trend: trend)])
            let glance = WatchValueGlance(snapshot: snapshot, choice: Self.own, now: Self.now)
            let image = try #require(Self.picture(glance, .rectangular, size: Self.rectangles[0], hidden: hidden))
            return try #require(image.dataProvider?.data as Data?)
        }
        #expect(try data("Griffkraft", "31", [1, 2, 3], hidden: true) == data("kraftGriff", "13", [3, 1, 2], hidden: true))
        #expect(try data("Griffkraft", "31", [1, 2, 3], hidden: false) != data("Griffkraft", "31", [3, 1, 2], hidden: false))
        // The unit is the person's own word too.
        let cups = try data("x", "3", [1, 2], unit: "Tassen", hidden: true)
        #expect(try cups == data("x", "3", [1, 2], unit: "nessaT", hidden: true))
        #expect(try data("x", "3", [1, 2], unit: "Tassen", hidden: false) != data("x", "3", [1, 2], unit: "nessaT", hidden: false))
    }

    @Test("The circle shows an old value differently from today's", arguments: ["weight", "bloodPressure", WidgetValueChoice.mood])
    func circleNamesTheDay(choice: String) throws {
        func data(daysAgo: Double) throws -> Data {
            let reading = Self.reading(
                choice, choice == "bloodPressure" ? "128/82" : "4", title: "Titel", unit: "kg", daysAgo: daysAgo
            )
            let glance = WatchValueGlance(snapshot: Self.snapshot(readings: [reading]), choice: choice, now: Self.now)
            #expect((glance.content?.circleDay == nil) == (daysAgo == 0))
            let image = try #require(Self.picture(glance, .circular, size: WatchWidgetPictureTests.circles[0]))
            return try #require(image.dataProvider?.data as Data?)
        }
        let today = try data(daysAgo: 0)
        for daysAgo in [1.0, 30, 400] {
            #expect(try data(daysAgo: daysAgo) != today, "\(choice) of \(daysAgo) days ago reads as today's")
        }
    }

    private struct State {
        let name: String
        let snapshot: WatchSnapshot?
        let choice: String?
        var look = WidgetValueLook.automatic
    }

    /// Every situation of the widget, for the contact sheets.
    private static func states(_ words: WatchWidgetWords, _ form: WidgetReadingForm) -> [(String, AnyView)] {
        var off = full
        off.extras?.disabledModules = ["mood"]
        let long = snapshot(
            readings: [
                reading(
                    "bloodPressure", "17,1/10,9", title: words.bloodPressure, unit: "kPa", daysAgo: 1, trend: [17, 16.4, 17.1]
                ),
                reading("weight", "72,4", title: words.kindName("weight") ?? "", unit: "kg", daysAgo: 400, trend: [73, 72.6, 72.4]),
                reading("sleep", "7h 42min", title: "Sleep", trend: [430, 390, 462])
            ],
            personal: [reading(own, "12.345,5", title: "Griffkraft linke Hand morgens", unit: "kg", trend: [29, 33, 31])]
        )
        let old = snapshot(
            readings: [
                reading("bloodPressure", "128/82", title: words.bloodPressure, unit: "mmHg", daysAgo: 35),
                reading("glucose", "98", title: words.kindName("glucose") ?? "", unit: "mg/dL", daysAgo: 1)
            ],
            personal: [reading(WidgetValueChoice.mood, "4", daysAgo: 21)]
        )
        let states = [
            State(name: "last reading", snapshot: full, choice: nil),
            State(name: "last, trend", snapshot: full, choice: nil, look: .withTrend),
            State(name: "pressure", snapshot: full, choice: "bloodPressure"),
            State(name: "value only", snapshot: full, choice: "bloodPressure", look: .valueOnly),
            State(name: "long pressure", snapshot: long, choice: "bloodPressure"),
            State(name: "old weight", snapshot: long, choice: "weight"),
            State(name: "sleep", snapshot: long, choice: "sleep"),
            State(name: "mood", snapshot: full, choice: WidgetValueChoice.mood),
            State(name: "old pressure", snapshot: old, choice: "bloodPressure"),
            State(name: "old mood", snapshot: old, choice: WidgetValueChoice.mood),
            State(name: "yesterday", snapshot: old, choice: "glucose"),
            State(name: "own", snapshot: full, choice: own),
            State(name: "own, long", snapshot: long, choice: own),
            State(name: "missing", snapshot: full, choice: "pulse"),
            State(name: "own, gone", snapshot: full, choice: WidgetValueChoice.own("gone")),
            State(name: "module off", snapshot: off, choice: WidgetValueChoice.mood),
            State(name: "nothing yet", snapshot: nil, choice: nil)
        ]
        return states.map { state in
            let glance = WatchValueGlance(
                snapshot: state.snapshot, choice: state.choice, look: state.look, now: now, words: words
            )
            return (state.name, AnyView(WatchValueBlock(glance: glance, form: form)))
        }
    }

    @Test("Writes the contact sheets when HL_WIDGET_SHOTS names a folder", arguments: WatchWidgetPictureTests.languages)
    func contactSheets(language: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["HL_WIDGET_SHOTS"], !folder.isEmpty else { return }
        let directory = URL(fileURLWithPath: folder, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let words = try Self.words(language)
        typealias Pictures = WatchWidgetPictureTests
        for (form, sizes, name) in [
            (WidgetReadingForm.rectangular, Pictures.rectangles, "rectangular"), (.inline, Pictures.lines, "inline"),
            (.circular, Pictures.circles, "circular")
        ] {
            try Pictures.write(Self.states(words, form), sizes: sizes, to: directory, name: "my-value-\(name)-\(language)")
        }
    }
}
