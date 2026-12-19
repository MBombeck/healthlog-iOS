import SwiftUI

/// **Last night's five faces, behind the ask's "Rate"** (`sleep.rate`, server
/// 1.51, #236). As on the web: the title "Last night", the faces of the
/// night card, one tap saves and closes. While the rating is on its way the
/// faces wait; a failed save keeps the sheet open, lets go of the face and
/// says why in one line.
struct SleepRatingAskSheet: View {
    /// Saves the level for last night. `nil` when it landed, else why not.
    let onRate: @MainActor (SleepRatingLevel) async -> SleepRatingSaveFailure?

    @Environment(\.dismiss) private var dismiss
    @State private var pending: SleepRatingLevel?
    @State private var failure: SleepRatingSaveFailure?
    /// The measured height of the faces and the line under them.
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        HLSheetScaffold(
            "sleep.rating.lastNight",
            size: .fitted(height: Self.sheetHeight(content: contentHeight)),
            isBusy: pending != nil
        ) {
            VStack(alignment: .leading, spacing: HLSpace.md) {
                HLSleepRatingFaces(selection: pending, isEnabled: pending == nil) { level in
                    Task { await rate(level) }
                }
                if let failure {
                    Text(verbatim: failure.message)
                        .hlText(.note)
                        .accessibilityIdentifier("sleep.rating.error")
                }
            }
            .padding(HLLayout.pageInsets)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .accessibilityIdentifier("sleep.rating.askSheet")
    }

    private func rate(_ level: SleepRatingLevel) async {
        pending = level
        failure = nil
        if let failed = await onRate(level) {
            failure = failed
            pending = nil
        } else {
            dismiss()
        }
    }

    /// The sheet as tall as the faces, the bar above them included. Before
    /// the first measure: one row of faces with its insets.
    nonisolated static func sheetHeight(content: CGFloat) -> CGFloat {
        let faces = content > 0 ? content : HLHitTarget.minimum + 2 * HLSpace.lg
        return faces + HLSheet.barAllowance
    }
}
