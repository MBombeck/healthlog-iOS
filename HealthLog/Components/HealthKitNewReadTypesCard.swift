import SwiftUI

/// The one-time row on Home that explains the new Apple Health types before
/// iOS asks for them.
///
/// Up to 1.4 a read type that joined later (RMSSD, waist) was asked on the next
/// foreground, straight into the system sheet. Five at once, after an update,
/// would be exactly the unexplained surprise HIG warns about. So later types
/// are "announced" (`HKReadinessStore.LateReadType.announced`): the foreground
/// path leaves them alone and this row says what is new. "Continue" opens the
/// one system sheet; "Not now" and the swipe set it aside for good. The Apple
/// Health settings page keeps a quiet way back while iOS still calls the types
/// unanswered (`AppleHealthNewReadTypesLink`).
///
/// Shown only to someone who went through the HealthKit sheet before and whose
/// server stores the types; a new install gets them in the onboarding sheet.
/// It is a row of the ask card (``TodayAsksCard``).
struct HealthKitNewReadTypesCard: View {
    /// The announced types still open, read by the screen (``NewHealthTypesRead``).
    @Binding var pending: [String]
    @Environment(HKReadinessStore.self) private var readiness
    @State private var isRequesting = false

    var body: some View {
        // The connect banner owns a person who is not connected at all; its
        // sheet asks for these types too.
        if !pending.isEmpty, !(readiness.state.shouldShowBanner && !readiness.isConnected) {
            TodayAsksCard(
                asks: [Self.ask(for: pending)],
                pendingKeys: isRequesting ? [Self.itemKey] : [],
                group: .notice
            ) { _, action in
                Task {
                    isRequesting = true
                    if case .later = TodayAskRoute.resolve(action) {
                        await readiness.declineAnnouncedReadTypes()
                    } else {
                        await readiness.requestAnnouncedReadAuthorization()
                    }
                    isRequesting = false
                    pending = await readiness.pendingAnnouncedReadTypes()
                }
            }
        }
    }

    static let itemKey = "health_new_types"

    static func ask(for pending: [String]) -> DailyAsk {
        DailyAsk(
            kind: itemKey,
            tier: "due",
            itemKey: itemKey,
            title: String(localized: "healthkit.newTypes.title"),
            body: body(for: pending),
            actions: [
                .init(labelKey: "healthkit.newTypes.continue", intent: "health.newTypes", href: nil),
                .init(labelKey: "healthkit.newTypes.notNow", intent: TodayAskRoute.laterPrefix + itemKey, href: nil)
            ]
        )
    }

    /// The explanation, naming exactly the types iOS will list, with the
    /// transparency page's names. Waist is asked for writing, so it says that
    /// HealthLog enters it in Apple Health; reading it is years old.
    static func body(for pending: [String]) -> String {
        let read = pending.filter { $0 != HKReadinessStore.waistIdentifier }
        let names = HealthAccessTypeNaming.groupedDisplayNames(for: read).formatted(.list(type: .and))
        if read.isEmpty { return String(localized: "healthkit.newTypes.body.waist") }
        return read.count == pending.count
            ? String(localized: "healthkit.newTypes.body \(names)")
            : String(localized: "healthkit.newTypes.body.withWaist \(names)")
    }
}

/// Reads the announced types that are still open, for the row on Home and the
/// link in the settings. It hangs on a view that is always there: both draw
/// nothing until the answer is in, and a `.task` on an empty view never runs.
struct NewHealthTypesRead: ViewModifier {
    @Binding var pending: [String]
    var isEnabled = true
    /// The settings link stays a way back after "Not now".
    var ignoringFlags = false
    @Environment(HKReadinessStore.self) private var readiness: HKReadinessStore?

    func body(content: Content) -> some View {
        content.task(id: readiness?.state) {
            guard isEnabled, let readiness else { return }
            #if DEBUG
                // A hermetic boot shows the types only where a test asks for them.
                if HermeticUITestSupport.isActive {
                    if ProcessInfo.processInfo.arguments.contains("-uitest-health-new-types") {
                        pending = Self.hermeticTypes
                    }
                    return
                }
            #endif
            pending = await readiness.pendingAnnouncedReadTypes(ignoringFlags: ignoringFlags)
        }
    }

    #if DEBUG
        private static let hermeticTypes = ["HKQuantityTypeIdentifierWaistCircumference"] + HealthKitWorkoutDistanceTypes.identifiers
    #endif
}
