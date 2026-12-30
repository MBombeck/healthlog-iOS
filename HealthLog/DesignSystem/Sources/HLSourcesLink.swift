import SwiftUI

/// **1.0.3 (App Review 1.4.1) — the citation affordance.**
///
/// One calm caption control ("Sources" + `text.book.closed`) under a medical
/// statement. Tapping opens ``HLInfoSheet`` with the topic's method and
/// references (``HLInfoContent/sources(_:)``); inside a sheet's own stack it
/// pushes that page instead. Fail-closed: a topic with neither references nor
/// a methodology text renders nothing, so a surface can never show a dead
/// "Sources" button.
struct HLSourcesLink: View {
    enum Style {
        case caption
        /// **1.4.1** — the citation IS the caption. A status card's guideline
        /// name ("ESH 2023", "WHO 2000") already states the authority a
        /// classification rests on, so it becomes the control itself rather than
        /// growing a second "Sources" row underneath saying the same thing. The
        /// text is already localized by the caller (it comes from a catalog key
        /// the caller owns), hence `String` and `Text(verbatim:)`.
        case captionText(String)
    }

    let topic: MedicalSourceTopic
    var style: Style = .caption

    @State private var isPresented = false
    @Environment(\.hlInsideSheetStack) private var insideSheetStack

    nonisolated static func isRenderable(_ topic: MedicalSourceTopic) -> Bool {
        !MedicalSourceCatalog.sources(for: topic).isEmpty
            || !MedicalSourceCatalog.dynamicSources(for: topic).isEmpty
            || MedicalSourceCatalog.methodologyKey(for: topic) != nil
    }

    nonisolated static func identifier(for topic: MedicalSourceTopic) -> String {
        "sources.\(topic.accessibilitySuffix)"
    }

    var body: some View {
        if Self.isRenderable(topic) {
            if insideSheetStack {
                // Inside a sheet the page is pushed into the sheet's
                // own stack: never a second sheet on top of a sheet.
                NavigationLink {
                    HLInfoPage(content: .sources(topic))
                } label: {
                    label
                }
                .modifier(SourcesLinkTraits(topic: topic))
            } else {
                Button {
                    isPresented = true
                } label: {
                    label
                }
                .modifier(SourcesLinkTraits(topic: topic))
                .hlAnchored(isPresented: $isPresented) {
                    HLInfoSheet(content: .sources(topic))
                }
            }
        }
    }

    @ViewBuilder
    private var label: some View {
        switch style {
        case .caption:
            HStack(spacing: HLSpace.xxs) {
                Image(systemName: "text.book.closed")
                    .font(.hlCaption2)
                    .accessibilityHidden(true)
                Text("sources.link.label")
            }
            .font(.hlCaption)
            .foregroundStyle(HLText.secondary)
            .modifier(SourcesLinkHitArea())
        case let .captionText(text):
            HStack(spacing: HLSpace.xxs) {
                Text(verbatim: text)
                Image(systemName: "text.book.closed")
                    .font(.hlCaption2)
                    .accessibilityHidden(true)
            }
            .font(.hlCaption)
            .foregroundStyle(HLText.tertiary)
            .modifier(SourcesLinkHitArea())
        }
    }
}

/// Style, label and identifier of the citation control, the same whether it
/// presents or pushes.
private struct SourcesLinkTraits: ViewModifier {
    let topic: MedicalSourceTopic

    func body(content: Content) -> some View {
        content
            .buttonStyle(.plain)
            .accessibilityLabel(Text("sources.link.a11y"))
            .accessibilityIdentifier(HLSourcesLink.identifier(for: topic))
    }
}

/// The caption keeps its own height in the card, so the card's foot is not
/// 16 pt deeper than its head; the tap area still reaches the 44 pt minimum
/// around it.
private struct SourcesLinkHitArea: ViewModifier {
    /// Padding above and below the caption line.
    static let padding: CGFloat = HLSpace.xs
    /// How far the tap area reaches past the padded line on each side.
    static let reach: CGFloat = HLSpace.md

    func body(content: Content) -> some View {
        content
            .padding(.vertical, Self.padding)
            .contentShape(Rectangle().inset(by: -Self.reach))
    }
}
