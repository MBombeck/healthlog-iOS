// App-target symbols (APIClient, stores, the Home views) aren't in the SPM
// library; skip under the SPM test build.
#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import SwiftUI
    import Testing
    import UIKit

    // swiftlint:disable force_unwrapping

    /// **Server 1.50.0 (#203, server PR #1622)**: the score row of Home
    /// from `DailyDigest.score` and `DailyMorning.scores`, the place of the
    /// ask card's buttons, the medication card beside a dose ask and the
    /// category switches of Settings.
    @MainActor
    @Suite("Server 1.50: score row and switches on Home")
    struct HomeDScoreRowTests {
        private typealias Fx = HomeDFixtures

        // MARK: - Score row

        @Test("the row is the health score, the sleep score and readiness, in that order")
        func scoreTiles() throws {
            let tiles = try TodayScoreRowPresentation.tiles(digest: Fx.digest(asks: nil), morning: Fx.morning())
            #expect(tiles.map(\.id) == [.health, .sleep, .readiness])
            let health = tiles[0]
            #expect(health.value == "78")
            #expect(health.tone == .band(.good))
            #expect(!health.isStale)
            let sleep = tiles[1]
            #expect(sleep.value == "64")
            #expect(sleep.fraction == 0.64)
            #expect(sleep.tone == .band(.fair))
            // The server's line rides with the tile; the row draws it only
            // from the second stage of the module grid (#333).
            #expect(try Fx.morning().scores?.sleep?.line == "6 h 05 min asleep")
            #expect(sleep.line == "6 h 05 min asleep")
            #expect(sleep.spokenLabel(showingLine: true).contains("6 h 05 min asleep"))
            #expect(!sleep.spokenLabel.contains("6 h 05 min asleep"))
            #expect(health.line == nil)
            // A score not from today keeps its last value as the spoken detail.
            #expect(tiles[2].line == nil)
            #expect(sleep.href == "/insights/scores/sleep")
        }

        /// `shortLabel` as #203 delivers it (merged as 3d69a134): on the
        /// digest's `score`, optional there, and on both morning scores.
        private static func labelled() throws -> (DailyDigest, DailyMorning) {
            let digestJSON = Fx.digestJSON(asks: nil).replacingOccurrences(
                of: #""numberBand": "green" }"#,
                with: #""numberBand": "green", "shortLabel": "Gesundheit" }"#
            )
            let morningJSON = Fx.morningJSON
                .replacingOccurrences(
                    of: #""line": "6 h 05 min asleep","#,
                    with: #""line": "6 h 05 min asleep", "shortLabel": "Schlafscore","#
                )
                .replacingOccurrences(
                    of: #""line": "Last 81 on Nov 24","#,
                    with: #""line": "Last 81 on Nov 24", "shortLabel": "Bereitschaft","#
                )
            return try (
                JSONDecoder.hlDefault.decode(DailyDigest.self, from: Data(digestJSON.utf8)),
                Fx.morning(morningJSON)
            )
        }

        @Test("shortLabel decodes on the digest's score and on both morning scores; absent it is nil")
        func decodesShortLabels() throws {
            let (digest, morning) = try Self.labelled()
            #expect(digest.score?.shortLabel == "Gesundheit")
            #expect(morning.scores?.sleep?.shortLabel == "Schlafscore")
            #expect(morning.scores?.readiness?.shortLabel == "Bereitschaft")
            // An older digest in a cache, a server before the field.
            #expect(try Fx.digest(asks: nil).score?.shortLabel == nil)
            #expect(try Fx.morning().scores?.sleep?.shortLabel == nil)
            // An empty label is no label.
            let empty = try Fx.morning(Fx.morningJSON.replacingOccurrences(
                of: #""line": "6 h 05 min asleep","#,
                with: #""line": "6 h 05 min asleep", "shortLabel": "  ","#
            ))
            #expect(empty.scores?.sleep?.shortLabel == nil)
        }

        @Test("with daily.scores-short-labels the name under a ring is the server's short label, as delivered")
        func shortLabelsWithKey() throws {
            #expect(ServerFeatureKey(rawValue: "daily.scores-short-labels") == .dailyScoresShortLabels)
            let (digest, morning) = try Self.labelled()
            let tiles = TodayScoreRowPresentation.tiles(digest: digest, morning: morning, shortLabels: true)
            #expect(tiles.map(\.shortName) == ["Gesundheit", "Schlafscore", "Bereitschaft"])
            // VoiceOver and the detail keep the full name.
            #expect(tiles[0].name == TodayHeroCopy.scoreLabel)
            #expect(tiles[0].spokenLabel.hasPrefix(TodayHeroCopy.scoreLabel))
            // The key without the field (an older digest in a cache): the glossary name.
            let mixed = try TodayScoreRowPresentation.tiles(digest: Fx.digest(asks: nil), morning: morning, shortLabels: true)
            #expect(mixed[0].shortName == mixed[0].name)
            #expect(mixed[1].shortName == "Schlafscore")
        }

        @Test("without the key the full glossary names stand, even where a field is sent")
        func shortLabelsWithoutKey() throws {
            let (digest, morning) = try Self.labelled()
            let tiles = TodayScoreRowPresentation.tiles(digest: digest, morning: morning, shortLabels: false)
            #expect(tiles.map(\.shortName) == tiles.map(\.name))
            #expect(tiles.map(\.name) == [
                TodayHeroCopy.scoreLabel,
                InsightsDerivedCopy.title(for: "SLEEP_SCORE"),
                InsightsDerivedCopy.title(for: "READINESS")
            ])
            // What a 1.50 server before the contract lists.
            let stored = ServerFeatureKeys.joined(["daily.morning", "daily.asks"])
            #expect(!ServerFeatureKeys.isOpen(.dailyScoresShortLabels, in: stored))
            #expect(ServerFeatureKeys.isOpen(
                .dailyScoresShortLabels,
                in: ServerFeatureKeys.joined(["daily.asks", "daily.scores-short-labels"])
            ))
        }

        @Test("a ring says its score and its band and nothing else: the setter line stays on the score's page")
        func nothingBesideTheRing() throws {
            let json = Fx.digestJSON(asks: nil).replacingOccurrences(
                of: #""numberBand": "green" }"#,
                with: #""numberBand": "green", "bandSetter": "bloodPressure", "bandSetterBand": "yellow", "bandSetterLine": "Blood pressure needs attention" }"#
            )
            let digest = try JSONDecoder.hlDefault.decode(DailyDigest.self, from: Data(json.utf8))
            #expect(digest.score?.bandSetterLine == "Blood pressure needs attention")
            let tiles = try TodayScoreRowPresentation.tiles(digest: digest, morning: Fx.morning())
            // The ring keeps the band of the number.
            #expect(tiles[0].tone == .band(.good))
            for tile in tiles {
                #expect(!tile.spokenLabel.contains("Blood pressure"))
                #expect(!tile.spokenLabel.contains("asleep"))
            }
            // Spoken: the name with its number, then the band's word.
            #expect(try tiles[0].spokenLabel == HLScoreRingLockup.spokenLabel(
                TodayHeroScoreRing.ringAccessibilityBase(#require(digest.score)),
                tone: .band(.good),
                isLoad: false
            ))
        }

        @Test("fresh == false: the bare track with a dash, no number, no band, \"not from today\" under the name")
        func staleScore() throws {
            let tiles = try TodayScoreRowPresentation.tiles(digest: Fx.digest(asks: nil), morning: Fx.morning())
            let readiness = try #require(tiles.last)
            #expect(readiness.id == .readiness)
            #expect(readiness.isStale)
            #expect(readiness.tone == .notToday)
            #expect(readiness.tone.band == nil)
            #expect(readiness.fraction == 0)
            #expect(readiness.value == "—")
            // Under the name stand the words alone; the last value and its day are spoken.
            #expect(readiness.lastValueLine == "Last 81 on Nov 24")
            let notToday = String(localized: "insights.derived.scoreRing.notToday")
            #expect(readiness.spokenLabel == "\(readiness.name), \(notToday). Last 81 on Nov 24")
            // A score of today has no such line, drawn or spoken.
            #expect(tiles.dropLast().allSatisfy { !$0.isStale && $0.lastValueLine == nil })

            // A stale score that still carries a number and a band shows neither.
            let lying = try Fx.morning(Fx.morningJSON.replacingOccurrences(
                of: #"{ "score": null, "band": null, "fresh": false"#,
                with: #"{ "score": 81, "band": "green", "fresh": false"#
            ))
            let tile = try #require(TodayScoreRowPresentation.tiles(digest: nil, morning: lying).last)
            #expect(tile.value == "—")
            #expect(tile.tone == .notToday)
        }

        @Test("null means no tile: no score in the digest, no scores in the morning")
        func missingScores() throws {
            let noScore = try JSONDecoder.hlDefault.decode(
                DailyDigest.self,
                from: Data(Fx.digestJSON(asks: nil).replacingOccurrences(
                    of: #""score": { "value": 78, "band": "green", "delta": 1, "numberBand": "green" }"#,
                    with: #""score": null"#
                ).utf8)
            )
            #expect(try TodayScoreRowPresentation.tiles(digest: noScore, morning: Fx.morning()).map(\.id) == [.sleep, .readiness])
            #expect(try TodayScoreRowPresentation.tiles(digest: Fx.digest(asks: nil), morning: nil).map(\.id) == [.health])
            #expect(try TodayScoreRowPresentation.tiles(
                digest: Fx.digest(asks: nil),
                morning: Fx.morning(DailyMorningTests.issueJSON)
            ).map(\.id) == [.health])
            #expect(TodayScoreRowPresentation.tiles(digest: nil, morning: nil).isEmpty)
        }

        @Test("a fresh score without a band (Rest mode) keeps its number in the neutral ink")
        func neutralScore() throws {
            let rest = try Fx.morning(Fx.morningJSON.replacingOccurrences(
                of: #"{ "score": 64, "band": "yellow", "fresh": true"#,
                with: #"{ "score": 64, "band": null, "fresh": true"#
            ))
            let sleep = try #require(TodayScoreRowPresentation.tiles(digest: nil, morning: rest).first)
            #expect(sleep.tone == .neutral)
            #expect(sleep.value == "64")
        }

        @Test("the score's page carries what Home leaves out: the night in words and the device's own value")
        func detailsOnTheScorePage() throws {
            let withCards = Fx.morningJSON.replacingOccurrences(of: #""cards": [],"#, with: #"""
            "cards": [
              { "kind": "night", "ring": null, "href": "/insights/scores/sleep",
                "lines": [{ "text": "6 h 25 min, 35 min less than usual", "href": null }],
                "sourceValues": [{ "source": "WHOOP", "label": "WHOOP Sleep Performance", "value": 85, "scaleMax": 100, "measuredAt": "" }] },
              { "kind": "today_different", "ring": null, "href": "/insights",
                "lines": [{ "text": "Resting heart rate: 40 of 100", "href": null }],
                "sourceValues": [{ "source": "POLAR", "label": "Polar Nightly Recharge", "value": 4, "scaleMax": 6, "measuredAt": "" }] }
            ],
            """#)
            let morning = try Fx.morning(withCards)
            let whoop = try #require(morning.cards[0].sourceValues.first)

            // Sleep: the duration with its difference from the usual, and the device's value.
            let sleep = ScoreDetailModel.morningDetails(metric: "SLEEP_SCORE", morning: morning)
            #expect(sleep.lines == ["6 h 25 min, 35 min less than usual"])
            #expect(sleep.deviceValues == ["WHOOP Sleep Performance \(TodayMorningPresentation.sourceValueText(whoop))"])
            // Readiness: its parts are the page's rows already; the device's value is added,
            // the same way for every vendor and on the vendor's own scale.
            let readiness = ScoreDetailModel.morningDetails(metric: "READINESS", morning: morning)
            #expect(readiness.lines.isEmpty)
            #expect(readiness.deviceValues.count == 1)
            #expect(readiness.deviceValues[0].hasPrefix("Polar Nightly Recharge "))
            // No other score takes anything, nor does a page without a morning read.
            #expect(ScoreDetailModel.morningDetails(metric: "STRESS_SCORE", morning: morning) == .init())
            #expect(ScoreDetailModel.morningDetails(metric: "SLEEP_SCORE", morning: nil) == .init())
            #expect(try ScoreDetailModel.morningDetails(metric: "SLEEP_SCORE", morning: Fx.morning()) == .init())

            // On the page: the night before the assessment, the device value under the rows, nothing twice.
            var model = ScoreDetailModel(
                id: "SLEEP_SCORE", title: "Sleep score", origin: .healthLog,
                contributorsHeading: "What counts here", whatIsTitle: "What is the sleep score?"
            )
            model.explanation = ["A steady night."]
            model.footnotes = ["Last 14 days"]
            let page = model.adding(sleep).adding(sleep)
            #expect(page.explanation == ["6 h 25 min, 35 min less than usual", "A steady night."])
            #expect(page.footnotes == ["Last 14 days", sleep.deviceValues[0]])
        }

        @Test("each score opens its own detail: the health score's page, the derived metric's otherwise")
        func scoreDetails() {
            #expect(TodayScoreTile.Score.health.derivedMetric == nil)
            #expect(TodayScoreTile.Score.sleep.derivedMetric == "SLEEP_SCORE")
            #expect(TodayScoreTile.Score.readiness.derivedMetric == "READINESS")
        }

        // MARK: - Layout

        @Test("the score row is one card of rings at every width; at the accessibility sizes one score under the other")
        func scoreRowForm() {
            for size: DynamicTypeSize in [.xSmall, .large, .xxxLarge] {
                #expect(TodayScoreRowLayout.form(textSize: size) == .row)
            }
            for size: DynamicTypeSize in [.accessibility1, .accessibility3, .accessibility5] {
                #expect(TodayScoreRowLayout.form(textSize: size) == .lines)
            }
            /// The rings are 84 pt wherever three of them fit, and smaller in the
            /// narrowest window instead of running out of the card.
            func row(window: CGFloat) -> CGFloat {
                window - HLLayout.pageInsets.leading - HLLayout.pageInsets.trailing - HLLayout.cardInset * 2
            }
            for window: CGFloat in [375, 402, 440, 466, 669, 744, 1032, 1376] {
                #expect(TodayScoreRowLayout.ringDiameter(rowWidth: row(window: window), count: 3) == 84, "\(window)")
            }
            let narrow = TodayScoreRowLayout.ringDiameter(rowWidth: row(window: 320), count: 3)
            #expect(narrow < 84)
            #expect(narrow * 3 + TodayScoreRowLayout.ringSpacing * 2 <= row(window: 320))
            #expect(TodayScoreRowLayout.ringDiameter(rowWidth: row(window: 320), count: 2) == 84)
            #expect(TodayScoreRowLayout.ringDiameter(rowWidth: 0, count: 3) == 84)
        }

        // MARK: - Medication card

        @Test("with the ask card the compliance ring leaves Home, so a dose is offered once; without the key it stays")
        func complianceCard() throws {
            #expect(!TodayHomeD.showsComplianceCard(homeD: true))
            #expect(TodayHomeD.showsComplianceCard(homeD: false))
            // The card's own rule asks it, next to the module.
            let card = try String(
                contentsOf: URL(fileURLWithPath: #filePath)
                    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                    .appendingPathComponent("HealthLog/Screens/Dashboard/ComplianceRingCard.swift"),
                encoding: .utf8
            )
            #expect(card.contains("medicationsOn && TodayHomeD.showsComplianceCard(homeD: homeD)"))
        }

        @Test("Home has no second way to add, with the ask card or without it: no symptom row")
        func symptomRow() throws {
            // Alex, 28 Nov 2026: the "+" of the tab bar offers the entry, so
            // the row goes whatever the server lists.
            let footer = try String(
                contentsOf: URL(fileURLWithPath: #filePath)
                    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                    .appendingPathComponent("HealthLog/Screens/Dashboard/Sub/DashboardQuickActionsFooter.swift"),
                encoding: .utf8
            )
            #expect(!footer.contains("dashboard.quickAction.symptom"))
            #expect(!footer.contains("symptoms.add"))
        }

        // MARK: - Category switches

        @Test("the ask card's switches are the web's seven categories, in its order")
        func optionalKinds() {
            // `OPTIONAL_ASK_KINDS` of `src/lib/daily/ask-intents.ts` (1.51).
            #expect(TodayHomeD.optionalAskKinds.map(\.rawValue) == [
                "dose_window", "preventive_care", "upcoming_visit", "coach_checkin", "sync_issue", "feature_offer",
                "sleep_rating"
            ])
            for kind in TodayHomeD.optionalAskKinds {
                #expect(!kind.label.isEmpty)
                #expect(kind.label != "settings.dashboard.asks.kind.visits")
            }
        }

        @Test("saving the switches stores the offered kinds as chosen and leaves every other kind as it was")
        func savingSwitches() {
            let stored = HeroItemKind.allCases.filter { $0 != .tensionWindow }
            // Visits and sync off, the rest of the five on.
            let saved = HeroItemKindSelectionSheet.saved(
                selection: [.doseWindow, .preventiveCare, .coachCheckin],
                offered: TodayHomeD.optionalAskKinds,
                stored: stored
            )
            #expect(saved == [.coachCheckin, .doseWindow, .preventiveCare, .milestone, .ecgNewRecording, .sameTimeBaseline])
            // What the layout sends: the server's order, the hidden kinds untouched.
            let layout = DashboardWidgetLayout(widgets: [], enabledHeroItemKinds: stored.map(\.rawValue))
                .settingEnabledHeroItemKinds(saved)
            #expect(layout.enabledHeroItemKinds == [
                "coach_checkin", "dose_window", "preventive_care", "milestone", "ecg_new_recording", "same_time_baseline"
            ])
        }

        @Test("update path: the old picker keeps its eight rows and never switches the visits")
        func oldPickerKeepsVisits() {
            #expect(HeroItemKind.railKinds.count == 8)
            #expect(!HeroItemKind.railKinds.contains(.upcomingVisit))
            // Visits on, the person switches milestones off in the old picker.
            let on = HeroItemKindSelectionSheet.saved(
                selection: Set(HeroItemKind.railKinds).subtracting([.milestone]),
                offered: HeroItemKind.railKinds,
                stored: HeroItemKind.allCases
            )
            #expect(on.contains(.upcomingVisit))
            #expect(!on.contains(.milestone))
            // Visits off (switched off on the web): they stay off.
            let off = HeroItemKindSelectionSheet.saved(
                selection: Set(HeroItemKind.railKinds),
                offered: HeroItemKind.railKinds,
                stored: HeroItemKind.railKinds
            )
            #expect(!off.contains(.upcomingVisit))
            #expect(off == HeroItemKind.railKinds)
        }
    }

    // swiftlint:enable force_unwrapping

#endif
