// App-target symbols (the hermetic fixtures, the Home views) aren't in the
// SPM library; skip under the SPM test build.
#if !SWIFT_PACKAGE && DEBUG

    import Foundation
    @testable import HealthLog
    import Testing

    /// The store pictures of 1.7 (30 Nov 2026) showed the health ring grey on
    /// the iPad in en, nl and ko. The answers Home reads there are the
    /// `-uitest-home-d` fixture, worded in each store language: every
    /// language has to give the same three rings with their bands, so a grey
    /// ring in a picture can never come from the words.
    @MainActor
    @Suite("Home D store fixture: the bands in every language")
    struct HomeDStoreFixtureBandTests {
        nonisolated static let languages = ["de", "en", "nl", "es", "ko"]

        private static func tiles(language: String) throws -> [TodayScoreTile] {
            let digestJSON = HomeDHermeticFixtures.translated(HomeDHermeticFixtures.digestJSON, language: language)
            let morningJSON = HomeDHermeticFixtures.translated(HomeDHermeticFixtures.morningJSON, language: language)
            let digest = try JSONDecoder.hlDefault.decode(DailyDigest.self, from: Data(digestJSON.utf8))
            let morning = try JSONDecoder.hlDefault.decode(DailyMorning.self, from: Data(morningJSON.utf8))
            return TodayScoreRowPresentation.tiles(digest: digest, morning: morning, shortLabels: true)
        }

        @Test("health 72 good, sleep 74 fair, readiness 81 good, with their arcs", arguments: languages)
        func bandsInEveryLanguage(language: String) throws {
            let tiles = try Self.tiles(language: language)
            #expect(tiles.map(\.id) == [.health, .sleep, .readiness])
            #expect(tiles.map(\.value) == ["72", "74", "81"])
            #expect(tiles.map(\.tone) == [.band(.good), .band(.fair), .band(.good)])
            #expect(tiles.map(\.fraction) == [0.72, 0.74, 0.81])
            #expect(tiles.allSatisfy { !$0.isStale })
        }

        @Test("every language words the short names in its own words", arguments: languages)
        func shortNamesTranslated(language: String) throws {
            let names = try Self.tiles(language: language).map(\.shortName)
            let expected: [String: [String]] = [
                "de": ["Gesundheit", "Schlafscore", "Bereitschaft"],
                "en": ["Health", "Sleep", "Readiness"],
                "nl": ["Gezondheid", "Slaap", "Paraatheid"],
                "es": ["Salud", "Sueño", "Disposición"],
                "ko": ["건강", "수면", "준비도"]
            ]
            #expect(names == expected[language])
        }
    }

#endif
