import SwiftUI

/// Archived-medications section host.
///
/// Head, counter, rows and button come from `CollapsedMedicationsSection`,
/// which the „Ausgeblendet“ section shares, so the two read as one pattern.
/// The line under each name says when the medication was archived, or that its
/// course has ended (server #1954: an ended course is no longer active).
struct ArchivedMedicationsSection: View {
    let medications: [Medication]
    @Binding var isExpanded: Bool
    let onUnarchive: (Medication) -> Void
    /// Opens a medication whose course has ended while its switch is still on
    /// (server #1954). Restoring would change nothing for it; its detail page
    /// is where a new course starts.
    let onOpen: (Medication) -> Void

    var body: some View {
        CollapsedMedicationsSection(
            title: "medications.section.archived.title",
            medications: medications,
            countAccessibilityLabel: Text("medications.section.archived.count_a11y \(medications.count)"),
            isExpanded: $isExpanded,
            detail: { med in
                Self.endedCourseOnly(med) ? MedicationCourseBadge.ended.title : med.archivedAt.map(relativeArchive) ?? med.shownDose
            },
            action: { med in
                Self.endedCourseOnly(med)
                    ? .init(
                        systemImage: "chevron.right",
                        accessibilityLabel: { "medications.archived.open_a11y \($0.name)" },
                        identifierPrefix: "medications.archived.open",
                        perform: onOpen
                    )
                    : .init(
                        systemImage: "arrow.uturn.backward.circle",
                        accessibilityLabel: { "Restore \($0.name)" },
                        identifierPrefix: "medications.archived.restore",
                        perform: onUnarchive
                    )
            }
        )
    }

    /// Inactive because its course has ended, whatever the switch says
    /// (#230): it reads Ended and opens, a restore would only resume a
    /// course that is over.
    static func endedCourseOnly(_ medication: Medication) -> Bool {
        medication.courseHasEnded
    }

    /// W-PERF-SWR (High) — shared formatter. `RelativeDateTimeFormatter` is
    /// heavyweight to allocate; building one PER ROW in `relativeArchive` was
    /// pure waste. Hoisted to a static configured once (`.full` units). L1 —
    /// the locale follows the app language (it was pinned to `de_DE`, so the
    /// English UI read "Archiviert vor 3 Tagen").
    static let archiveRelativeFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        f.locale = Locale.current
        return f
    }()

    /// Pure relative-archive label reusing the shared formatter — exposed so a
    /// unit test can assert output parity with a freshly-allocated formatter.
    /// MainActor-isolated (the View is, and `RelativeDateTimeFormatter` is not
    /// `Sendable`). `relativeArchive` is a thin `now`-injecting wrapper.
    static func relativeArchiveLabel(for date: Date, relativeTo reference: Date) -> String {
        let relative = archiveRelativeFormatter.localizedString(for: date, relativeTo: reference)
        return String(localized: "medications.archived.relative \(relative)")
    }

    private func relativeArchive(_ date: Date) -> String {
        Self.relativeArchiveLabel(for: date, relativeTo: .now)
    }
}
