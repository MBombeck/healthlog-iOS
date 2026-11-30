import SwiftUI

/// Dashboard footer entry point for layout customization.
///
/// The **web** dashboard header carries two persistent actions (a `+` quick-add
/// dropdown and a wrench "customize" shortcut). iOS deliberately keeps the
/// dashboard *top* clean — the operator flagged the old always-on
/// `slider.horizontal.3` toolbar button as "fürchterlich" (v0.10 R5), so it was
/// removed. This footer keeps customization as a calm, monochrome row
/// at the BOTTOM of the metrics area instead of the top chrome:
///
/// - **Dashboard anpassen** → pushes `DashboardCustomizationScreen` (the tile
///   visibility + order editor), previously only reachable via Settings or the
///   all-tiles-hidden empty-state escape hatch.
///
/// Rendered only when the dashboard actually has tiles — the empty states carry
/// their own (contextual) capture/customize CTAs, so this footer would be
/// redundant there.
///
/// "Log a symptom" no longer stands here (Alex, 28 Nov 2026): the "+" of the
/// tab bar offers the same entry, so Home has no second way to add something.
/// What stays is the one way to arrange the page from the page itself.
struct DashboardQuickActionsFooter: View {
    /// Pushes the dashboard-customization screen.
    let onShowCustomize: () -> Void

    var body: some View {
        // A menu row: it opens a settings page and shows no value, so it
        // keeps the chevron (Z2).
        HLCard(layout: .rows) {
            HLRowButton(action: onShowCustomize) {
                HLRow("Customize dashboard", accessory: .chevron) {
                    HLRowGlyph(symbol: "slider.horizontal.3")
                }
            }
            .accessibilityIdentifier("dashboard.quickAction.customize")
        }
    }
}

#Preview("DashboardQuickActionsFooter") {
    DashboardQuickActionsFooter(onShowCustomize: {})
        .padding()
        .background(HLSurface.primary)
}
