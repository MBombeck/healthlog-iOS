import Foundation
import SwiftUI
import Testing
import WidgetKit

/// The Watch widgets as pictures (#367): every language, size and look of
/// the shared blocks, drawn the way the complications fill them.
///
/// The measured checks always run. With `TEST_RUNNER_HL_WIDGET_SHOTS` set to a
/// folder outside the repository the contact sheets are written there too.
/// Corner text along the bezel is drawn by the face alone, so corner needs a
/// look in the Watch simulator.
@Suite("Watch widgets: picture matrix (#367)")
@MainActor
struct WatchWidgetPictureTests {
    private final class BundleToken {}

    nonisolated static let languages = ["de", "ru", "en", "nl", "es", "ko", "zh-Hans"]

    /// Rectangle sizes in points, smallest to largest Watch.
    static let rectangles = [
        CGSize(width: 152, height: 69.5), CGSize(width: 176, height: 72.5),
        CGSize(width: 194, height: 80.5), CGSize(width: 198, height: 81.5)
    ]
    static let circles = [CGSize(width: 42, height: 42), CGSize(width: 50, height: 50)]
    /// The upright part of a corner, beside the bezel's line.
    private static let corners = [CGSize(width: 40, height: 28), CGSize(width: 48, height: 32)]
    static let lines = [CGSize(width: 150, height: 22), CGSize(width: 190, height: 24)]

    private enum Look: String, CaseIterable {
        case color, tinted, dimmed, hidden
    }

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin") ?? .current
        return calendar
    }()

    /// 23 December 2026, 14:00 in Berlin.
    private static let now = Date(timeIntervalSince1970: 1_798_030_800)

    private static func words(_ language: String) throws -> WatchWidgetWords {
        let path = try #require(
            Bundle(for: BundleToken.self).path(forResource: language, ofType: "lproj"), "\(language) is not in the test bundle"
        )
        // English with the 12-hour clock, the longest time there is.
        let region = language == "en" ? "en_US" : language
        return try WatchWidgetWords(
            bundle: #require(Bundle(path: path)), locale: Locale(identifier: region), calendar: calendar
        )
    }

    // MARK: The states

    private static func readings(_ words: WatchWidgetWords) -> [(String, WidgetReadingContent?)] {
        func reading(_ value: String, _ unit: String, _ kind: String, _ title: String, daysAgo: Double) -> WidgetReadingContent? {
            WatchWidgetContent.reading(
                .init(
                    kindRaw: kind, title: title, formattedValue: value, unit: unit,
                    symbol: WatchMeasurementKind(rawValue: kind)?.symbol ?? "",
                    recordedAt: now.addingTimeInterval(-daysAgo * 86400)
                ),
                now: now, words: words
            )
        }
        return [
            ("normal", reading("128/82", "mmHg", "bloodPressure", words.bloodPressure, daysAgo: 0)),
            ("long", reading("17,1/10,9", "kPa", "bloodPressure", words.bloodPressure, daysAgo: 1)),
            ("old", reading("72,4", "kg", "weight", "Gewicht", daysAgo: 400)),
            ("empty", nil)
        ]
    }

    private static func scores(_ words: WatchWidgetWords) -> [(String, AnyView)] {
        func ring(_ glance: WatchSnapshot.HealthScoreGlance?) -> AnyView {
            AnyView(WidgetSmallRing(content: WatchWidgetContent.score(glance, now: now, words: words), surface: .watchHealthScore))
        }
        return [
            ("good", ring(.init(score: 100, band: "green", asOf: now))),
            ("fair", ring(.init(score: 58, band: "yellow", asOf: now))),
            ("low", ring(.init(score: 28, band: "red", asOf: now))),
            ("this week", ring(.init(score: 100, band: "green", asOf: now.addingTimeInterval(-2 * 86400)))),
            ("last month", ring(.init(score: 82, band: "green", asOf: now.addingTimeInterval(-30 * 86400)))),
            ("no score", ring(nil))
        ]
    }

    /// The dose complication in every situation it knows (``WatchDoseCase``).
    private static func doses(_ words: WatchWidgetWords, _ size: WatchDoseSize) -> [(String, AnyView)] {
        WatchDoseCase.all.map { ($0.name, AnyView(WatchDoseBlock(frame: $0.frame, size: size, words: words))) } + settings(words, size)
    }

    /// The same widget as the person can set it (#368), with its button.
    private static func settings(_ words: WatchWidgetWords, _ size: WatchDoseSize) -> [(String, AnyView)] {
        let named = Dictionary(uniqueKeysWithValues: WatchDoseCase.all.map { ($0.name, $0.frame) })
        func block(_ name: String, _ setting: WatchDoseSetting = .init(), button: Bool = false) -> AnyView {
            guard let frame = named[name] else { return AnyView(Text(verbatim: "no case \(name)")) }
            return AnyView(WatchDoseBlock(frame: frame, size: size, setting: setting, words: words) {
                if button { WidgetTakeGlyph(isArmed: setting.isArmed, surface: .watchNextDose) }
            })
        }
        return [
            ("with button", block("dose", button: true)),
            ("long, with button", block("long name", button: true)),
            ("first tap", block("dose", .init(isArmed: true), button: true)),
            ("taken today", block("dose", .init(show: .taken))),
            ("taken today, done", block("all done", .init(show: .taken))),
            ("one, taken", block("all done", .init(medication: "Lisinopril"))),
            ("one, gone", block("dose", .init(replacement: .medicationGone))),
            ("switched off", block("dose", .init(replacement: .moduleOff)))
        ]
    }

    private static func block(_ content: WidgetDoseContent, _ form: WidgetDoseForm) -> AnyView {
        AnyView(WidgetDoseBlock(content: content, form: form, surface: .watchNextDose))
    }

    private static func block(_ content: WidgetReadingContent?, _ form: WidgetReadingForm, _ words: WatchWidgetWords) -> AnyView {
        AnyView(WidgetReadingBlock(content: content, emptyText: words.noMeasurements, form: form, surface: .watchLatestMeasurement))
    }

    // MARK: "My rings" and "My overview" (#370)

    /// One day's data, the texts of the iPhone in the language of `words`.
    private static func day(_ words: WatchWidgetWords, daysAgo: Double = 0) -> WatchSnapshot {
        func ring(_ kind: WidgetRingKind, _ value: String, _ fraction: Double, _ band: String?) -> WatchRing {
            WatchRingsFixture.ring(kind, value, band: band, name: words.ringName(kind), fraction: fraction)
        }
        let latest = WatchSnapshot.LatestMeasurement(
            kindRaw: "bloodPressure", title: words.bloodPressure, formattedValue: "128/82", unit: "mmHg",
            symbol: "heart.text.square", recordedAt: now.addingTimeInterval(-3600)
        )
        let weight = WatchSnapshot.LatestMeasurement(
            kindRaw: "weight", title: words.kindName(.weight), formattedValue: "172,4", unit: "lb", symbol: "scalemass",
            recordedAt: now.addingTimeInterval(-3 * 86400)
        )
        return WatchRingsFixture.snapshot(
            latest: latest,
            rings: [
                ring(.health, "82", 0.82, "green"), ring(.sleep, "74", 0.74, "yellow"), ring(.readiness, "100", 1, "green"),
                ring(.recovery, "31", 0.31, "red"), ring(.medications, "1/2", 0.5, "yellow")
            ],
            readings: [WatchReading(latest: latest, trend: []), WatchReading(latest: weight, trend: [])],
            mood: 5, at: now.addingTimeInterval(-daysAgo * 86400)
        )
    }

    private static func ringBlock(
        _ kinds: [WidgetRingKind], look: WidgetRingLook = .sideBySide, _ snapshot: WatchSnapshot,
        _ size: WatchRingsBlock.Size, _ words: WatchWidgetWords, at date: Date = now
    ) -> AnyView {
        AnyView(WatchRingsBlock(
            kinds: kinds, look: look, snapshot: snapshot, frame: WatchRingsFixture.frame(snapshot, at: date), size: size, words: words
        ))
    }

    private static func rings(_ words: WatchWidgetWords, _ size: WatchRingsBlock.Size) -> [(String, AnyView)] {
        let day = day(words)
        let tomorrow = now.addingTimeInterval(86400)
        guard size == .rectangular else {
            return [
                ("ring sleep", ringBlock([.sleep], day, size, words)),
                ("ring 100", ringBlock([.readiness], day, size, words)),
                ("ring doses", ringBlock([.medications], day, size, words)),
                ("ring of Wednesday", ringBlock([.sleep], day, size, words, at: tomorrow)),
                ("ring no value", ringBlock([.cycle], day, size, words))
            ] + ringDoses(words, size)
        }
        return [
            ("three", ringBlock([.health, .sleep, .readiness], day, size, words)),
            ("three, low", ringBlock([.recovery, .medications, .health], day, size, words)),
            ("two", ringBlock([.health, .sleep], day, size, words)),
            ("two nested", ringBlock([.health, .recovery], look: .nested, day, size, words)),
            ("one", ringBlock([.sleep], day, size, words)),
            ("three of Wednesday", ringBlock([.health, .sleep, .readiness], day, size, words, at: tomorrow)),
            ("nested of Wednesday", ringBlock([.health, .sleep], look: .nested, day, size, words, at: tomorrow)),
            ("one of Wednesday", ringBlock([.recovery], day, size, words, at: tomorrow)),
            ("one missing", ringBlock([.health, .cycle, .sleep], day, size, words)),
            ("nothing received", ringBlock([.health], .placeholder, size, words))
        ] + ringDoses(words, size)
    }

    /// The ring of the medications in every situation of the doses, with a
    /// server that counts the same and calls the day good.
    private static func ringDoses(_ words: WatchWidgetWords, _ size: WatchRingsBlock.Size) -> [(String, AnyView)] {
        WatchDoseCase.all.flatMap { item in
            let alone = ("ring: \(item.name)", doseRing(item, [.medications], size, words))
            guard size == .rectangular else { return [alone] }
            return [alone, ("two: \(item.name)", doseRing(item, [.medications, .sleep], size, words))]
        }
    }

    private static func doseRing(
        _ item: WatchDoseCase, _ kinds: [WidgetRingKind], look: WidgetRingLook = .sideBySide,
        _ size: WatchRingsBlock.Size, _ words: WatchWidgetWords
    ) -> AnyView {
        AnyView(WatchRingsBlock(kinds: kinds, look: look, snapshot: agreeing(item, words), frame: item.frame, size: size, words: words))
    }

    private static func agreeing(_ item: WatchDoseCase, _ words: WatchWidgetWords) -> WatchSnapshot {
        var snapshot = day(words)
        snapshot.extras?.rings?.removeAll { $0.id == WidgetRingKind.medications.rawValue }
        snapshot.extras?.rings?.append(
            WatchRingsFixture.ring(.medications, item.count, name: words.ringName(.medications), fraction: 1)
        )
        return snapshot
    }

    private static func overviews(_ words: WatchWidgetWords) -> [(String, AnyView)] {
        func overview(_ ids: [String?], _ snapshot: WatchSnapshot, _ frame: WatchDoseFrame? = nil) -> AnyView {
            var content = WatchOverviewContent.make(
                ids: WatchOverviewPlan.slots(chosen: ids, snapshot: snapshot), snapshot: snapshot,
                frame: frame ?? WatchRingsFixture.frame(snapshot), words: words
            )
            for index in content.slots.indices {
                content.slots[index].link = nil
            }
            return AnyView(WatchOverviewBlock(content: content))
        }
        let day = day(words)
        var old = day
        old.latestMeasurement = .init(
            kindRaw: "bloodPressure", title: words.bloodPressure, formattedValue: "128/82", unit: "mmHg",
            symbol: "heart.text.square", recordedAt: now.addingTimeInterval(-86400)
        )
        return [
            ("default", overview([], day)),
            ("rings", overview(["SLEEP_SCORE", "READINESS", "RECOVERY_SCORE"], day)),
            ("reading, mood, log", overview(["reading:weight", "mood", "log:bloodPressure"], day)),
            ("two", overview(["dose", "latest", "none"], day)),
            ("one", overview(["HEALTH_SCORE", "none", "none"], day)),
            ("old readings", overview(["reading:weight", "latest", "HEALTH_SCORE"], old)),
            ("medications as a ring", overview(["MED_COMPLIANCE", "READINESS", "none"], day)),
            ("missing", overview(["reading:glucose", "CYCLE", "log"], day)),
            ("nothing received", overview([], .placeholder))
        ] + WatchDoseCase.all.dropFirst().map { ($0.name, overview([], day, $0.frame)) }
    }

    private static func rectangularBlocks(_ words: WatchWidgetWords) -> [(String, AnyView)] {
        doses(words, .rectangular)
            + readings(words).map { ("reading \($0.0)", block($0.1, .rectangular, words)) }
    }

    private static func inlineBlocks(_ words: WatchWidgetWords) -> [(String, AnyView)] {
        doses(words, .inline) + rings(words, .inline)
            + readings(words).map { ("reading \($0.0)", block($0.1, .inline, words)) }
    }

    private static func circularBlocks(_ words: WatchWidgetWords) -> [(String, AnyView)] {
        doses(words, .circular) + scores(words) + rings(words, .circular)
            + readings(words).map { ("reading \($0.0)", block($0.1, .circular, words)) }
    }

    private static func dressed(_ view: some View, look: Look) -> some View {
        view
            .environment(\.colorScheme, .dark)
            .environment(\.widgetRenderingMode, look == .tinted ? .accented : .fullColor)
            .environment(\.isLuminanceReduced, look == .dimmed)
            .environment(\.redactionReasons, look == .hidden ? .privacy : [])
    }

    private static func height(_ view: some View, in size: CGSize) throws -> CGFloat {
        let renderer = ImageRenderer(content: dressed(view, look: .color))
        renderer.scale = 2
        renderer.proposedSize = ProposedViewSize(size)
        return try CGFloat(#require(renderer.cgImage).height) / 2
    }

    // MARK: Checks

    @Test("No rectangle is taller than its Watch", arguments: languages)
    func rectanglesFit(language: String) throws {
        let words = try Self.words(language)
        for (name, view) in Self.rectangularBlocks(words) {
            for size in Self.rectangles {
                let height = try Self.height(view, in: size)
                #expect(height <= size.height.rounded(.up), "\(language) \(name) \(size.width): \(height)")
            }
        }
    }

    @Test("Large text still fits the rectangle, with fewer lines", arguments: ["de", "ru"])
    func largeTextFits(language: String) throws {
        let words = try Self.words(language)
        for (name, view) in Self.rectangularBlocks(words) {
            for size in Self.rectangles {
                let height = try Self.height(view.dynamicTypeSize(.xxLarge), in: size)
                #expect(height <= size.height.rounded(.up), "\(language) \(name) \(size.width): \(height)")
            }
        }
    }

    @Test("Every language has its own words", arguments: languages)
    func wordsAreTranslated(language: String) throws {
        let words = try Self.words(language)
        let english = try Self.words("en")
        #expect(words.taken(2, of: 3).contains("2") && words.taken(2, of: 3).contains("3"))
        guard language != "en" else { return }
        #expect(words.taken(2, of: 3) != english.taken(2, of: 3))
        #expect(words.allDone != english.allDone)
        #expect(words.nothingDue != english.nothingDue && words.tapAgain != english.tapAgain)
        #expect(words.medicationGone != english.medicationGone && words.medicationsOff != english.medicationsOff)
        #expect(words.medications(3).contains("3") && words.medications(3) != english.medications(3))
        #expect(words.bloodPressure != english.bloodPressure)
    }

    @Test("Every case looks different from a finished day, in every size", arguments: WatchDoseCase.all.filter { !$0.isDone })
    func nothingLooksDone(item: WatchDoseCase) throws {
        let words = try Self.words("de")
        func picture(_ frame: WatchDoseFrame, _ size: WatchDoseSize) throws -> Data {
            let block = WatchDoseBlock(frame: frame, size: size, words: words).frame(width: 152, height: 69.5)
            return try #require(ImageRenderer(content: Self.dressed(block, look: .tinted)).cgImage?.dataProvider?.data as Data?)
        }
        for size in WatchDoseSize.allCases {
            let mine = try picture(item.frame, size)
            for done in WatchDoseCase.all where done.isDone {
                #expect(try mine != picture(done.frame, size), "\(size) against \(done.name)")
            }
        }
    }

    /// The last line goes first in a low box, and with it went the age of an
    /// old state: the dose then looked open.
    @Test("How old a state is stands in the rectangle at any height", arguments: [69.5, 44])
    func oldStateInALowBox(height: CGFloat) throws {
        let words = try Self.words("de")
        func picture(_ hour: Double) throws -> Data {
            let snapshot = WatchDoseCase.snapshot([WatchDoseCase.dose("Lisinopril", 8)], at: 8, dosesAsOf: hour)
            let frame = snapshot.doseFrame(at: WatchDoseCase.at(8.1), calendar: WatchDoseCase.calendar, tracker: .init())
            #expect(frame.remembered != nil)
            let block = WatchDoseBlock(frame: frame, size: .rectangular, words: words).frame(width: 152, height: height)
            return try #require(ImageRenderer(content: Self.dressed(block, look: .color)).cgImage?.dataProvider?.data as Data?)
        }
        #expect(try picture(3) != picture(5))
        #expect(try picture(5) == picture(5))
    }

    @Test("The gallery shows the example only while there is nothing to show")
    func galleryExample() {
        let sample: (Int?) -> Int?? = { $0 == nil ? .some(7) : nil }
        #expect(WatchWidgetSample.shown(Int?.none, isPreview: true, sample: sample) == 7)
        #expect(WatchWidgetSample.shown(Int?.some(3), isPreview: true, sample: sample) == 3)
        #expect(WatchWidgetSample.shown(Int?.none, isPreview: false, sample: sample) == nil)
        let example = WatchWidgetSample.snapshot(now: Self.now)
        #expect(!example.isCleared)
        #expect(example.nextOpenDose(now: Self.now) != nil && example.healthScore != nil && example.latestMeasurement != nil)
    }

    @Test("A hidden block looks the same whatever it hides")
    func hiddenBlocksAreEqual() throws {
        func picture(_ view: some View, _ look: Look) throws -> Data {
            let renderer = ImageRenderer(content: Self.dressed(view.frame(width: 176, height: 72.5), look: look))
            return try #require(renderer.cgImage?.dataProvider?.data as Data?)
        }
        func score(_ value: Int, _ band: String) -> WidgetSmallRing {
            WidgetSmallRing(content: WatchWidgetContent.score(.init(score: value, band: band), now: Self.now), surface: .watchHealthScore)
        }
        func dose(_ name: String) -> AnyView {
            Self.block(.open(title: "x", symbol: "pills.fill", time: "20:00", name: name), .rectangular)
        }
        #expect(try picture(score(82, "green"), .hidden) == picture(score(28, "red"), .hidden))
        #expect(try picture(score(82, "green"), .color) != picture(score(28, "red"), .color))
        let day = Self.day(WatchWidgetWords())
        for kinds in [[WidgetRingKind.health, .sleep], [.sleep]] {
            var low = day
            low.healthScore = .init(score: 28, band: "red", asOf: Self.now)
            low.extras?.rings = [WatchRingsFixture.ring(.sleep, "31", band: "red", name: day.extras?.rings?[1].shortName, fraction: 0.31)]
            #expect(try picture(Self.ringBlock(kinds, day, .rectangular, .init()), .hidden)
                == picture(Self.ringBlock(kinds, low, .rectangular, .init()), .hidden))
        }
        #expect(try picture(dose("Lisinopril"), .hidden) == picture(dose("limaRpri"), .hidden))
        #expect(try picture(dose("Lisinopril"), .color) != picture(dose("limaRpri"), .color))
    }

    // MARK: Contact sheets

    @Test("Writes the contact sheets when HL_WIDGET_SHOTS names a folder", arguments: languages)
    func contactSheets(language: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["HL_WIDGET_SHOTS"], !folder.isEmpty else { return }
        let directory = URL(fileURLWithPath: folder, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let words = try Self.words(language)
        try Self.write(Self.rectangularBlocks(words), sizes: Self.rectangles, to: directory, name: "rectangular-\(language)")
        try Self.write(Self.rings(words, .rectangular), sizes: Self.rectangles, to: directory, name: "rings-\(language)")
        try Self.write(Self.overviews(words), sizes: Self.rectangles, to: directory, name: "overview-\(language)")
        try Self.write(Self.inlineBlocks(words), sizes: Self.lines, to: directory, name: "inline-\(language)")
        if ["de", "ru", "en"].contains(language) {
            try Self.write(Self.circularBlocks(words), sizes: Self.circles, to: directory, name: "circular-\(language)")
            // The part inside the corner; the face alone bends the bezel's line.
            try Self.write(Self.rings(words, .corner), sizes: Self.corners, to: directory, name: "corner-\(language)")
        }
    }

    /// One sheet: a row per state, a column per look and size.
    static func write(_ blocks: [(String, AnyView)], sizes: [CGSize], to directory: URL, name: String) throws {
        let sheet = Grid(alignment: .leading, horizontalSpacing: 6, verticalSpacing: 6) {
            ForEach(blocks.indices, id: \.self) { row in
                GridRow {
                    Text(verbatim: blocks[row].0).font(.caption2).frame(width: 90, alignment: .leading)
                    ForEach(Look.allCases, id: \.self) { look in
                        ForEach(sizes.indices, id: \.self) { index in
                            dressed(blocks[row].1, look: look)
                                .frame(width: sizes[index].width, height: sizes[index].height)
                                .border(LAColor.textSecondary, width: 0.5)
                        }
                    }
                }
            }
        }
        .padding(8)
        .background(LAColor.surface)
        .foregroundStyle(LAColor.text)
        let renderer = ImageRenderer(content: sheet)
        renderer.scale = 2
        let data = try #require(renderer.uiImage?.pngData())
        try data.write(to: directory.appendingPathComponent("\(name).png"))
    }
}

// MARK: - What the rings and the slots must not be mistaken for (#370)

extension WatchWidgetPictureTests {
    /// The same for the ring of the medications, in colour and without it. The
    /// server calls the day good each time (#370).
    @Test("The ring of the medications looks different from a finished day too", arguments: WatchDoseCase.all.filter { !$0.isDone })
    func noRingLooksDone(item: WatchDoseCase) throws {
        let words = try Self.words("de")
        func picture(_ view: some View, _ look: Look) throws -> Data {
            let framed = view.frame(width: 152, height: 69.5)
            return try #require(ImageRenderer(content: Self.dressed(framed, look: look)).cgImage?.dataProvider?.data as Data?)
        }
        func cell(_ item: WatchDoseCase, _ id: String) throws -> WatchOverviewCell {
            let content = WatchOverviewContent.make(ids: [id], snapshot: Self.agreeing(item, words), frame: item.frame, words: words)
            return try WatchOverviewCell(slot: #require(content.slots.first))
        }
        for look in [Look.color, .tinted] {
            for done in WatchDoseCase.all where done.isDone {
                for size in WatchRingsBlock.Size.allCases {
                    for kinds in [[WidgetRingKind.medications], [.medications, .sleep]] {
                        let mine = try picture(Self.doseRing(item, kinds, size, words), look)
                        #expect(try mine != picture(Self.doseRing(done, kinds, size, words), look), "\(size) \(look) against \(done.name)")
                    }
                }
                let nested = try picture(Self.doseRing(item, [.medications, .sleep], look: .nested, .rectangular, words), look)
                #expect(try nested != picture(Self.doseRing(done, [.medications, .sleep], look: .nested, .rectangular, words), look))
                for id in ["dose", "MED_COMPLIANCE"] {
                    #expect(try picture(cell(item, id), look) != picture(cell(done, id), look), "\(id) \(look) against \(done.name)")
                }
            }
        }
    }

    @Test("Without colours every ring still says which one it is, and how it stands")
    func ringsStayApart() throws {
        let words = try Self.words("de")
        func picture(_ kind: WidgetRingKind, _ band: String?, _ size: WatchRingsBlock.Size) throws -> Data {
            var day = Self.day(words)
            day.healthScore = .init(score: 74, band: band, asOf: Self.now)
            day.extras?.rings = [WatchRingsFixture.ring(kind, "74", band: band, name: "x", fraction: 0.74)]
            let view = Self.ringBlock([kind], day, size, words).frame(width: 50, height: 50)
            return try #require(ImageRenderer(content: Self.dressed(view, look: .tinted)).cgImage?.dataProvider?.data as Data?)
        }
        for size in [WatchRingsBlock.Size.circular, .corner] {
            let kinds = [WidgetRingKind.health, .sleep, .readiness, .recovery, .cycle]
            #expect(try Set(kinds.map { try picture($0, "green", size) }).count == kinds.count, "\(size)")
            #expect(try Set(["green", "yellow", "red", nil].map { try picture(.sleep, $0, size) }).count == 4, "\(size)")
        }
    }

    @Test("An old reading does not look like one of today, in the circle", arguments: ["bloodPressure", "weight"])
    func oldReadingLooksOld(kind: String) throws {
        let words = try Self.words("de")
        func picture(_ daysAgo: Double) throws -> Data {
            let reading = WatchRingsFixture.reading(kind, kind == "weight" ? "72,4" : "128/82", daysAgo: daysAgo)
            let block = Self.block(WatchWidgetContent.reading(reading, now: Self.now, words: words), .circular, words)
            return try #require(ImageRenderer(content: Self.dressed(block.frame(width: 42, height: 42), look: .color))
                .cgImage?.dataProvider?.data as Data?)
        }
        #expect(try Set([0, 1, 2, 30].map(picture)).count == 4)
    }
}
