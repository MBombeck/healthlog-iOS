import SwiftUI

/// What belongs to the day, under the medication cards on a wide page (dev
/// #380): today's doses in the order of the clock and how regularly the last
/// weeks went. On a phone the cards fill the page and this draws nothing;
/// today's doses are on the start page and the weeks in Insights there.
///
/// Both blocks are the ones of those places (``TodayDosesCard``,
/// ``ComplianceHeatmapSection``) over data the page has read anyway.
struct MedicationsDaySection: View {
    /// The medications this page shows; a hidden one stays hidden here too.
    let medications: [Medication]
    let onMark: (AnstehendeEinnahmenSheet.SheetRow) -> Void

    @Environment(MedicationsStore.self) private var store
    @Environment(SettingsStore.self) private var settingsStore: SettingsStore?
    @Environment(\.hlPageContentWidth) private var pageWidth
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// Whether the page is wide enough: two modules, as its card grid.
    nonisolated static func stands(pageWidth: CGFloat?, dynamicTypeSize: DynamicTypeSize) -> Bool {
        guard let pageWidth else { return false }
        return HLLayout.stage(width: pageWidth, dynamicTypeSize: dynamicTypeSize) >= .pair
    }

    /// The day in the order of the clock, done or not.
    nonisolated static func timeline(_ rows: [AnstehendeEinnahmenSheet.SheetRow]) -> [AnstehendeEinnahmenSheet.SheetRow] {
        rows.sorted { $0.intake.scheduledAt < $1.intake.scheduledAt }
    }

    var body: some View {
        if Self.stands(pageWidth: pageWidth, dynamicTypeSize: dynamicTypeSize) {
            let rows = Self.timeline(AnstehendeEinnahmenSheet.makeSnapshot(
                todayIntakes: store.derivedTodayIntakes,
                medications: medications,
                earlier: store.openDosesOverMidnight(),
                now: .now
            ).rows)
            HLPageFlow {
                Group {
                    if !rows.isEmpty {
                        HLSectionHeader("Today")
                        VStack(alignment: .leading, spacing: HLLayout.sectionGapAfter) {
                            // Why the doses below are neutral and none reads
                            // as overdue.
                            if let asOf = store.doseStateAsOfLabel {
                                DoseStateAgeLine(asOf: asOf)
                                    .accessibilityIdentifier("medications.day.asOf")
                            }
                            TodayDosesCard(rows: rows, onMark: onMark)
                                .accessibilityIdentifier("medications.day.doses")
                        }
                    }
                }
                .hlPageColumn(.leading)
                Group {
                    if ComplianceHeatmapSection.hasEnoughHistory(in: store.compliance, now: .now) {
                        HLSectionHeader(ComplianceHeatmapSection.titleKey(settingsStore?.complianceHeatmapWeeks ?? .twelve))
                        HLCard {
                            ComplianceHeatmapSection(days: store.compliance, showsTitle: false)
                        }
                        .accessibilityIdentifier("medications.day.weeks")
                    }
                }
                .hlPageColumn(.trailing)
            }
        }
    }
}

/// Of when the doses below are, while the server has not confirmed them
/// (``MedicationsStore/doseStateAsOfLabel``): the line over today's doses in
/// the intake sheet and on the medications page.
struct DoseStateAgeLine: View {
    let asOf: String

    var body: some View {
        Text(verbatim: asOf)
            .hlText(.factLabel)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
