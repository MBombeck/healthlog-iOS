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
    private static let rectangles = [
        CGSize(width: 152, height: 69.5), CGSize(width: 176, height: 72.5),
        CGSize(width: 194, height: 80.5), CGSize(width: 198, height: 81.5)
    ]
    private static let circles = [CGSize(width: 42, height: 42), CGSize(width: 50, height: 50)]
    private static let lines = [CGSize(width: 150, height: 22), CGSize(width: 190, height: 24)]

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
    private static func doses(_ words: WatchWidgetWords, _ size: WatchDoseBlock.Size) -> [(String, AnyView)] {
        WatchDoseCase.all.map { ($0.name, AnyView(WatchDoseBlock(frame: $0.frame, size: size, words: words))) }
    }

    private static func block(_ content: WidgetDoseContent, _ form: WidgetDoseBlock.Form) -> AnyView {
        AnyView(WidgetDoseBlock(content: content, form: form, surface: .watchNextDose))
    }

    private static func block(_ content: WidgetReadingContent?, _ form: WidgetReadingForm, _ words: WatchWidgetWords) -> AnyView {
        AnyView(WidgetReadingBlock(content: content, emptyText: words.noMeasurements, form: form, surface: .watchLatestMeasurement))
    }

    private static func rectangularBlocks(_ words: WatchWidgetWords) -> [(String, AnyView)] {
        doses(words, .rectangular)
            + readings(words).map { ("reading \($0.0)", block($0.1, .rectangular, words)) }
    }

    private static func inlineBlocks(_ words: WatchWidgetWords) -> [(String, AnyView)] {
        doses(words, .inline)
            + readings(words).map { ("reading \($0.0)", block($0.1, .inline, words)) }
    }

    private static func circularBlocks(_ words: WatchWidgetWords) -> [(String, AnyView)] {
        doses(words, .circular) + scores(words)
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
        #expect(words.nothingDue != english.nothingDue)
        #expect(words.bloodPressure != english.bloodPressure)
    }

    @Test("Every case looks different from a finished day, in every size", arguments: WatchDoseCase.all.filter { !$0.isDone })
    func nothingLooksDone(item: WatchDoseCase) throws {
        let words = try Self.words("de")
        func picture(_ frame: WatchDoseFrame, _ size: WatchDoseBlock.Size) throws -> Data {
            let block = WatchDoseBlock(frame: frame, size: size, words: words).frame(width: 152, height: 69.5)
            return try #require(ImageRenderer(content: Self.dressed(block, look: .tinted)).cgImage?.dataProvider?.data as Data?)
        }
        for size in WatchDoseBlock.Size.allCases {
            let mine = try picture(item.frame, size)
            for done in WatchDoseCase.all where done.isDone {
                #expect(try mine != picture(done.frame, size), "\(size) against \(done.name)")
            }
        }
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
        try Self.write(Self.inlineBlocks(words), sizes: Self.lines, to: directory, name: "inline-\(language)")
        if ["de", "ru", "en"].contains(language) {
            try Self.write(Self.circularBlocks(words), sizes: Self.circles, to: directory, name: "circular-\(language)")
        }
    }

    /// One sheet: a row per state, a column per look and size.
    private static func write(_ blocks: [(String, AnyView)], sizes: [CGSize], to directory: URL, name: String) throws {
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
