import SwiftUI

// **One block of a page that is on its way or did not arrive** (#252).
// The card and its heading stay; only the block inside them changes. A whole
// page takes ``HLStateContainer``, a list ``HLAsyncListScreen``, a small part
// of a card ``HLInlineProgress``.

/// The placeholder of a block: the height of what comes, so nothing moves
/// when it arrives.
struct HLBlockLoading: View {
    private enum Form {
        case plot(CGFloat)
        case rows(Int)
    }

    private let form: Form

    /// A chart or a trace; the height is the plot's own (``HLChartStyle``).
    init(height: CGFloat) {
        form = .plot(height)
    }

    /// Rows of a card or of a list section.
    init(rows: Int) {
        form = .rows(rows)
    }

    var body: some View {
        Group {
            switch form {
            case let .plot(height):
                HLSkeleton(.rect, height: height, cornerRadius: HLRadius.sm)
            case let .rows(count):
                VStack(spacing: HLSpace.xs) {
                    ForEach(0 ..< count, id: \.self) { _ in
                        HLSkeletonRow()
                            .frame(minHeight: HLLayout.rowMinHeight)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Loading"))
    }
}

/// A block that could not be loaded: one sentence and the link that tries
/// again. The sentence names what is missing, never why.
struct HLBlockFailure: View {
    private let message: LocalizedStringKey
    private let retryIdentifier: String?
    private let retry: () async -> Void

    init(
        _ message: LocalizedStringKey = "async.list.error.title",
        retryIdentifier: String? = nil,
        retry: @escaping () async -> Void
    ) {
        self.message = message
        self.retryIdentifier = retryIdentifier
        self.retry = retry
    }

    var body: some View {
        VStack(alignment: .leading, spacing: HLSpace.sm) {
            HLEmptyNote(message)
            HLLinkButton(HLControlWord.retry.key, systemImage: "arrow.clockwise", alignment: .leading) {
                Task { await retry() }
            }
            .accessibilityIdentifier(retryIdentifier ?? "hl.block.retry")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

#Preview("HLBlockState") {
    HLPage {
        HLCard("Overview") { HLBlockLoading(rows: 2) }
        HLCard("Trend") { HLBlockLoading(height: 120) }
        HLCard("Trend") { HLBlockFailure {} }
    }
}
