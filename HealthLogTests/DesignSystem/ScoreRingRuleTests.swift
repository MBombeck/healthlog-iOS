import Foundation
@testable import HealthLog
import SwiftUI
import Testing

/// **The rule of the score rings, on the web and in the app.**
///
/// A ring's colour always means the band: good, fair, low, in the calm scale
/// tuned for red-green colour blindness. A score without a band is neutral,
/// a score that is not about today an empty ring. No band word is painted
/// under or beside a ring: colour and number say it, and the word is spoken
/// in the ring's label. Which score a ring belongs to is said by its symbol
/// and its name, never by a colour of its own.
///
/// The first half pins the scale (the web's token values, their contrast,
/// the spoken words). The second half reads the sources: every score ring
/// goes through the one building block, nothing hands a ring a colour and
/// nothing paints a band word at one.
///
/// The table the values are held to is versioned in the server repository:
/// `docs/contributing/ui-standards.md`, section "Score rings; colour is the
/// band" (dark and light hex per token). Where the two differ, that table
/// is right.
@Suite("Score rings: colour means the band, one building block")
struct ScoreRingRuleTests {
    // MARK: - The scale

    /// The server's table, `docs/contributing/ui-standards.md` ("Score rings;
    /// colour is the band"), value for value.
    @Test("the tokens are the web's, value for value")
    func tokens() {
        #expect(HLScoreBandPalette.good == .init(light: 0x0B7F5C, dark: 0x3CC291))
        #expect(HLScoreBandPalette.fair == .init(light: 0xB9770A, dark: 0xECB354))
        #expect(HLScoreBandPalette.low == .init(light: 0xB23A32, dark: 0xDC5F58))
        #expect(HLScoreBandPalette.ink == .init(light: 0x4B4658, dark: 0xC9CDD8))
        #expect(HLScoreBandPalette.track == .init(light: 0xDAD8DE, dark: 0x44475A))
    }

    @Test("a band takes its token, a ring without a band the ink")
    func toneToToken() {
        #expect(HLScoreBandPalette.arcToken(for: .band(.good)) == HLScoreBandPalette.good)
        #expect(HLScoreBandPalette.arcToken(for: .band(.fair)) == HLScoreBandPalette.fair)
        #expect(HLScoreBandPalette.arcToken(for: .band(.low)) == HLScoreBandPalette.low)
        #expect(HLScoreBandPalette.arcToken(for: .neutral) == HLScoreBandPalette.ink)
    }

    /// WCAG relative luminance of an sRGB hex.
    private static func luminance(_ hex: UInt32) -> Double {
        func channel(_ value: UInt32) -> Double {
            let c = Double(value & 0xFF) / 255
            return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(hex >> 16) + 0.7152 * channel(hex >> 8) + 0.0722 * channel(hex)
    }

    private static func contrast(_ lhs: UInt32, _ rhs: UInt32) -> Double {
        let (a, b) = (luminance(lhs), luminance(rhs))
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// The app's own surfaces (`SurfaceSecondary` is the card, `SurfacePrimary`
    /// the page), which differ from the web's cards the tokens were tuned on.
    private static let lightSurfaces: [UInt32] = [0xFAF8F5, 0xF2F0EB]
    private static let darkSurfaces: [UInt32] = [0x1A1B1F, 0x101113]

    @Test("every arc reads at 3 to 1 or better on the app's card and page, light and dark (WCAG 1.4.11)")
    func contrastOnAppSurfaces() {
        let arcs = [HLScoreBandPalette.good, HLScoreBandPalette.fair, HLScoreBandPalette.low, HLScoreBandPalette.ink]
        for token in arcs {
            for surface in Self.lightSurfaces {
                #expect(
                    Self.contrast(token.light, surface) >= 3,
                    "light \(String(token.light, radix: 16)) on \(String(surface, radix: 16))"
                )
            }
            for surface in Self.darkSurfaces {
                #expect(Self.contrast(token.dark, surface) >= 3, "dark \(String(token.dark, radix: 16)) on \(String(surface, radix: 16))")
            }
        }
    }

    @Test("the label names the band: three words, each spoken after the ring's statement")
    func theLabelNamesTheBand() {
        let words = HLScoreBand.allCases.map { $0.word(isLoad: false) }
        #expect(Set(words).count == 3)
        #expect(words.allSatisfy { !$0.isEmpty && !$0.contains("scoreRing") })
        let loads = HLScoreBand.allCases.map { $0.word(isLoad: true) }
        #expect(Set(loads).count == 3)
        #expect(loads.allSatisfy { !$0.isEmpty && !$0.contains("loadBand") })

        for band in HLScoreBand.allCases {
            let spoken = HLScoreRingLockup.spokenLabel("Readiness 78 of 100", tone: .band(band), isLoad: false)
            #expect(spoken == "Readiness 78 of 100, \(band.word(isLoad: false))")
            #expect(HLScoreRingTone.band(band).spokenWord() == band.word(isLoad: false))
            #expect(HLScoreRingTone.band(band).spokenWord(isLoad: true) == band.word(isLoad: true))
        }
        // No band, no word: neutral and empty rings keep their label.
        #expect(HLScoreRingLockup.spokenLabel("Strain 12", tone: .neutral, isLoad: true) == "Strain 12")
        #expect(HLScoreRingLockup.spokenLabel("Readiness", tone: .empty, isLoad: false) == "Readiness")
        #expect(HLScoreRingTone.neutral.spokenWord() == nil)
        #expect(HLScoreRingTone.empty.spokenWord() == nil)
        #expect(
            HLScoreRingLockup.spokenLabel("Health score 62 of 100", tone: .band(.fair), isLoad: false, detail: "Provisional")
                == "Health score 62 of 100, \(HLScoreBand.fair.word(isLoad: false)). Provisional"
        )
    }

    /// Decided 27 Nov: colour and number say the band. The word and its fill
    /// dot are gone from every ring, with no switch and no caller's exception.
    @Test("no band word is painted at a ring: the building block draws the ring alone, the word is only spoken")
    func noVisibleBandWord() throws {
        let sources = try Self.sources()
        // The painted word, its dot, its identifier and any switch for it.
        for retired in ["HLScoreBandWord", "HLScoreBandDot", "score.bandWord", "showsBandWord", "loadBandWord"] {
            #expect(Self.users(of: retired, in: sources).isEmpty, "\(retired) is back")
        }
        // The building block draws the ring and no text of its own, and it
        // hands the ring the label with the band's word.
        let lockup = try Self.code(#require(sources["HealthLog/DesignSystem/HLScoreRingLockup.swift"]))
        #expect(!lockup.contains("Text("))
        #expect(!lockup.contains("Stack"))
        #expect(lockup.contains("accessibilityLabel: Self.spokenLabel("))
        #expect(lockup.contains("tone.spokenWord(isLoad: isLoad)"))
        // Nobody else reaches a band's word, so no screen can paint one: the
        // scale words it, the building block and the widget speak it.
        #expect(Self.users(of: "spokenWord(", in: sources) == [
            "HealthLog/DesignSystem/HLScoreBand.swift",
            "HealthLog/DesignSystem/HLScoreRingLockup.swift",
            "HealthLog/WidgetShared/WidgetRingBoard.swift",
            "HealthLogWatchWidgets/WatchWidgetContent.swift",
            "HealthLogWidgets/HealthScoreWidget.swift"
        ])
        #expect(Self.users(of: ".word(isLoad", in: sources) == ["HealthLog/DesignSystem/HLScoreBand.swift"])
    }

    @Test("a score that is not from today: the track alone, a dash, 'not from today' where the band word would stand")
    func notFromToday() {
        let word = String(localized: "insights.derived.scoreRing.notToday")
        #expect(!word.isEmpty && !word.contains("scoreRing"))
        #expect(HLScoreRingTone.notToday.spokenWord() == word)
        #expect(HLScoreRingTone.notToday.spokenWord(isLoad: true) == word)
        #expect(HLScoreRingLockup.spokenLabel("Readiness", tone: .notToday, isLoad: false) == "Readiness, \(word)")
        #expect(
            HLScoreRingLockup.spokenLabel("Readiness", tone: .notToday, isLoad: false, detail: "Last 81 on Nov 24")
                == "Readiness, \(word). Last 81 on Nov 24"
        )
        // No band, no arc: the ink is only what a caller reads without branching.
        #expect(HLScoreRingTone.notToday.band == nil)
        #expect(HLScoreRingTone.notToday.showsTrackOnly && HLScoreRingTone.empty.showsTrackOnly)
        // The mark in the ring is the one dash the app sets for a missing value.
        #expect(HLScoreRingTone.trackOnlyMark == HLValueFormat.placeholder)
    }

    @Test("a load's good band is a low load: stress in the green reads 'low', never 'good'")
    func loadWords() {
        #expect(HLScoreBand.good.word(isLoad: true) == String(localized: "insights.scores.loadBand.green"))
        #expect(HLScoreBand.low.word(isLoad: true) == String(localized: "insights.scores.loadBand.red"))
        #expect(HLScoreBand.good.word(isLoad: true) != HLScoreBand.good.word(isLoad: false))
    }

    @Test("the band words are the web's in all five languages")
    func bandWordsInTheCatalog() throws {
        let strings = try Self.strings(of: "HealthLog/Resources/Localizable.xcstrings")
        let expected: [String: [String: String]] = [
            "insights.derived.scoreRing.band.green": ["de": "gut", "en": "good", "nl": "goed", "ko": "좋음", "es": "bueno"],
            "insights.derived.scoreRing.band.yellow": ["de": "mittel", "en": "fair", "nl": "redelijk", "ko": "보통", "es": "medio"],
            "insights.derived.scoreRing.band.red": ["de": "niedrig", "en": "low", "nl": "laag", "ko": "낮음", "es": "bajo"],
            "insights.derived.scoreRing.notToday": [
                "de": "nicht von heute", "en": "not from today", "nl": "niet van vandaag", "ko": "오늘 값 아님", "es": "no es de hoy"
            ]
        ]
        for (key, languages) in expected {
            for (language, word) in languages {
                #expect(try Self.catalogValue(key, language, in: strings) == word, "\(key) [\(language)]")
            }
        }
    }

    private static func strings(of catalog: String) throws -> [String: Any] {
        let url = repoRoot().appendingPathComponent(catalog)
        let json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        return try #require(json["strings"] as? [String: Any])
    }

    private static func catalogValue(_ key: String, _ language: String, in strings: [String: Any]) throws -> String? {
        let entry = try #require(strings[key] as? [String: Any], "\(key) is missing")
        let localizations = try #require(entry["localizations"] as? [String: Any])
        return ((localizations[language] as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String
    }

    @Test("the widget speaks the band as every ring does and paints no word: the shared word, the app's values, no keys of its own")
    func widgetBandWords() throws {
        let app = try Self.strings(of: "HealthLog/Resources/Localizable.xcstrings")
        let widget = try Self.strings(of: "HealthLogWidgets/Resources/Localizable.xcstrings")
        // The extension reads its own bundle, so its catalog carries the same keys with the same words (spoken only).
        for band in ["green", "yellow", "red"] {
            let key = "insights.derived.scoreRing.band.\(band)"
            for language in ["de", "en", "nl", "ko", "es"] {
                let word = try #require(try Self.catalogValue(key, language, in: app))
                #expect(try Self.catalogValue(key, language, in: widget) == word, "\(key) [\(language)]")
            }
        }
        // "Stark / Mittel / Niedrig" and its keys are gone, here and in the source.
        #expect(widget.keys.filter { $0.hasPrefix("widget.health_score.band") }.isEmpty)
        let sources = try Self.sources()
        #expect(Self.users(of: "widget.health_score.band", in: sources).isEmpty)
        // One place words a band; the widget reaches it through the tone.
        #expect(Self.users(of: "scoreRing.band.", in: sources) == ["HealthLog/DesignSystem/HLScoreBand.swift"])
        let source = try #require(sources["HealthLogWidgets/HealthScoreWidget.swift"])
        let code = Self.code(source)
        #expect(code.contains("tone(band: band).spokenWord()"))
        // No word under the number: the ring's caption is the one function that returns none.
        #expect(!code.contains("caption: HealthScoreSignal.word("))
        #expect(code.contains("caption: HealthScoreSignal.caption(band: glance.band)"))
        #expect(code.contains("static func caption(band _: String?) -> String? {\n        nil\n    }"))
        // The band is spoken on the Home ring and on the lock screen.
        #expect(code.components(separatedBy: "HealthScoreSignal.spokenScore(glance.score, band: glance.band)").count == 3)
    }

    // MARK: - The sources

    private nonisolated static func repoRoot(file: String = #filePath) -> URL {
        // <repo>/HealthLogTests/DesignSystem/<this file> → <repo>
        URL(fileURLWithPath: file)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .resolvingSymlinksInPath()
    }

    /// Every Swift source of the app, the widgets and the watch, by its path
    /// from the repository root.
    private static func sources() throws -> [String: String] {
        let root = repoRoot()
        var result: [String: String] = [:]
        for folder in ["HealthLog", "HealthLogWidgets", "HealthLogWatch", "HealthLogWatchWidgets"] {
            let base = root.appendingPathComponent(folder)
            let enumerator = try #require(FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil))
            for case let url as URL in enumerator where url.pathExtension == "swift" {
                let path = url.resolvingSymlinksInPath().path.replacingOccurrences(of: root.path + "/", with: "")
                result[path] = try String(contentsOf: url, encoding: .utf8)
            }
        }
        #expect(result.count > 1500, "only \(result.count) sources found: the path is wrong, the guard would pass on nothing")
        return result
    }

    /// The source without its comments, so a rule named in a doc comment is
    /// not taken for a use.
    private static func code(_ source: String) -> String {
        source
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { line -> Substring in
                guard let range = line.range(of: "//") else { return line }
                return line[line.startIndex ..< range.lowerBound]
            }
            .joined(separator: "\n")
    }

    /// The files that use `needle` in code.
    private static func users(of needle: String, in sources: [String: String]) -> [String] {
        sources.filter { code($0.value).contains(needle) }.keys.sorted()
    }

    /// The argument text of every call of `callee` in `source`, plus the
    /// modifier lines chained directly after it.
    private static func calls(of callee: String, in source: String) -> [String] {
        var result: [String] = []
        var search = source.startIndex
        while let range = source.range(of: callee + "(", range: search ..< source.endIndex) {
            var depth = 0
            var index = source.index(before: range.upperBound)
            while index < source.endIndex {
                if source[index] == "(" { depth += 1 }
                if source[index] == ")" { depth -= 1 }
                if depth == 0 { break }
                index = source.index(after: index)
            }
            guard index < source.endIndex else { break }
            var end = source.index(after: index)
            // The modifiers chained to the call: the following lines that open with a dot.
            var rest = source[end...]
            while let newline = rest.firstIndex(of: "\n") {
                let line = rest[rest.index(after: newline)...].prefix { $0 != "\n" }
                guard line.drop(while: { $0 == " " }).hasPrefix(".") else { break }
                end = line.endIndex
                rest = source[end...]
            }
            result.append(String(source[range.lowerBound ..< end]))
            search = end
        }
        return result
    }

    /// The only files that draw the ring primitive themselves. Everything
    /// else that shows a score ring goes through ``HLScoreRingLockup``.
    private static let primitiveUsers = [
        // The primitive and its previews.
        "HealthLog/DesignSystem/HLScoreRing.swift",
        // The building block itself.
        "HealthLog/DesignSystem/HLScoreRingLockup.swift",
        // The gallery of building blocks (debug surface).
        "HealthLog/DesignSystem/HLBuildingBlockGallery.swift",
        // The row-sized ring of a score's parts: the server's band for a health score pillar, else neutral; no word.
        "HealthLog/Screens/Insights/Sub/ScoreDetailPage.swift"
    ]

    /// The surfaces that show a score ring. A new one is added here and to
    /// the server team's list.
    private static let scoreRingSurfaces = [
        // The health score on the start page, in the hero and beside the morning's sentence.
        "HealthLog/Screens/Dashboard/TodayHeroCard.swift",
        // The morning cards: sleep score and readiness.
        "HealthLog/Screens/Dashboard/TodayMorning.swift",
        // The score row of the start page (server 1.50, `daily.asks`):
        // health score, sleep score, readiness.
        "HealthLog/Screens/Dashboard/TodayScoreRow.swift",
        // The Insights head: readiness, sleep score, health score, recovery, stress, strain; cardio fitness.
        "HealthLog/Screens/Insights/Sub/InsightsScoreRingCards.swift",
        // The score page "Verlauf" (insights.score-detail-v2): the picked day's small ring.
        "HealthLog/Screens/Insights/Sub/ScoreTimelinePage.swift",
        // Every other score page (recovery, strain, stress, and every score
        // without the key): the ring of its tile at the head, at the size of
        // the page "Verlauf".
        "HealthLog/Screens/Insights/Sub/ScoreDetailPage.swift"
    ]

    @Test("every score ring of a screen is the one building block")
    func screensUseTheLockup() throws {
        let sources = try Self.sources()
        #expect(Self.users(of: "HLScoreRing(", in: sources) == Self.primitiveUsers.sorted())
        let lockupUsers = Self.users(of: "HLScoreRingLockup(", in: sources)
            .filter { !$0.hasPrefix("HealthLog/DesignSystem/") }
        #expect(lockupUsers == Self.scoreRingSurfaces.sorted())
    }

    @Test("no call hands a score ring a colour, and none is recoloured afterwards")
    func noColourAtTheCallSite() throws {
        let sources = try Self.sources()
        let forbidden = try Regex("(?i)color|colour|tint|gradient|hue|foregroundStyle|shadow|overlay|blendMode")
        var checked = 0
        for (path, source) in sources where path != "HealthLog/DesignSystem/HLScoreRing.swift" {
            let code = Self.code(source)
            for callee in ["HLScoreRing", "HLScoreRingLockup"] {
                for call in Self.calls(of: callee, in: code) {
                    checked += 1
                    #expect(call.firstMatch(of: forbidden) == nil, "\(path) colours a score ring: \(call)")
                }
            }
        }
        #expect(checked >= 9, "only \(checked) score ring calls found: the scan reads nothing")
    }

    @Test("the ring takes a tone and no colour of its caller's")
    func theRingHasNoColourParameter() throws {
        let sources = try Self.sources()
        let ring = try #require(sources["HealthLog/DesignSystem/HLScoreRing.swift"])
        let lockup = try #require(sources["HealthLog/DesignSystem/HLScoreRingLockup.swift"])
        // The public initialiser of the ring and the stored inputs of the lockup.
        let initialiser = try #require(Self.calls(of: "public init", in: Self.code(ring)).first)
        #expect(initialiser.contains("tone: HLScoreRingTone"))
        #expect(!initialiser.contains("Color"))
        let lockupCode = Self.code(lockup)
        let head = lockupCode[..<(lockupCode.range(of: "var body")?.lowerBound ?? lockupCode.endIndex)]
        let inputs = head.split(separator: "\n").filter { $0.contains(" let ") || $0.contains(" var ") }
        #expect(!inputs.isEmpty)
        #expect(!inputs.contains { $0.contains("Color") })
    }

    @Test("the identity colours and the gradient rings are gone and stay gone")
    func noIdentityColoursOrEffects() throws {
        let sources = try Self.sources()
        for retired in [
            "insightsRingEffect", "InsightsRingEffectModifier", "PrismUniformRim", "PrismRimOverlay",
            "WellnessRingPalette", "WellnessRingShadow", "ringFill", "ringEffect", "ringSignal", "HLSignal"
        ] {
            #expect(Self.users(of: retired, in: sources).isEmpty, "\(retired) is back")
        }
    }

    @Test("nothing draws an arc of its own beside the known rings")
    func noHandDrawnRings() throws {
        let sources = try Self.sources()
        // A trimmed circle: the dose ring, the cycle ring, the widget's ring,
        // and the nested and small rings of the "My rings" widget (#379),
        // which stand one inside the other as no ring of the app does.
        #expect(Self.users(of: ".trim(from", in: sources) == [
            "HealthLog/DesignSystem/HLCycleRing.swift",
            "HealthLog/DesignSystem/HLCycleRingGlow.swift",
            "HealthLog/DesignSystem/HLRing.swift",
            "HealthLog/WidgetShared/WidgetRingBlocks.swift",
            "HealthLogWidgets/WidgetRing.swift"
        ])
        // A canvas arc: the score ring alone.
        #expect(Self.users(of: "addArc(", in: sources) == ["HealthLog/DesignSystem/HLScoreRing.swift"])
        // The dose ring is no score ring and no screen may borrow it for one.
        #expect(Self.users(of: "HLRing(", in: sources) == [
            "HealthLog/DesignSystem/HLRing.swift",
            "HealthLog/Screens/Dashboard/ComplianceRingCard.swift"
        ])
        // System gauges: one small ring for the lock screen and the watch.
        #expect(Self.users(of: "Gauge(", in: sources) == ["HealthLog/WidgetShared/WidgetBlocks.swift"])
    }

    @Test("the widget and the watch colour the health score from the same scale")
    func widgetAndWatchUseTheScale() throws {
        let sources = try Self.sources()
        let widget = try #require(sources["HealthLogWidgets/HealthScoreWidget.swift"])
        #expect(Self.code(widget).contains("scoreTone: HealthScoreSignal.tone(band:"))
        let small = try #require(sources["HealthLog/WidgetShared/WidgetBlocks.swift"])
        #expect(Self.code(small).contains("HLScoreBandPalette.arc(for:"))
        // The scale is written once; nobody keeps a copy of its values.
        for hex in ["3CC291", "0B7F5C", "ECB354", "B9770A", "DC5F58", "B23A32"] {
            let owners = sources.filter { $0.value.range(of: hex, options: .caseInsensitive) != nil }.keys.sorted()
            #expect(owners == ["HealthLog/DesignSystem/HLScoreBand.swift"], "\(hex) is written in \(owners)")
        }
    }
}
