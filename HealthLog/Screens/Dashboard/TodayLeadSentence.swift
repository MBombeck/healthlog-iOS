import SwiftUI

/// **The day's sentence in the first card of Home** (the hero's lead, the
/// morning sentence). It stands whole: the card gives it every line it
/// needs (`lineLimit` nil), so it is never cut mid-thought.
/// Either way the sentence is a door: a tap opens the daily briefing on the
/// Insights overview, where the day is told in full (Alex, 28 Nov 2026).
/// At the accessibility sizes the card gives it every line it needs.
struct TodayLeadSentence: View {
    let text: String
    /// The lines the card gives the sentence; `nil` lets it wrap freely.
    let lineLimit: Int?
    let onOpenBriefing: () -> Void
    var accessibilityIdentifier = "dashboard.lead"

    var body: some View {
        Button(action: onOpenBriefing) {
            sentence
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .hlPressable()
        .accessibilityLabel(Text(verbatim: text))
        .accessibilityHint(Text("dashboard.lead.opensBriefing"))
        .accessibilityIdentifier(accessibilityIdentifier)
    }

    private var sentence: some View {
        // The card's lines, ending in "…" when the sentence runs longer:
        // the height never changes after the first frame, and the tap
        // leads to the whole day in the briefing.
        Text(verbatim: text)
            .hlText(.prose)
            .lineLimit(lineLimit)
            .truncationMode(.tail)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
