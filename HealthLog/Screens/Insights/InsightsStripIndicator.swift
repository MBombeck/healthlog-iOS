import SwiftUI

// MARK: - Where the pager stands, for the strip's indicator

/// **The pager's position as a fraction of pages, read by the strip's
/// indicator alone.**
///
/// The paged scroll view reports its offset here on every frame of a swipe
/// (`2.4` is four tenths of the way from the third page to the fourth). Only
/// ``InsightsStripIndicator`` observes it, so a frame of a swipe runs that one
/// small view: not the strip, not a page, not the container.
@MainActor
@Observable
final class InsightsStripIndicatorModel {
    /// The fractional page index; `nil` until the pager has reported once,
    /// when the indicator stands on the selection.
    private(set) var progress: Double?
    /// Counts the jumps, so the indicator animates those changes and no
    /// other. No `withAnimation` here: this is written from the pager's
    /// scroll callback, and an animation started there rode along on the
    /// pager's own update and ran every built page.
    private(set) var jumps = 0

    /// Below this a report is rounding, not movement.
    nonisolated static let tolerance = 0.001
    /// From this distance on a change is a jump (a tap across the strip, a
    /// deep link), not a slide: the indicator then travels on its own.
    nonisolated static let jumpDistance = 1.5

    /// Whether a change from `old` to `new` is a jump the indicator animates
    /// itself. A slide is drawn frame by frame as reported.
    nonisolated static func isJump(from old: Double?, to new: Double) -> Bool {
        guard let old else { return false }
        return abs(new - old) >= jumpDistance
    }

    func report(_ new: Double) {
        if let progress, abs(new - progress) < Self.tolerance { return }
        if Self.isJump(from: progress, to: new) { jumps += 1 }
        progress = new
    }
}

// MARK: - Geometry of the strip, pure

/// The strip's two geometric decisions, without a view: where the indicator
/// stands for a pager position, and how far the strip scrolls to keep the
/// chosen pill in view.
enum InsightsStripGeometry {
    /// How much of the neighbouring pill stays in view beside the chosen
    /// one, so the strip says there is more that way.
    static let peek: CGFloat = 44

    /// The strip entry (pill) each pager page belongs to: a page of a folded
    /// category belongs to the category's pill.
    static func entryIndexByPage(
        order: [InsightsTabSelection],
        entries: [InsightsStripEntry]
    ) -> [Int] {
        order.map { selection in
            let anchor = InsightsMetricTabStrip.scrollAnchor(forSelection: selection, in: entries)
            return entries.firstIndex { InsightsMetricTabStrip.scrollAnchor(for: $0) == anchor } ?? 0
        }
    }

    /// The indicator's frame at `progress` (a fractional page index): the
    /// frame of the page's pill, and between two pages the frame in between.
    /// Two pages of one category share a pill, so the indicator rests there.
    /// `nil` while a frame is not known yet.
    static func indicatorFrame(progress: Double, entryIndexByPage: [Int], frames: [Int: CGRect]) -> CGRect? {
        guard !entryIndexByPage.isEmpty else { return nil }
        let clamped = min(max(0, progress), Double(entryIndexByPage.count - 1))
        let lower = Int(clamped.rounded(.down))
        let upper = min(lower + 1, entryIndexByPage.count - 1)
        guard let from = frames[entryIndexByPage[lower]] else { return nil }
        guard let to = frames[entryIndexByPage[upper]] else { return from }
        let fraction = clamped - Double(lower)
        return CGRect(
            x: from.minX + (to.minX - from.minX) * fraction,
            y: from.minY + (to.minY - from.minY) * fraction,
            width: from.width + (to.width - from.width) * fraction,
            height: from.height + (to.height - from.height) * fraction
        )
    }

    /// The offset the strip scrolls to so the pill from `pillMinX` to
    /// `pillMaxX` (in the strip's content) stands in view with ``peek`` of
    /// room on each side. `nil` when it already does: the strip then stays
    /// where it is. Never past either end of the content.
    static func offsetToShow(
        pillMinX: CGFloat,
        pillMaxX: CGFloat,
        offset: CGFloat,
        viewport: CGFloat,
        content: CGFloat,
        peek: CGFloat = InsightsStripGeometry.peek
    ) -> CGFloat? {
        guard viewport > 0, content > viewport + 0.5 else { return nil }
        let maximum = content - viewport
        let wantedMin = pillMinX - peek
        let wantedMax = pillMaxX + peek
        var target = offset
        if wantedMax - wantedMin >= viewport {
            // A pill wider than the room: its middle in the middle.
            target = (pillMinX + pillMaxX - viewport) / 2
        } else if wantedMin < offset {
            target = wantedMin
        } else if wantedMax > offset + viewport {
            target = wantedMax - viewport
        }
        target = min(max(0, target), maximum)
        return abs(target - offset) < 0.5 ? nil : target
    }
}

/// What the strip last knew about its own scroll position and its pills.
/// A plain box, not observed: reading and writing it runs no view.
@MainActor
final class InsightsStripScrollState {
    var offset: CGFloat = 0
    var viewport: CGFloat = 0
    var content: CGFloat = 0
    /// The pills' frames in the strip's content, by entry index.
    var frames: [Int: CGRect] = [:]
}

// MARK: - The pill frames

/// The frames of the strip's pills, by entry index, for the indicator.
struct InsightsPillFrameKey: PreferenceKey {
    static var defaultValue: [Int: Anchor<CGRect>] {
        [:]
    }

    static func reduce(value: inout [Int: Anchor<CGRect>], nextValue: () -> [Int: Anchor<CGRect>]) {
        value.merge(nextValue()) { _, new in new }
    }
}

// MARK: - The label of a pill

/// The words of a pill (and the chevron of a category), in one colour. The
/// pill draws it in the quiet ink; the indicator draws it again in the
/// inverted ink where it covers the pill, so the two always line up.
struct InsightsPillLabel: View {
    let title: String
    var showsChevron = false
    let stripWidth: CGFloat
    let color: Color

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(spacing: HLSpace.xs) {
            Text(verbatim: title)
                // One line: a name of several words must not wrap inside the
                // capsule at a large text size and break the pills' height.
                .lineLimit(1)
                // At the largest sizes a long name is wider than the screen;
                // it shrinks into the strip instead.
                .minimumScaleFactor(
                    InsightsMetricTabStrip.pillTitleScale(isAccessibilitySize: dynamicTypeSize.isAccessibilitySize)
                )
                .modifier(InsightsPillTitleCap(width: InsightsMetricTabStrip.pillTitleMaxWidth(
                    stripWidth: stripWidth,
                    trailing: showsChevron ? HLSpace.xl : 0
                )))
            if showsChevron {
                Image(systemName: "chevron.down")
                    .font(.hlCaption.weight(.semibold))
            }
        }
        .font(.hlSubhead.weight(.semibold))
        .foregroundStyle(color)
    }
}

// MARK: - The indicator

/// **The one filled capsule of the strip.** It stands on the pill of the
/// page in view and travels with the pager: under the finger during a swipe,
/// on its own after a tap across the strip. Over the capsule the pills'
/// words stand again in the inverted ink, cut to the capsule, so a word is
/// legible at every point of the way.
///
/// Its own view, so a frame of a swipe runs this body and nothing else.
struct InsightsStripIndicator: View {
    struct Label: Equatable {
        let title: String
        let showsChevron: Bool
    }

    /// The pills' frames in the strip's content, by entry index.
    let frames: [Int: CGRect]
    let labels: [Label]
    let entryIndexByPage: [Int]
    /// The page of the selection, where the indicator stands until the
    /// pager has reported a position.
    let selectedPage: Int
    let stripWidth: CGFloat
    let model: InsightsStripIndicatorModel?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let progress = model?.progress ?? Double(selectedPage)
        if let frame = InsightsStripGeometry.indicatorFrame(
            progress: progress,
            entryIndexByPage: entryIndexByPage,
            frames: frames
        ) {
            ZStack(alignment: .topLeading) {
                Capsule(style: .continuous)
                    .fill(HLText.primary)
                    .frame(width: frame.width, height: frame.height)
                    .offset(x: frame.minX, y: frame.minY)
                invertedLabels
                    .mask(alignment: .topLeading) {
                        Capsule(style: .continuous)
                            .frame(width: frame.width, height: frame.height)
                            .offset(x: frame.minX, y: frame.minY)
                    }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            // A jump across the strip travels; a swipe is drawn as reported.
            .animation(reduceMotion ? nil : .snappy(duration: 0.28), value: model?.jumps ?? 0)
        }
    }

    private var invertedLabels: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(labels.enumerated()), id: \.offset) { index, label in
                if let frame = frames[index] {
                    InsightsPillLabel(
                        title: label.title,
                        showsChevron: label.showsChevron,
                        stripWidth: stripWidth,
                        color: HLSurface.primary
                    )
                    .frame(width: frame.width, height: frame.height)
                    .offset(x: frame.minX, y: frame.minY)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
