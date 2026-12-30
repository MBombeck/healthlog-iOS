import SwiftUI

/// What a detail page shows while it has no record: the spinner until the read
/// has answered, "could not be loaded" with its retry when it failed, and "not
/// found" only once the server has said so. One block for every page that reads
/// its record itself, so none of them waits for ever or calls a record gone
/// that merely was not in the list.
struct RecordUnreadState: View {
    /// `nil` until the read has answered.
    let answer: RecordRefreshResult?
    let icon: String
    let goneTitle: LocalizedStringKey
    let goneIdentifier: String
    let retry: () async -> Void

    var body: some View {
        switch answer {
        case nil:
            HLInlineProgress()
                .hlStateFreeArea()
        case .failed:
            HLErrorState { await retry() }
                .hlStateFreeArea()
        case .read, .gone:
            HLEmptyState(icon: icon, title: goneTitle)
                .hlStateFreeArea()
                .accessibilityIdentifier(goneIdentifier)
        }
    }
}
