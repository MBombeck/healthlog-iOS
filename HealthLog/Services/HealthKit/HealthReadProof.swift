import Foundation

/// **An empty first read proves nothing.**
///
/// HealthKit answers a type the person has not allowed exactly like one without
/// samples: no error, no rows, and a fresh anchor. An importer that keeps that
/// anchor, or calls the history read, has passed everything recorded before the
/// permission came. So a type counts as read only once something came out of
/// it; until then every pass starts at the beginning, which costs nothing while
/// there is nothing to read.
enum HealthReadProof {
    /// Whether the anchor of a page may be kept. `isFirst`: no anchor was kept
    /// before, so nothing of the type has ever been seen.
    static func keepsAnchor(read: Int, deleted: Int, isFirst: Bool) -> Bool {
        !isFirst || read > 0 || deleted > 0
    }
}
