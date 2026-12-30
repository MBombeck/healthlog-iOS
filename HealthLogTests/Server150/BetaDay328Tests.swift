// App-target symbols (`TodayHeroScoreRing`, `TimelineRowLabels`, the HealthKit
// facade) are not in the SPM library; the SPM test build skips the file.
#if !SWIFT_PACKAGE

    import CoreGraphics
    import Foundation
    @testable import HealthLog
    import SwiftUI
    import Testing

    // swiftlint:disable force_unwrapping

    /// The findings of the beta-day check of build 328 against server 1.50,
    /// one test per cause. The health score's course has its own test beside
    /// the store (`HealthScoreStoreTests.historyThroughTheClient`), the day
    /// statistics theirs in `ChartDayStatsTests`.
    @Suite("Beta-day 328: course, wording, tiles, sleep, HealthKit, timeline")
    struct BetaDay328Tests {
        // MARK: - VoiceOver: the score ring

        static let digestJSON = #"""
        {"generatedAt":"2026-11-26T05:00:00.000Z","phase":"final","sleepPending":true,
         "score":{"value":62,"band":"green","delta":null},"topSignal":null,"briefingLead":null,
         "line":"A steady day so far.","worthALook":[]}
        """#

        @Test("the ring says its score once, through the catalog, and 'vorläufig' once")
        @MainActor
        func ringLabel() throws {
            let digest = try JSONDecoder.hlDefault.decode(DailyDigest.self, from: Data(Self.digestJSON.utf8))
            let score = try #require(digest.score)
            let label = TodayHeroScoreRing.ringAccessibilityLabel(score: score, digest: digest)
            let name = TodayHeroCopy.scoreLabel
            #expect(label.hasPrefix(String(localized: "\(name) \("62") of 100")))
            let provisional = TodayHeroCopy.provisional
            #expect(label.components(separatedBy: provisional).count - 1 == 1)
            // The German text says "von", never "of".
            let catalog = try ScoreSurfaceTests.catalog()
            #expect(ScoreSurfaceTests.value(catalog, "%@ %@ of 100", "de") == "%@ %@ von 100")
        }

        // MARK: - VoiceOver: the synthetic sources

        @Test("Manual, Import and Computed are spoken in the reader's language; brands stay")
        func sourceLabels() throws {
            #expect(SourcePriorityRow.localizedLabel(forSource: "MANUAL") == String(localized: "Manual"))
            #expect(SourcePriorityRow.localizedLabel(forSource: "import") == String(localized: "Import"))
            #expect(SourcePriorityRow.localizedLabel(forSource: "COMPUTED") == String(localized: "Computed"))
            #expect(SourcePriorityRow.localizedLabel(forSource: "APPLE_HEALTH") == "Apple Health")
            #expect(SourcePriorityRow.localizedLabel(forSource: "EXTERNAL") == String(localized: "measurement.source.external"))
            let catalog = try ScoreSurfaceTests.catalog()
            #expect(ScoreSurfaceTests.value(catalog, "Manual", "de") == "Manuell")
            #expect(WorkoutDetailView.sourceLabel("MANUAL") == String(localized: "Manual"))
        }

        // MARK: - Reference lines

        @Test("a reference line the app knows is worded from the catalog, an unknown one keeps the server's words")
        func referenceLineLabels() throws {
            let upper = SeriesReferenceLine(
                value: 129, kind: .upper, source: .personal,
                labelKey: "series.reference.targetUpper", label: "Your target, upper limit"
            )
            #expect(upper.shownLabel == String(localized: "series.reference.targetUpper"))
            let other = SeriesReferenceLine(value: 5, kind: .upper, source: .clinical, labelKey: "series.reference.future", label: "Future")
            #expect(other.shownLabel == "Future")
            #expect(HLReferenceLineStyle(line: upper).accessibilityValue(unit: "mmHg").hasSuffix(upper.shownLabel))
            let catalog = try ScoreSurfaceTests.catalog()
            for (key, german) in [
                ("series.reference.targetUpper", "Dein Ziel, Obergrenze"),
                ("series.reference.targetLower", "Dein Ziel, Untergrenze"),
                ("series.reference.clinicalUpper", "Klinische Obergrenze"),
                ("series.reference.clinicalLower", "Klinische Untergrenze")
            ] {
                #expect(ScoreSurfaceTests.value(catalog, key, "de") == german)
                for language in ["en", "nl", "ko", "es"] {
                    #expect(ScoreSurfaceTests.value(catalog, key, language)?.isEmpty == false)
                }
            }
        }

        @Test("the rules lie under the readings: band, rules, series")
        func layerOrder() {
            #expect(MetricChartContent.layerOrder == [.bands, .references, .series])
        }

        // MARK: - Tiles

        @Test("no course under a dash; a tile with a value keeps its course")
        func noCourseWithoutValue() {
            #expect(HLDashboardTile.drawnSparkline([22, 23, 24], valueText: "—", isEmpty: false).isEmpty)
            #expect(HLDashboardTile.drawnSparkline([22, 23, 24], valueText: "23,1", isEmpty: true).isEmpty)
            #expect(HLDashboardTile.drawnSparkline([22, 23, 24], valueText: "23,1", isEmpty: false) == [22, 23, 24])
        }

        @Test("the in-range share is spoken as a percentage of the last 30 days, never as a day count")
        func inRangeShare() throws {
            #expect(RangeBand.spokenShare(pct: 70) == String(localized: "rangeBand.share30Days \(70)"))
            #expect(RangeBand.spokenShare(pct: 131) == RangeBand.spokenShare(pct: 100))
            let catalog = try ScoreSurfaceTests.catalog()
            let german = try #require(ScoreSurfaceTests.value(catalog, "rangeBand.share30Days %lld", "de"))
            #expect(german.contains("Prozent der letzten 30 Tage"))
            for language in ["en", "nl", "ko", "es"] {
                #expect(ScoreSurfaceTests.value(catalog, "rangeBand.share30Days %lld", language)?.contains("%lld") == true)
            }
        }

        // MARK: - Sleep

        @Test("a server mean that fits the nights stands; one that does not gives way to the nights' own mean")
        func sleepAverage() throws {
            let nights = [0.12, 0.13, 0.3, 5.17]
            // beta-day: "16,9 h" over nights of 7 min to 5 h 10 min.
            let replaced = try #require(InsightsMetricStatusDescriptor.sleepAverage(server: 16.9, nights: nights))
            #expect(abs(replaced - nights.reduce(0, +) / 4) < 0.0001)
            #expect(InsightsMetricStatusDescriptor.sleepAverage(server: 1.1, nights: nights) == 1.1)
            // Without nights to check against: nothing over a day, the rest kept.
            #expect(InsightsMetricStatusDescriptor.sleepAverage(server: 30, nights: nil) == nil)
            #expect(InsightsMetricStatusDescriptor.sleepAverage(server: 7.2, nights: []) == 7.2)
        }

        @Test("the sleep card's headline is the nights' mean when the server's does not fit")
        func sleepCard() {
            let descriptor = InsightsMetricStatusDescriptor.build(
                kind: .sleep,
                digest: nil,
                target: nil,
                latestValue: 5.17,
                serverAverage30: 16.9,
                nights30: [0.5, 1.5]
            )
            // In hours and minutes like every other value of the page, which
            // names its unit itself.
            #expect(descriptor.headlineValue == MetricDurationFormat.text(hours: 1))
            #expect(descriptor.unitCaption.isEmpty)
            // Another kind keeps the server's mean as it is.
            let steps = InsightsMetricStatusDescriptor.build(
                kind: .steps, digest: nil, target: nil, latestValue: nil, serverAverage30: 16.9, nights30: [0.5]
            )
            #expect(steps.headlineValue != nil)
            #expect(steps.headlineValue != descriptor.headlineValue)
        }

        @Test("sleep statistics speak of nights: a nap and the night on one day are two")
        func sleepPerNight() {
            let start = Date(timeIntervalSince1970: 1_767_225_600)
            let points = [
                SeriesPoint(id: "night", at: start.addingTimeInterval(7 * 3600), value: 7, secondary: nil),
                SeriesPoint(id: "nap", at: start.addingTimeInterval(15 * 3600), value: 1, secondary: nil)
            ]
            let nights = SeriesDayStats(points: points, timeZone: .gmt, perPoint: true).primary
            #expect(nights?.count == 2)
            #expect(nights?.mean == 4)
            #expect(SeriesDayStats(points: points, timeZone: .gmt).primary?.count == 1)
        }

        // MARK: - Timeline

        @Test("a medication begun this week keeps its name: it ends where the row ends")
        func timelineNameAtEnd() {
            let measure = { (text: String) in CGFloat(text.count) * 6 }
            let labels = TimelineRowLabels.place([
                TimelineRowLabels.Candidate(
                    id: "a", anchor: 300, text: "Solid Lisinopril 5 mg", short: "Solid Lisinopril", isRowName: true
                )
            ], width: 320, measure: measure)
            #expect(labels.map(\.text) == ["Solid Lisinopril 5 mg"])
            #expect(labels.first.map { $0.x + $0.width } == 320)
            // A row too narrow for even the shortest cut still shows nothing.
            let narrow = TimelineRowLabels.place([
                TimelineRowLabels.Candidate(id: "a", anchor: 20, text: "Omega 3 2 Kapseln", short: "Omega 3", isRowName: true)
            ], width: 30, measure: measure)
            #expect(narrow.isEmpty)
        }

        // MARK: - HealthKit: nothing reads before the sheet

        @Test("reading opens with the account's answered sheet, per account")
        func readPermission() throws {
            let suite = "hl.test.readPermission.\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            #expect(!HealthKitReadPermission.isGranted(userID: "user-a", defaults: defaults))
            HealthKitReadPermission.noteAnswered(userID: "user-a", defaults: defaults)
            #expect(HealthKitReadPermission.isGranted(userID: "user-a", defaults: defaults))
            #expect(!HealthKitReadPermission.isGranted(userID: "user-b", defaults: defaults))
            // The same marker the readiness store keeps: an existing installation reads on.
            #expect(defaults.bool(forKey: HKReadinessStore.requestedKey(for: "user-a")))
        }

        #if canImport(HealthKit)
            @Test("no statistics query before the sheet, and no window counts as read")
            func statisticsWaitForTheSheet() async {
                let service = HealthKitStatisticsService(readPermitted: { false })
                let now = Date()
                let daily = await service.dailyRowsForAllDefaults(from: now.addingTimeInterval(-86400), to: now)
                #expect(daily.rows.isEmpty)
                #expect(daily.failedTypes == HealthKitCumulativeTypeConfig.serverCollectable().count)
                let hourly = await service.hourlyRows(from: now.addingTimeInterval(-3600), through: now)
                #expect(hourly.rows.isEmpty)
                #expect(hourly.failedTypes == HealthKitHourlyStatRow.configs.count)
                await #expect(throws: HealthKitReadPermission.NotAnswered.self) {
                    _ = try await service.dailyRows(
                        forNutrientIdentifier: "HKQuantityTypeIdentifierDietaryProtein",
                        wireUnit: "mg", from: now, to: now
                    )
                }
            }

            @Test("the facade reads only after its sheet returned, for the account in the keychain")
            func facadeWaitsForTheSheet() async throws {
                let suite = "hl.test.facadeRead.\(UUID().uuidString)"
                defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
                let keychain = InMemoryKeychain()
                try keychain.setString("user-\(UUID().uuidString)", forKey: KeychainKey.userID)
                let service = HealthKitService(
                    keychain: keychain,
                    bundleID: "dev.healthlog.app",
                    defaultsSuiteName: suite,
                    workoutSyncDependencies: WorkoutSyncDependencies()
                )
                #expect(await !service.readingPermitted)
                // Nothing was asked for: opening starts nothing, it only opens.
                await service.noteReadingAnswered()
                #expect(await service.readingPermitted)
            }
        #endif
    }
#endif
