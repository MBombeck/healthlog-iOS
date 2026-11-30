// App-target symbols (the Home views) aren't in the SPM library; skip under
// the SPM test build.
#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import SwiftUI
    import Testing

    /// The start page as Alex saw it on 28 Nov 2026 (server 1.49 path, no
    /// ask card): the health score with its sentence, last night with a ring
    /// and a WHOOP value, today different with a WHOOP value, and "To do
    /// today" with the medications line and a check-up. Every first line of
    /// content starts with a flat capital, so the rendered gap from heading to
    /// content can be read from the ink without a round letter's overshoot.
    @MainActor
    enum HomeHeadsFixtures {
        nonisolated static let morningJSON = #"""
        {
          "lead": { "rank": 7, "key": "spo2_low",
                    "text": "Heute liegt die Sauerstoffsättigung im Mittel bei 91 %, unter deinem üblichen Bereich.",
                    "language": "de" },
          "cards": [
            { "kind": "night", "title": "Letzte Nacht",
              "ring": { "score": 80, "band": "green", "fresh": true, "asOfDay": "2026-11-28" },
              "lines": [{ "text": "Kürzer als sonst: 6 Std. 15 Min., 41 Min. weniger", "href": null }],
              "sourceValues": [{ "source": "WHOOP", "label": "WHOOP Sleep Performance", "value": 83, "scaleMax": 100,
                                 "measuredAt": "2026-11-28T06:30:00.000Z" }],
              "href": "/insights/scores/sleep" },
            { "kind": "today_different", "title": "Heute anders", "ring": null,
              "lines": [{ "text": "Tagesmittel Sauerstoffsättigung 91 %, üblich 93 bis 97 %", "href": null }],
              "sourceValues": [{ "source": "WHOOP", "label": "WHOOP Recovery", "value": 66, "scaleMax": 100,
                                 "measuredAt": "2026-11-28T06:30:00.000Z" }],
              "href": "/insights" }
          ],
          "toDo": { "title": "Heute zu tun" },
          "generatedAt": "2026-11-28T07:00:00.000Z"
        }
        """#

        nonisolated static let digestJSON = #"""
        {
          "generatedAt": "2026-11-28T07:00:00Z", "phase": "final", "sleepPending": false,
          "score": { "value": 72, "band": "green", "delta": 0 },
          "line": "A calm day.",
          "worthALook": [
            { "kind": "preventive_care", "itemKey": "preventive_care:mood", "title": "Vorsorge fällig",
              "body": "Stimmungs-Checkup, Sorgen-Checkup machen", "status": "info",
              "actions": [{ "labelKey": "daily.action.viewCheckups", "intent": "checkup.view", "href": "/checkups" }] }
          ],
          "today": [
            { "kind": "medications", "label": "Medikamente", "value": "3 von 7 genommen", "href": "/medications",
              "moduleKey": "medications" }
          ]
        }
        """#

        /// The medications line as the app words it from the dose state.
        static let medicationLine = "Vitamin B1 um 19:00, noch 4 heute"

        private struct Envelope: Decodable {
            let data: DailyMorning
        }

        static func morning() throws -> DailyMorning {
            try JSONDecoder.hlDefault.decode(
                Envelope.self,
                from: Data(#"{"data":\#(morningJSON),"error":null}"#.utf8)
            ).data
        }

        static func digest() throws -> DailyDigest {
            try JSONDecoder.hlDefault.decode(DailyDigest.self, from: Data(digestJSON.utf8))
        }

        /// The rows of "To do today" with the medications line in place.
        static func toDoEntries(_ digest: DailyDigest) -> [TodayMorningPresentation.ToDoEntry] {
            TodayMorningPresentation.toDoEntries(digest).map { entry in
                guard case let .fact(row) = entry else { return entry }
                return .fact(.init(title: row.title, detail: medicationLine, isMedications: row.isMedications))
            }
        }

        // MARK: - The blocks as Home stacks them

        /// The morning block of the start page without the ask card.
        static func morningBlock() throws -> some View {
            let morning = try morning()
            let digest = try digest()
            return VStack(alignment: .leading, spacing: HLLayout.cardGap) {
                TodayMorningLeadCard(lead: morning.lead, digest: digest, onRingTap: {})
                TodayMorningCards(cards: morning.cards, onOpen: { _ in })
                TodayMorningToDoCard(
                    title: TodayMorningPresentation.toDoTitle(morning),
                    entries: toDoEntries(digest),
                    canTakeDose: true,
                    onCommand: { _ in }
                )
            }
        }

        /// The top of the start page with the ask card (Home D).
        static func homeDBlock() throws -> some View {
            let digest = try HomeDFixtures.digest(asks: HomeDFixtures.asksJSON)
            let morning = try HomeDFixtures.morning()
            return VStack(alignment: .leading, spacing: HLLayout.cardGap) {
                TodayAsksCard(asks: digest.asks, onAction: { _, _ in })
                TodayScoreRow(
                    tiles: TodayScoreRowPresentation.tiles(digest: digest, morning: morning, shortLabels: false),
                    onOpen: { _ in }
                )
            }
        }

        // MARK: - Rendering

        /// A block on the page at a phone's width, in one appearance.
        static func page(_ block: some View, scheme: ColorScheme, typeSize: DynamicTypeSize = .large) -> some View {
            block
                .padding(HLLayout.pageMargin)
                .frame(width: 402)
                .fixedSize(horizontal: false, vertical: true)
                .background(HLSurface.primary)
                .dynamicTypeSize(typeSize)
                .environment(\.colorScheme, scheme)
                .environment(\.locale, Locale(identifier: "de"))
        }

        /// Writes a picture of `view` as PNG into the folder that
        /// `HL_PICTURE_DIR` names (passed to the test runner as
        /// `TEST_RUNNER_HL_PICTURE_DIR`). Without it nothing is written.
        static func writePicture(_ view: some View, name: String) throws {
            let renderer = ImageRenderer(content: view)
            renderer.scale = 3
            let image = try #require(renderer.uiImage, "the view did not render")
            guard let folder = ProcessInfo.processInfo.environment["HL_PICTURE_DIR"], !folder.isEmpty else { return }
            let data = try #require(image.pngData())
            try data.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
        }
    }

    /// Pictures of the start page's cards, light and dark, with and without
    /// the ask card, for the maintainer to look at. Renders always; writes
    /// only when `HL_PICTURE_DIR` is set.
    @MainActor
    @Suite("Start page card pictures")
    struct HomeHeadsPictureTests {
        @Test("the morning block and the top of Home D render in both appearances")
        func pictures() throws {
            let tag = ProcessInfo.processInfo.environment["HL_PICTURE_TAG"] ?? "picture"
            for scheme in [ColorScheme.light, .dark] {
                let suffix = scheme == .light ? "hell" : "dunkel"
                try HomeHeadsFixtures.writePicture(
                    HomeHeadsFixtures.page(HomeHeadsFixtures.morningBlock(), scheme: scheme),
                    name: "\(tag)-ohne-D-\(suffix)"
                )
                try HomeHeadsFixtures.writePicture(
                    HomeHeadsFixtures.page(HomeHeadsFixtures.homeDBlock(), scheme: scheme),
                    name: "\(tag)-mit-D-\(suffix)"
                )
            }
        }
    }

#endif
