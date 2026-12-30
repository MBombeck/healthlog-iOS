@testable import HealthLog
import SwiftUI
import Testing

/// The metric page grows to the surface width (#347). Its pairs stand
/// side by side from two modules on and keep the canonical phone order below.
@MainActor
@Suite("Insights metric page columns")
struct InsightsMetricColumnsTests {
    nonisolated static let widths: [CGFloat] = [320, 440, 466, 540, 669, 744, 834, 1032, 1133, 1376]

    @Test("a pair with an empty side stacks")
    func emptySideStacks() {
        #expect(InsightsMetricColumns.columns(leading: true, trailing: true) == .pair)
        #expect(InsightsMetricColumns.columns(leading: false, trailing: true) == .single)
        #expect(InsightsMetricColumns.columns(leading: true, trailing: false) == .single)
        #expect(InsightsMetricColumns.columns(leading: false, trailing: false) == .single)
    }

    @Test("the phone and the closed Duo keep one column, every wider page has two", arguments: widths)
    func pairPerWidth(window: CGFloat) {
        let content = HLPage<EmptyView>.contentWidth(containerWidth: window, width: .surface)
        let columns = InsightsMetricColumns.columns(leading: true, trailing: true)
        let expected: HLPageColumns.Arrangement = window >= 669 ? .sideBySide : .stacked
        #expect(columns.arrangement(width: content) == expected)
        // From AX3 on the columns stack again.
        #expect(columns.arrangement(width: content, dynamicTypeSize: .accessibility3) == .stacked)
    }

    @Test("side by side each column is at least a module wide", arguments: widths.filter { $0 >= 669 })
    func columnsStayReadable(window: CGFloat) {
        let content = HLPage<EmptyView>.contentWidth(containerWidth: window, width: .surface)
        #expect(HLPageColumns.columnWidth(width: content) >= HLLayout.module)
    }

    @Test("the shorter column grows to the higher one's end, the higher one keeps its own height")
    func columnsEndEven() {
        // Blood pressure on a 13-inch iPad: the reading beside two rows of figures.
        #expect(HLPageColumnsLayout.filledHeight(natural: 170, row: 240, isLeading: true) == 240)
        #expect(HLPageColumnsLayout.filledHeight(natural: 240, row: 240, isLeading: true) == nil)
        #expect(HLPageColumnsLayout.filledHeight(natural: 0, row: 240, isLeading: true) == nil)
        // The figures' cells grow to twice their height at most.
        #expect(HLPageColumnsLayout.filledHeight(natural: 160, row: 300, isLeading: false) == 300)
        #expect(HLPageColumnsLayout.filledHeight(natural: 80, row: 300, isLeading: false) == nil)
    }

    @Test("a metric takes the surface width, the days of a watch notification a list's")
    func pageWidth() throws {
        #expect(InsightsMetricColumns.pageWidth(for: .bloodPressure) == .surface)
        #expect(InsightsMetricColumns.pageWidth(for: .sleep) == .surface)
        let event = try #require(MetricKind.allCases.first { $0.deviceEventType != nil })
        #expect(InsightsMetricColumns.pageWidth(for: event) == .readable)
    }

    @Test("the strip runs over the column of the page under it")
    func stripFollowsThePage() {
        #expect(InsightsStripLayout.width(pageWidth: 1376, page: .readable) == HLLayout.readableWidth + 2 * HLLayout.pageMargin)
        #expect(InsightsStripLayout.width(pageWidth: 1376, page: .surface) == HLLayout.surfaceMaxWidth + 2 * HLLayout.pageMargin)
        for page in [HLPageWidth.readable, .surface] {
            #expect(InsightsStripLayout.width(pageWidth: 402, page: page) == 402)
        }
    }

    @Test(
        "the chip strip ends a margin beyond the column, the same on both sides",
        arguments: [320, 440, 466, 540, 669, 744, 834, 1032, 1133, 1376] as [CGFloat]
    )
    func stripEndsBesideTheColumn(page: CGFloat) {
        let width = InsightsStripLayout.width(pageWidth: page)
        // Never wider than the page, never wider than column and margins.
        #expect(width <= page)
        #expect(width <= HLLayout.readableWidth + 2 * HLLayout.pageMargin)
        // Up to the column's width the strip runs from edge to edge.
        if page <= HLLayout.readableWidth + 2 * HLLayout.pageMargin {
            #expect(width == page)
        } else {
            // Centred: the room left and right of it is the same.
            let side = (page - width) / 2
            #expect(side * 2 + width == page)
        }
    }
}

#if !SWIFT_PACKAGE && canImport(UIKit)
    import UIKit

    /// The metric page's frame in a window: the head and the first pair
    /// share the page's outer edges, the pair in two equal columns.
    @MainActor
    @Suite("Insights metric page column, hosted", .serialized)
    struct InsightsMetricColumnsHostedTests {
        private static func block(_ height: CGFloat, _ store: @escaping (CGRect) -> Void) -> some View {
            Color.gray
                .frame(height: height)
                .frame(maxWidth: .infinity)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { store($0) }
        }

        @Observable
        final class Frames {
            var head: CGRect = .zero
            var hero: CGRect = .zero
            var stats: CGRect = .zero
        }

        @Test("the head spans the page, hero and statistics stand in two equal columns under it", arguments: [1032, 1376] as [CGFloat])
        func twoColumns(width: CGFloat) async throws {
            let frames = Frames()
            // The structure `InsightsMetricScreen.scrollBody` builds.
            let view = HLPage(width: .surface) {
                Self.block(60) { frames.head = $0 }
                HLPageColumnsContent(
                    columns: InsightsMetricColumns.columns(leading: true, trailing: true),
                    primary: Self.block(120) { frames.hero = $0 },
                    secondary: Self.block(80) { frames.stats = $0 }
                )
            }
            let host = UIHostingController(rootView: view)
            let scene = try #require(
                UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
                "the test host has no window scene"
            )
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: width, height: 900)
            window.rootViewController = host
            window.isHidden = false
            defer { window.isHidden = true }
            for _ in 0 ..< 4 {
                host.view.setNeedsLayout()
                host.view.layoutIfNeeded()
                try await Task.sleep(for: .milliseconds(150))
            }
            let content = HLPage<EmptyView>.contentWidth(containerWidth: width, width: .surface)
            let side = HLPage<EmptyView>.sideInset(containerWidth: width, width: .surface)
            let column = HLPageColumns.columnWidth(width: content)
            #expect(abs(frames.head.minX - side) <= 1 && abs(frames.head.width - content) <= 1)
            #expect(abs(frames.hero.minX - side) <= 1 && abs(frames.hero.width - column) <= 1)
            #expect(abs(frames.stats.maxX - (side + content)) <= 1 && abs(frames.stats.width - column) <= 1)
            #expect(abs(frames.hero.minY - frames.stats.minY) <= 1)
        }

        @Test("the latest reading and two rows of figures end at one height, and the card stays as it is alone")
        func columnsEndEven() async throws {
            let frames = Frames()
            let hero = HLReadingHero(number: "122/78", unit: "mmHg", date: Text(verbatim: "Mittwoch, 23. Dez., 07:30"))
            let cells = ["Min", "Ø", "Max", "Median"].map { HLStatCell(label: $0, value: "122", unit: "mmHg") }
            let view = HLPage(width: .surface) {
                HLPageColumnsContent(
                    columns: .pair,
                    primary: Group {
                        HLSectionHeader("Last measurement", rank: .area)
                        hero.layoutPriority(-1)
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames.hero = $0 }
                    },
                    secondary: HLStatGrid(sections: [
                        .init(title: "Systolic", cells: cells), .init(title: "Diastolic", cells: cells)
                    ])
                    .layoutPriority(-1)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames.stats = $0 },
                    endsEven: true
                )
            }
            let host = UIHostingController(rootView: view)
            let scene = try #require(
                UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
                "the test host has no window scene"
            )
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 1032, height: 900)
            window.rootViewController = host
            window.isHidden = false
            defer { window.isHidden = true }
            for _ in 0 ..< 4 {
                host.view.setNeedsLayout()
                host.view.layoutIfNeeded()
                try await Task.sleep(for: .milliseconds(150))
            }
            #expect(abs(frames.hero.maxY - frames.stats.maxY) <= 1)
            // It really grew: alone the card is lower.
            let alone = try DesignContractMeasure.size(of: hero, width: frames.hero.width)
            #expect(frames.hero.height > alone.height + 8)
        }
    }
#endif
