@testable import HealthLog
import SwiftUI
import Testing

extension E2BuildingBlockTests {
    /// Line height of the fact row roles (15 pt at "Large"), which both bars
    /// use for their label and value inside a card.
    private func factLine(at typeSize: DynamicTypeSize) -> CGFloat {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(typeSize))
        return UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: traits).lineHeight
    }

    @Test("the compliance bar stacks its rate under the label at the accessibility sizes")
    func complianceBarStacks() throws {
        #expect(HLComplianceBar.stacks(at: .accessibility1))
        #expect(!HLComplianceBar.stacks(at: .xxxLarge))
        let typeSize = DynamicTypeSize.accessibility3
        let bar = try DesignContractMeasure.size(of: HLComplianceBar(label: "7 days", rate: 92), typeSize: typeSize)
        #expect(bar.height >= 2 * factLine(at: typeSize), "label and rate stand on two lines")
    }

    @Test("the bar without a rate is as tall as the finished one", arguments: [DynamicTypeSize.large, .accessibility3])
    func complianceBarPlaceholderKeepsTheHeight(typeSize: DynamicTypeSize) throws {
        let label = "30-Tage-Therapietreue"
        let waiting = try DesignContractMeasure.size(of: HLComplianceBar(label: label, rate: nil), typeSize: typeSize)
        let finished = try DesignContractMeasure.size(of: HLComplianceBar(label: label, rate: 92), typeSize: typeSize)
        #expect(waiting.height == finished.height)
    }

    @Test("the in-range rail keeps its whole title at the accessibility sizes")
    func rangeBandStacks() throws {
        #expect(RangeBandRow.stacks(at: .accessibility1))
        #expect(!RangeBandRow.stacks(at: .xxxLarge))
        let typeSize = DynamicTypeSize.accessibility3
        let long = RangeBandRow(share: 84, window: "the last ninety days with a measurement")
        let row = try DesignContractMeasure.size(of: long, typeSize: typeSize)
        let short = try DesignContractMeasure.size(of: RangeBandRow(share: 84), typeSize: typeSize)
        #expect(short.height >= 2 * factLine(at: typeSize), "title and share stand on two lines")
        #expect(row.height > short.height, "a long title wraps instead of being cut")
    }

    @Test("both bars set their label and value in the roles of the fact rows around them")
    func barsUseFactRoles() throws {
        let card = RangeBandRow.roles(for: .share(pct: 84, window: "90 T"))
        #expect(card.title == HLFactRow.labelRole)
        #expect(card.share == HLFactRow.valueRole)
        #expect(HLFactRow.labelRole == .rowTitle)
        #expect(HLFactRow.valueRole == .rowValue)
        #expect(!card.tonedShare, "in a card the rail carries the tone, the number is a fact value")
        let band = RangeBand(lowerLabel: "71", upperLabel: "74", unit: "kg", pctInRange: 88)
        let tile = RangeBandRow.roles(for: .band(band))
        #expect(tile.title == .rowSubtitle, "on a tile the rail is the 12 pt meta line")
        #expect(tile.share == .rowStatus)

        // One line of label and rate is as tall as a fact row, at the default
        // size and at an accessibility size.
        for typeSize in [DynamicTypeSize.large, .accessibility3] {
            let fact = try DesignContractMeasure.size(
                of: HLFactRow(label: Text(verbatim: "Letzte Einnahme"), value: Text(verbatim: "08:05")),
                typeSize: typeSize
            )
            let bar = try DesignContractMeasure.size(
                of: HLComplianceBar(label: "30-Tage-Therapietreue", rate: 92), typeSize: typeSize
            )
            let rail = try DesignContractMeasure.size(of: RangeBandRow(share: 84, window: "90 T"), typeSize: typeSize)
            #expect(bar.height >= fact.height, "the compliance line is a fact row plus its track at \(typeSize)")
            #expect(rail.height >= fact.height, "the in-range line is a fact row plus its rail at \(typeSize)")
        }
    }
}
