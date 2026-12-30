import Foundation
@testable import HealthLog
import SwiftUI
import Testing

/// A heading stands on one line (#204).
///
/// Every heading key of `HealthLogTests/Resources/HeadingKeys.json` is set in
/// the face of the place it stands in (``HLHeadingKind``) at the narrowest
/// window and the largest standard text size, in every app language, and
/// measured against the line it has there. One that would wrap or be cut
/// fails, unless the list accepts the cut for that language with a reason.
/// `scripts/l10n/heading-keys.py` keeps the list whole.
@MainActor
@Suite("Every heading fits one line at the narrowest window and xxxLarge")
struct HeadingFitTests {
    struct HeadingList: Decodable {
        let windowWidth: CGFloat
        let typeSize: String
        let headings: [String: [String]]
        let accepted: [AcceptedCut]
    }

    struct AcceptedCut: Decodable {
        let kind: String
        let key: String
        let languages: [String]
        let reason: String
    }

    private nonisolated static let languages = ["de", "en", "nl", "ko", "es", "ru", "zh-Hans"]
    private static let missing = "\u{0}missing"
    /// An accepted cut counts as outlived only when the heading fits with
    /// this much room to spare, so a font update of a point or two does not
    /// turn the list red.
    private static let staleCutMargin: CGFloat = 0.95

    private nonisolated static func load(file: String = #filePath) throws -> HeadingList {
        // <repo>/HealthLogTests/DesignSystem/HeadingFitTests.swift
        //   → <repo>/HealthLogTests/Resources/HeadingKeys.json
        let url = URL(fileURLWithPath: file)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources")
            .appendingPathComponent("HeadingKeys.json")
        return try JSONDecoder().decode(HeadingList.self, from: Data(contentsOf: url))
    }

    @Test("the list measures at the narrowest window and the largest one-line size")
    func listFollowsTheRule() throws {
        let list = try Self.load()
        #expect(list.windowWidth == HLHeadingKind.smallestWindowWidth)
        #expect(list.typeSize == "xxxLarge")
        #expect(HLHeadingLine.largestOneLineSize == .xxxLarge)
        #expect(Set(list.headings.keys) == Set(HLHeadingKind.allCases.map(\.rawValue)))
        #expect(list.headings.values.allSatisfy { !$0.isEmpty })
        for cut in list.accepted {
            #expect(!cut.reason.isEmpty && !cut.languages.isEmpty, "\(cut.key)")
            #expect(list.headings[cut.kind]?.contains(cut.key) == true, "\(cut.key) is not a listed \(cut.kind)")
        }
    }

    @Test("every listed heading fits its line", arguments: languages)
    func headingsFit(language: String) throws {
        let list = try Self.load()
        let path = try #require(Bundle.main.path(forResource: language, ofType: "lproj"))
        let bundle = try #require(Bundle(path: path))
        var wrapping: [String] = []
        var outlived: [String] = []
        for (kindName, keys) in list.headings.sorted(by: { $0.key < $1.key }) {
            let kind = try #require(HLHeadingKind(rawValue: kindName))
            let line = kind.availableWidth(in: list.windowWidth)
            for key in keys {
                let text = bundle.localizedString(forKey: key, value: Self.missing, table: nil)
                #expect(text != Self.missing, "\(key) has no \(language) value")
                let width = kind.naturalWidth(of: text, typeSize: .xxxLarge) * kind.minimumScale
                let accepted = list.accepted.contains {
                    $0.kind == kindName && $0.key == key && $0.languages.contains(language)
                }
                if width > line, !accepted {
                    wrapping.append("\(kindName) \(key): \"\(text)\" needs \(Int(width)) of \(Int(line)) pt")
                }
                if accepted, width <= line * Self.staleCutMargin {
                    outlived.append("\(kindName) \(key): \"\(text)\" fits now, drop the accepted cut")
                }
            }
        }
        #expect(wrapping.isEmpty, "\(language): shorten these headings\n\(wrapping.joined(separator: "\n"))")
        #expect(outlived.isEmpty, "\(language):\n\(outlived.joined(separator: "\n"))")
    }

    @Test("one line up to xxxLarge, wrapping in the accessibility sizes")
    func lineRule() {
        for size in DynamicTypeSize.allCases {
            #expect(HLHeadingLine.lineLimit(at: size) == (size.isAccessibilitySize ? nil : 1), "\(size)")
            #expect(HLHeadingLine.scale(at: size) == (size.isAccessibilitySize ? 1 : HLHeadingLine.minimumScale), "\(size)")
        }
    }

    @Test("the heading roles keep one line, names, labels and sentences do not")
    func headingRoles() {
        let headings = Set(HLTextRole.allCases.filter(\.isHeading))
        #expect(headings == [.pageTitle, .columnHeader, .areaHeader, .groupHeader, .cardTitle, .homeCardTitle])
    }

    @Test("a long heading stays one line high up to xxxLarge", arguments: [
        DynamicTypeSize.large, .xxxLarge
    ])
    func sectionHeaderStaysOneLine(typeSize: DynamicTypeSize) throws {
        let long = "Gezondheidsmeldingen van het apparaat en nog veel meer woorden"
        let short = try DesignContractMeasure.size(of: HLSectionHeader(verbatim: "Vitals", rank: .area), width: 320, typeSize: typeSize)
        let wide = try DesignContractMeasure.size(of: HLSectionHeader(verbatim: long, rank: .area), width: 320, typeSize: typeSize)
        Self.expectOneLine(wide, comparedWith: short)
    }

    @Test("a long page title stays one line high up to xxxLarge")
    func tabTitleStaysOneLine() throws {
        let short = try DesignContractMeasure.size(of: HLTabHeader("Puls"), width: 320, typeSize: .xxxLarge)
        let long = try DesignContractMeasure.size(
            of: HLTabHeader(LocalizedStringResource(String.LocalizationValue("Hinweis auf unregelmäßigen Rhythmus"))),
            width: 320,
            typeSize: .xxxLarge
        )
        Self.expectOneLine(long, comparedWith: short)
    }

    /// One line: never taller than the short heading's line. A heading that
    /// had to shrink to fit (`HLHeadingLine.minimumScale`) sets a smaller
    /// line, so it may be a little lower, never by a whole line.
    nonisolated static func expectOneLine(_ long: CGSize, comparedWith short: CGSize) {
        #expect(long.height <= short.height, "a second line opened: \(long.height) against \(short.height) pt")
        #expect(long.height > short.height * 0.75, "\(long.height) against \(short.height) pt")
    }
}
