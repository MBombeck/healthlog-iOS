import SwiftUI

/// The progress display of the setup flow: one bar per segment the server
/// pinned, so the count never changes during a flow. A segment with several
/// screens fills a part per screen.
struct SetupSegmentBar: View {
    let segments: [SetupFlowPlan.SegmentProgress]
    /// The 1-based position of the current segment, spoken with the count.
    let position: Int

    var body: some View {
        HStack(spacing: HLSpace.xs) {
            ForEach(segments) { segment in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(HLColor.surface)
                    Capsule()
                        .fill(HLText.primary)
                        .scaleEffect(x: segment.fraction, anchor: .leading)
                        .hlAnimation(.spring(response: 0.3, dampingFraction: 0.85), value: segment.fraction)
                }
                .clipShape(.capsule)
            }
        }
        .frame(height: HLSpace.xs)
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("setup.progress")
        .accessibilityLabel(Text("setup.progress.label"))
        .accessibilityValue(Text("setup.progress.value \(position) \(segments.count)"))
    }
}
