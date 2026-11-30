import Foundation

/// Whether the server takes a plain `YYYY-MM-DD` for a date-only input the
/// person picked (an allergy onset, the sample day of a scanned lab report).
///
/// A server that lists ``ServerFeatureKey/recordsDateOnlyInput`` (1.50.0) takes
/// the picked day as its key (``CalendarDate/key(forPicked:calendar:)``) and
/// judges "not in the future" per calendar day in the profile's zone: today is
/// allowed everywhere, also east of UTC before noon UTC. An older server
/// compares instants, so each write path keeps its old instant there.
public enum DateOnlyInput {
    /// Whether the last `/api/version` answer listed the key.
    public static func isOpen(defaults: UserDefaults = .standard) -> Bool {
        ServerFeatureKeys.isOpen(.recordsDateOnlyInput, defaults: defaults)
    }
}
