import Observation
import SwiftUI

/// **The rating row of the night card** (server 1.51, #236): under a
/// hairline across the card, the five faces of the night shown. A tap shows
/// at once and saves (`PUT /api/sleep/rating`); a failed save falls back to
/// the stored rating and says so in one line. Tapping the chosen face again
/// keeps it. Removing a rating is deleting its reading in the measurement
/// list, as on the web; there is no way to clear it here.
struct SleepNightRatingRow: View {
    /// The night's wake day, the key it was read under.
    let dayKey: String
    /// The rating the server holds for the night, `nil` when unrated.
    let stored: Int?
    let model: SleepNightRatingModel
    /// `PUT /api/sleep/rating` for a night's day-key.
    let save: @Sendable (String, SleepRatingLevel) async throws -> SleepRatingSaveOutcome
    /// Puts a landed rating into the night on screen.
    let onSaved: @MainActor (String, SleepRatingLevel) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: HLSpace.md) {
            Divider()
            HLSleepRatingFaces(
                selection: model.shown(stored: stored, dayKey: dayKey),
                isEnabled: !model.isSaving
            ) { level in
                Task { await model.select(level, dayKey: dayKey, stored: stored, save: save, onSaved: onSaved) }
            }
            if let failure = model.failure(for: dayKey) {
                Text(verbatim: failure.message)
                    .hlText(.note)
                    .accessibilityIdentifier("sleep.rating.error")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sleep.night.rating")
    }
}

/// The rating of the night card, apart from the view: what the faces show,
/// the save, and the fall-back. One per screen; it follows the night shown.
@MainActor
@Observable
final class SleepNightRatingModel {
    /// The face tapped and on its way, with the night it belongs to.
    private(set) var pending: (dayKey: String, level: SleepRatingLevel)?
    private var lastFailure: (dayKey: String, failure: SleepRatingSaveFailure)?

    var isSaving: Bool {
        pending != nil
    }

    /// The face to show: the one on its way, else the stored one.
    func shown(stored: Int?, dayKey: String) -> SleepRatingLevel? {
        if let pending, pending.dayKey == dayKey { return pending.level }
        return stored.flatMap(SleepRatingLevel.init(rawValue:))
    }

    /// The line under the faces of `dayKey`, if its last save failed.
    func failure(for dayKey: String) -> SleepRatingSaveFailure? {
        lastFailure?.dayKey == dayKey ? lastFailure?.failure : nil
    }

    /// Shows `level` at once and saves it through `save`; a landed rating
    /// goes to `onSaved` before the face on its way gives way to it. The
    /// chosen face again changes nothing, and a second tap waits for the
    /// first. Returns whether the rating landed.
    @discardableResult
    func select(
        _ level: SleepRatingLevel,
        dayKey: String,
        stored: Int?,
        save: @Sendable (String, SleepRatingLevel) async throws -> SleepRatingSaveOutcome,
        onSaved: @MainActor (String, SleepRatingLevel) -> Void = { _, _ in }
    ) async -> Bool {
        guard pending == nil, shown(stored: stored, dayKey: dayKey) != level else { return false }
        pending = (dayKey, level)
        lastFailure = nil
        defer { pending = nil }
        do {
            _ = try await save(dayKey, level)
            onSaved(dayKey, level)
            return true
        } catch {
            lastFailure = (dayKey, SleepRatingSaveFailure(error))
            return false
        }
    }
}

/// Whether the night card shows the faces: the server lists
/// `sleep.night-rating` and the reader may write the record's measurements
/// (as on the web, `canWriteDomain("measurements")`).
enum SleepNightRatingGate {
    static func isShown(featureKeys: String?, active: AccountAccessEntry?) -> Bool {
        guard ServerFeatureKeys.isOpen(.sleepNightRating, in: featureKeys) else { return false }
        guard let active else { return true }
        return active.allows(section: .measurements, write: true)
    }
}
