// App-target symbols (the Home views) aren't in the SPM library; skip under
// the SPM test build.
#if !SWIFT_PACKAGE

    @testable import HealthLog
    import SwiftUI
    import Testing
    import UIKit

    /// **One room from heading to content in every card of the start page**
    /// (Alex, 28 Nov 2026): "Gesundheitsscore" stood much further from its
    /// sentence than "Letzte Nacht" from its line, because the sentence sat
    /// in the middle of the ring's height. The rule is one token,
    /// ``HLLayout/homeCardHeadingGap``, carried by ``HLHomeCardStack``.
    ///
    /// The guard reads the rendered picture, not the code: each card is
    /// rendered alone, and in the column of its first letter the gap between
    /// the heading's last row of ink (its baseline) and the first row of ink
    /// under it is measured. Every heading and every first line in the
    /// fixtures starts with a flat capital, so no round letter's overshoot
    /// or ascender moves the measure.
    @MainActor
    @Suite("Start page cards: one gap from heading to content")
    struct HomeCardHeadingGapTests {
        private static let scale: CGFloat = 3
        /// The width of a card on a 402 pt phone.
        private static let cardWidth: CGFloat = 402 - 2 * HLLayout.pageMargin
        /// The column read: the first letter's left part, on the reading edge.
        private static let column: ClosedRange<CGFloat> = HLLayout.cardInset ... HLLayout.cardInset + 4

        private static func cards() throws -> [(String, AnyView)] {
            let morning = try HomeHeadsFixtures.morning()
            let digest = try HomeHeadsFixtures.digest()
            var cards: [(String, AnyView)] = [
                ("lead", AnyView(TodayMorningLeadCard(lead: morning.lead, digest: digest, onRingTap: {})))
            ]
            for card in morning.cards {
                cards.append((card.kind, AnyView(TodayMorningCard(card: card, onOpen: { _ in }))))
            }
            cards.append(("toDo", AnyView(TodayMorningToDoCard(
                title: TodayMorningPresentation.toDoTitle(morning),
                entries: HomeHeadsFixtures.toDoEntries(digest),
                canTakeDose: true,
                onCommand: { _ in }
            ))))
            return cards
        }

        /// The gap in points between the heading's baseline and the first
        /// ink under it, in the first letter's column.
        private static func gap(of view: some View, typeSize: DynamicTypeSize) throws -> CGFloat {
            let renderer = ImageRenderer(
                content: view
                    .frame(width: cardWidth)
                    .fixedSize(horizontal: false, vertical: true)
                    .dynamicTypeSize(typeSize)
                    .environment(\.colorScheme, .light)
            )
            renderer.scale = scale
            let image = try #require(renderer.uiImage?.cgImage, "the card did not render")
            let columns = image.width
            let rows = image.height
            var pixels = [UInt8](repeating: 0, count: columns * rows * 4)
            let context = try #require(CGContext(
                data: &pixels,
                width: columns,
                height: rows,
                bitsPerComponent: 8,
                bytesPerRow: columns * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(image, in: CGRect(x: 0, y: 0, width: columns, height: rows))
            func pixel(_ x: Int, _ y: Int) -> [Int] {
                let offset = (y * columns + x) * 4
                return [Int(pixels[offset]), Int(pixels[offset + 1]), Int(pixels[offset + 2])]
            }
            // The card's own surface, beside the content in the inset.
            let background = pixel(Int(HLLayout.cardInset / 2 * scale), rows / 2)
            let first = Int(column.lowerBound * scale)
            let last = Int(column.upperBound * scale)
            func hasInk(_ y: Int) -> Bool {
                (first ... last).contains { x in
                    let p = pixel(x, y)
                    return zip(p, background).map { abs($0 - $1) }.reduce(0, +) > 120
                }
            }
            let top = Int(HLLayout.cardInset * scale) - 1
            let headingStart = try #require((top ..< rows).first(where: hasInk), "no heading")
            let headingEnd = try #require((headingStart ..< rows).first { !hasInk($0) }, "the heading runs out")
            let contentStart = try #require((headingEnd ..< rows).first(where: hasInk), "no content under the heading")
            return CGFloat(contentStart - headingEnd) / scale
        }

        @Test("every morning card has the same gap from heading to its first content", arguments: [
            DynamicTypeSize.large, .xxxLarge
        ])
        func oneGap(typeSize: DynamicTypeSize) throws {
            let gaps = try Self.cards().map { name, card in try (name, Self.gap(of: card, typeSize: typeSize)) }
            #expect(gaps.count == 4)
            let reference = try #require(gaps.first).1
            for (name, gap) in gaps {
                // One point: the first glyph's ink, not the layout, at the
                // largest text size (3 px at the test scale).
                #expect(abs(gap - reference) <= 1.0, "\(name): \(gap) pt, the lead card \(reference) pt")
            }
            // The gap is the token plus the room between a line's baseline and
            // a capital's top: never the half of a ring.
            #expect(reference > HLLayout.homeCardHeadingGap)
            #expect(reference < HLLayout.homeCardHeadingGap * 2)
        }

        @Test("the start page's heading is 17 pt semibold in the content ink, never smaller than the text under it")
        func headingRole() {
            let spec = HLTextRole.homeCardTitle.spec
            #expect(spec.style == .headline)
            #expect(spec.weight == .semibold)
            #expect(spec.tone == .primary)
            #expect(spec.after == HLLayout.homeCardHeadingGap)
            let traits = UITraitCollection(preferredContentSizeCategory: .large)
            let heading = UIFont.preferredFont(forTextStyle: .headline, compatibleWith: traits).pointSize
            for role in [HLTextRole.prose, .rowTitle, .note, .rowSubtitle, .rowValue] {
                let size = UIFont.preferredFont(forTextStyle: Self.uiStyle(role.spec.style), compatibleWith: traits).pointSize
                #expect(heading >= size, "\(role)")
            }
        }

        private static func uiStyle(_ style: Font.TextStyle) -> UIFont.TextStyle {
            switch style {
            case .headline: .headline
            case .subheadline: .subheadline
            case .footnote: .footnote
            case .caption: .caption1
            default: .body
            }
        }

        @Test("no card of the start page draws a symbol in its heading or its rows")
        func noSymbolsInHeadings() throws {
            let root = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            let files = [
                "HealthLog/Screens/Dashboard/TodayMorning.swift",
                "HealthLog/Screens/Dashboard/TodayToDo.swift",
                "HealthLog/Screens/Dashboard/TodayAsksCard.swift",
                "HealthLog/Screens/Dashboard/ComplianceRingCard.swift",
                "HealthLog/Screens/Dashboard/DashboardScreen+Sections.swift"
            ]
            for file in files {
                let source = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
                #expect(!source.contains("HLTileHeaderRow("), "\(file)")
                #expect(!source.contains("HLRowGlyph("), "\(file)")
                #expect(!source.contains("HLCompactRowGlyph("), "\(file)")
            }
        }
    }

#endif
