// App-target symbols aren't in the SPM library; skip under the SPM test build.
#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import SwiftUI
    import Testing
    import UIKit

    /// **The ask card's row (concept K1, `docs/ui-standards.md` section 15)**:
    /// where a row stands on one line and where the card stacks, the text
    /// budget on the reference phone in five languages, and the label budget
    /// of the fixed 76 pt buttons.
    @MainActor
    @Suite("Server 1.50: the ask card's row and its buttons")
    struct HomeDAskCardLayoutTests {
        private typealias Fx = HomeDFixtures

        private static func row(window: CGFloat) -> CGFloat {
            window - HLLayout.pageInsets.leading - HLLayout.pageInsets.trailing - HLLayout.cardInset * 2
        }

        @Test("one line per ask where the state line fits whole beside the buttons; else the card stacks")
        func askRowForm() {
            // Two buttons of the fixed width with the gap between.
            let pair = HLCompactActionPair.pairWidth()
            #expect(pair == 76 * 2 + HLLayout.buttonGap)
            func form(_ row: CGFloat, meta: CGFloat, large: Bool = false) -> TodayAsksLayout.Form {
                TodayAsksLayout.form(rowWidth: row, widestMeta: meta, pairWidth: pair, isAccessibilitySize: large)
            }
            // A state line of the budget's length (about 93 pt) stands beside
            // the buttons at every width from the reference phone on.
            for window: CGFloat in [360, 375, 402, 440, 466, 540, 669, 744, 834, 1032, 1133, 1376] {
                #expect(form(Self.row(window: window), meta: 93) == .oneLine, "\(window)")
            }
            // The exact line: the text on the reading edge, the gap, the pair
            // (no symbol since 28 Nov 2026).
            let room = HLAskRowBudget.textRoom(rowWidth: Self.row(window: 360), pairWidth: pair)
            #expect(room == Self.row(window: 360) - HLAskRowBudget.pairGap - pair)
            #expect(form(Self.row(window: 360), meta: room) == .oneLine)
            #expect(form(Self.row(window: 360), meta: room + 1) == .stacked)
            #expect(HLAskRowBudget.textRoom(rowWidth: 100, pairWidth: pair) == 0)
            // A sentence does not fit on a phone: the card stacks instead of cutting it.
            #expect(form(Self.row(window: 402), meta: 330) == .stacked)
            // On a wide card the same sentence stands on one line.
            #expect(form(1000, meta: 330) == .oneLine)
            // The accessibility sizes always stack, however wide the card.
            #expect(form(1376, meta: 93, large: true) == .stacked)
            // Nothing measured yet: the card stands as it is meant to.
            #expect(form(0, meta: 0) == .oneLine)
            #expect(TodayAsksLayout.rowSpacing(.oneLine) < TodayAsksLayout.rowSpacing(.stacked))
        }

        @Test("a card whose asks have one button each keeps room for one, so a short line stays beside it")
        func loneButton() throws {
            let refused = PushRelayRefusedActionCard.ask(.dose)
            let lone = TodayAsksLayout.buttonsWidth([refused], buttonWidth: 76)
            #expect(lone == 76)
            #expect(TodayAsksLayout.form(
                rowWidth: Self.row(window: 402), widestMeta: 180, pairWidth: lone, isAccessibilitySize: false
            ) == .oneLine)
            let paired = DailyAsk(
                kind: "dose", tier: "due", itemKey: "dose", title: "Naproxen", body: "20:00",
                actions: [
                    .init(labelKey: "daily.action.take", intent: "take", href: nil),
                    .init(labelKey: "daily.action.later", intent: "later", href: nil)
                ]
            )
            try #require(paired.secondaryAction != nil)
            #expect(TodayAsksLayout.buttonsWidth([refused, paired], buttonWidth: 76) == HLCompactActionPair.pairWidth())
        }

        @Test("the text budget of the row, as decided for both clients")
        func askTextBudget() {
            #expect(HLAskRowBudget.titleCharacters == 14)
            #expect(HLAskRowBudget.metaCharacters == 16)
            #expect(HLAskRowBudget.referenceWidth == 360)
        }

        /// The state lines an ask can carry, per language. German is the
        /// server's own list (#203); the others are samples of the same
        /// states within the budget, until the server's texts are in.
        nonisolated static let stateLines: [(String, [String])] = [
            ("de", ["Überfällig 08:00", "Fällig 08:00", "Vorsorge fällig", "Termin morgen", "Getrennt", "Rückblick fällig"]),
            ("en", ["Overdue 08:00", "Due 08:00", "Check-up due", "Visit tomorrow", "Disconnected", "Review due"]),
            ("es", ["Atrasada 08:00", "Toca 08:00", "Revisión toca", "Cita mañana", "Desconectado", "Repaso toca"]),
            ("nl", ["Te laat 08:00", "Gepland 08:00", "Controle nodig", "Morgen afspraak", "Verbroken", "Terugblik nodig"]),
            ("ko", ["08:00 복용 지연", "08:00 복용", "검진 필요", "내일 진료", "연결 끊김", "계획 점검 필요"])
        ]

        @Test(
            "K1 on a 360 pt phone at the standard text size: every state line stands on one line beside the pair",
            arguments: stateLines
        )
        func budgetHoldsOnTheReferencePhone(language: String, lines: [String]) {
            #expect(lines.allSatisfy { $0.count <= HLAskRowBudget.metaCharacters })
            // The standard text size, whatever the simulator is set to.
            let traits = UITraitCollection(preferredContentSizeCategory: .large)
            let caption = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traits)
            func width(_ text: String, _ font: UIFont) -> CGFloat {
                ceil((text as NSString).size(withAttributes: [.font: font]).width)
            }
            // The pair is the same fixed width in every language.
            let pair = HLCompactActionPair.pairWidth()
            let row = Self.row(window: HLAskRowBudget.referenceWidth)
            let room = HLAskRowBudget.textRoom(rowWidth: row, pairWidth: pair)
            for line in lines {
                let form = TodayAsksLayout.form(
                    rowWidth: row,
                    widestMeta: width(line, caption),
                    pairWidth: pair,
                    isAccessibilitySize: false
                )
                #expect(form == .oneLine, "\(language): \"\(line)\" is \(width(line, caption)) pt, the room is \(room) pt")
            }
        }

        /// Every `labelKey` an ask's action can carry (`asks.ts`, `buildAdminAsk`).
        nonisolated static let askLabelKeys = [
            "daily.action.logDose", "daily.action.later", "daily.action.open", "daily.action.reconnectShort",
            "daily.action.answer", "daily.action.setUp", "daily.action.signIn", "admin.pushRelay.question.yes",
            "admin.pushRelay.question.no", "healthkit.newTypes.continue", "healthkit.newTypes.notNow"
        ]

        @Test(
            "the label budget: every label of an ask fits the fixed 76 pt button at the standard text size, unshrunk",
            arguments: ["de", "en", "es", "nl", "ko"]
        )
        func labelsFitTheButton(language: String) throws {
            let traits = UITraitCollection(preferredContentSizeCategory: .large)
            let caption = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traits)
            let labelFont = UIFont.systemFont(ofSize: caption.pointSize, weight: .semibold)
            let path = try #require(Bundle.main.path(forResource: language, ofType: "lproj"), "no \(language) catalog")
            let bundle = try #require(Bundle(path: path))
            for key in Self.askLabelKeys {
                let label = bundle.localizedString(forKey: key, value: nil, table: nil)
                #expect(label != key, "\(key) is missing in \(language)")
                let width = (label as NSString).size(withAttributes: [.font: labelFont]).width
                #expect(
                    HLCompactActionPair.labelFits(width: width),
                    "\(language): \"\(label)\" is \(width) pt, the button holds \(HLCompactActionPair.buttonWidth - HLCompactActionPair.labelInset * 2) pt"
                )
            }
        }

        @Test("the shortened verbs of the label budget are the catalog's")
        func shortenedVerbs() throws {
            func label(_ key: String, _ language: String) throws -> String {
                let path = try #require(Bundle.main.path(forResource: language, ofType: "lproj"))
                return try #require(Bundle(path: path)).localizedString(forKey: key, value: nil, table: nil)
            }
            #expect(try label("daily.action.answer", "nl") == "Reageren")
            #expect(try label("daily.action.reconnectShort", "en") == "Connect")
            #expect(try label("daily.action.reconnectShort", "es") == "Conectar")
            #expect(try label("daily.action.reconnectShort", "de") == "Verbinden")
        }

        /// Contrast of an ink over the pair's fill, the fill itself laid over
        /// the card it stands on.
        private func labelContrast(isPrimary: Bool, style: UIUserInterfaceStyle) -> Double {
            let traits = UITraitCollection(userInterfaceStyle: style)
            func rgba(_ color: Color) -> [CGFloat] {
                var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
                UIColor(color).resolvedColor(with: traits).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
                return [red, green, blue, alpha]
            }
            let card = rgba(HLSurface.secondary)
            let fill = rgba(isPrimary ? HLCompactActionPair.primaryFill : HLCompactActionPair.secondaryFill)
            let ink = rgba(HLCompactActionPair.labelInk(isPrimary: isPrimary))
            // The fill over the card, then the ink (opaque in both schemes) on it.
            let mixed = (0 ..< 3).map { fill[3] * fill[$0] + (1 - fill[3]) * card[$0] }
            return HLContrastClamp.contrastRatio(
                foreground: UIColor(red: ink[0], green: ink[1], blue: ink[2], alpha: 1),
                background: UIColor(red: mixed[0], green: mixed[1], blue: mixed[2], alpha: 1)
            )
        }

        @Test(
            "both labels of the pair keep 4.5:1 on their fills, and the two fills differ, light and dark",
            arguments: [UIUserInterfaceStyle.light, .dark]
        )
        func pairContrast(style: UIUserInterfaceStyle) {
            let primary = labelContrast(isPrimary: true, style: style)
            let secondary = labelContrast(isPrimary: false, style: style)
            #expect(primary >= 4.5, "the main label stands at \(primary):1")
            #expect(secondary >= 4.5, "the secondary label stands at \(secondary):1")
            // The main button is the stronger of the two: deeper fill, stronger ink.
            #expect(primary != secondary)
            #expect(HLCompactActionPair.tintOpacity >= 0.22 && HLCompactActionPair.tintOpacity <= 0.24)
        }

        @Test("every button of every row has one fixed width, a 32 pt face and a 44 pt tap height")
        func askButtons() throws {
            #expect(HLCompactActionPair.buttonWidth == 76)
            #expect(HLCompactActionPair.pairWidth() == 76 * 2 + HLLayout.buttonGap)
            #expect(HLCompactActionPair.pairWidth(hasSecondary: false) == 76)
            #expect(HLCompactActionPair.labelFits(width: 68))
            #expect(!HLCompactActionPair.labelFits(width: 68.4))
            #expect(HLCompactActionPair.baseVisualHeight == 32)
            #expect(HLCompactActionPair.hitHeight == 44)
            #expect(HLCompactActionPair.cornerRadius == 8)
            // The state line is the server's text, as delivered.
            let asks = try Fx.asks(Fx.asksJSON)
            #expect(TodayAsksPresentation.meta(asks[0]) == asks[0].body)
        }
    }

#endif
