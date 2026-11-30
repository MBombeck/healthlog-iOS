import Foundation

/// `computedAt` on a `stats:` row of `POST /api/measurements/batch` (server
/// 1.49.0, contract part 1, 2.4): the instant this device summed the day.
///
/// The server keeps the row with the later `computedAt` and answers an older
/// one `skipped` with `stale`. Without the field every post overwrites, so
/// with an iPhone and an iPad on one account the last post won, not the newer
/// total.
///
/// The instant is taken before the HealthKit query starts, never after it:
/// a sum can only hold samples that existed when it was read, so the earlier
/// stamp is the one that cannot claim to be newer than it is.
///
/// Sent only while `GET /api/version` lists the capability
/// `measurement.stats-computed-at` (server release head `220b343b1`): an
/// older server validates the row strictly and refuses the whole batch over
/// an unknown key. A server without the key gets the row without the field
/// and overwrites as before.
enum HealthKitStatsComputedAt {
    static let capability = "measurement.stats-computed-at"

    static func isSent(defaults: UserDefaults = .standard) -> Bool {
        KnownServerVersion.hasCapability(capability, defaults: defaults)
    }

    /// `entry` with `computedAt` when it is a `stats:` row and the server
    /// takes the field; without it otherwise, also when it carried one (a row
    /// kept from a server that took it must not reach one that does not).
    static func stamp(
        _ entry: HealthKitBatchEntryDTO,
        computedAt: Date?,
        defaults: UserDefaults = .standard
    ) -> HealthKitBatchEntryDTO {
        guard entry.externalId.hasPrefix(MeasurementBatchAcceptance.stableStatIdentityPrefix),
              isSent(defaults: defaults),
              let computedAt else
        {
            return entry.computedAt == nil ? entry : entry.withComputedAt(nil)
        }
        return entry.withComputedAt(computedAt)
    }

    /// For a row offered again from the skip register: its own stamp stays
    /// while the server takes the field, and goes otherwise.
    static func gated(_ entry: HealthKitBatchEntryDTO, defaults: UserDefaults = .standard) -> HealthKitBatchEntryDTO {
        stamp(entry, computedAt: entry.computedAt, defaults: defaults)
    }
}
