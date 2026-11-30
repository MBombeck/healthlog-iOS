@testable import HealthLog
import SwiftUI
import Testing

@Suite("HLProseBlock: running text in a card keeps to three lines")
@MainActor
struct HLProseBlockTests {
    private static let long = String(repeating: "Der Blutdruck lag diese Woche im Zielbereich. ", count: 12)

    private func proseLine(at typeSize: DynamicTypeSize) -> CGFloat {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(typeSize))
        return UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: traits).lineHeight
    }

    @Test("the link stands only where lines are held back")
    func holdsBack() {
        #expect(HLProseBlock.holdsBack(limited: 60, whole: 200))
        #expect(!HLProseBlock.holdsBack(limited: 60, whole: 60))
        #expect(!HLProseBlock.holdsBack(limited: 60, whole: 60.4), "rounding offers no empty unfold")
        #expect(!HLProseBlock.holdsBack(limited: 0, whole: 200), "nothing is offered before the first measure")
    }

    @Test(
        "a long text takes three lines of the prose role, at the default and at an accessibility size",
        arguments: [DynamicTypeSize.large, .accessibility3]
    )
    func longTextIsLimited(typeSize: DynamicTypeSize) throws {
        let line = proseLine(at: typeSize)
        let block = try DesignContractMeasure.size(of: HLProseBlock(Self.long), typeSize: typeSize)
        let whole = try DesignContractMeasure.size(
            of: Text(verbatim: Self.long).hlText(.prose).fixedSize(horizontal: false, vertical: true),
            typeSize: typeSize
        )
        #expect(block.height >= 3 * line - 1, "three lines are shown")
        // Three lines and, once measured, the 44 pt link; never the whole text.
        // SwiftUI rounds each line up to the pixel grid, so three lines run a
        // few tenths over UIFont's `lineHeight`; the slack covers that.
        #expect(block.height <= 3 * line + HLLinkButton.hitHeight + 6)
        #expect(block.height < whole.height)
    }

    @Test("a short text is as tall as its one line and carries no link")
    func shortTextHasNoLink() throws {
        let block = try DesignContractMeasure.size(of: HLProseBlock("Alles im Zielbereich."))
        #expect(block.height < 2 * proseLine(at: .large))
    }
}
