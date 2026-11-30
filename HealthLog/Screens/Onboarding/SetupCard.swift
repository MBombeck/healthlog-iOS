import SwiftUI

/// **"Finish setting up"**: the rows the setup left open, each leading to
/// where it is done (server 1.50.0, #203). The server detects every row
/// from its domain, so a row completes however it was done. Settled rows
/// fold away behind "Show the done ones"; "Hide this card" is kept on the
/// server and holds on every device.
///
/// A plain view: the host hands in the rows and takes the taps.
struct SetupCard: View {
    let rows: [SetupTaskPresentation]
    var isHiding = false
    var hideFailure: SetupStore.DismissFailure?
    let onOpen: (SetupTaskPresentation) -> Void
    let onHide: () -> Void

    @State private var showsDone = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var doneCount: Int {
        Self.doneCount(rows)
    }

    var body: some View {
        VStack(spacing: HLSpace.xs) {
            HLCard("setup.card.title", layout: .rows, trailing: {
                Text("setup.card.progress \(doneCount) \(rows.count)")
                    .hlText(.note)
                    .accessibilityIdentifier("setup.card.progress")
            }, content: {
                ForEach(Self.visibleRows(rows, showsDone: showsDone)) { row in
                    HLRowButton(action: { onOpen(row) }, label: {
                        HLRow(
                            title: Text(verbatim: row.title),
                            detail: row.detail.map { Text(verbatim: $0) },
                            value: Self.showsValueAsText(row.tone) ? Text(verbatim: row.value) : nil,
                            status: Self.status(for: row),
                            accessory: .chevron
                        ) {
                            HLRowGlyph(symbol: row.symbol)
                        }
                    })
                    .accessibilityIdentifier("setup.card.task.\(row.id)")
                }
            })
            if let hideFailure {
                Text(Self.message(for: hideFailure))
                    .hlText(.note)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("setup.card.hideFailure")
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: HLLayout.buttonGap) { links }
                VStack(spacing: 0) { links }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("setup.card")
    }

    @ViewBuilder
    private var links: some View {
        if doneCount > 0 {
            HLLinkButton(
                showsDone ? Text("setup.card.hideDone") : Text("setup.card.showDone \(doneCount)"),
                isExpanded: showsDone
            ) {
                withAnimation(reduceMotion ? nil : HLMotion.spring) { showsDone.toggle() }
            }
            .accessibilityIdentifier("setup.card.toggleDone")
        }
        HLLinkButton("setup.card.hide", action: onHide)
            .disabled(isHiding)
            .accessibilityIdentifier("setup.card.hide")
    }

    // MARK: - Pure

    static func doneCount(_ rows: [SetupTaskPresentation]) -> Int {
        rows.count(where: \.isSettled)
    }

    /// Open rows always; settled ones once unfolded. The server's order holds.
    static func visibleRows(_ rows: [SetupTaskPresentation], showsDone: Bool) -> [SetupTaskPresentation] {
        showsDone ? rows : rows.filter { !$0.isSettled }
    }

    /// A value or a to-do is text in the foreground; a waiting row and a
    /// warning are a status word, the warning with its symbol.
    static func showsValueAsText(_ tone: SetupTaskPresentation.Tone) -> Bool {
        tone == .settled || tone == .due
    }

    static func status(for row: SetupTaskPresentation) -> HLRowStatus? {
        switch row.tone {
        case .settled, .due: nil
        case .open: HLRowStatus(row.value)
        case .warning: HLRowStatus(row.value, icon: "exclamationmark.triangle.fill", tone: .warning)
        }
    }

    static func message(for failure: SetupStore.DismissFailure) -> LocalizedStringKey {
        switch failure {
        case .demo: "setup.card.hide.demo"
        case .failed: "setup.card.hide.failed"
        }
    }
}
