import Foundation

/// The dose history of a medication nobody took anything of. A skip asks for
/// it before it is written, unless the server refuses it on a take by itself
/// (`MedicationsRepository+LateSkip.swift`); a stub that answers every request
/// alike has to let that question through.
enum EmptyDoseHistory {
    static let json = #"{"from":"2026-01-01T00:00:00Z","to":"2026-01-02T00:00:00Z","rows":[]}"#

    static func isAsked(_ path: String?) -> Bool {
        path?.hasSuffix("/dose-history") == true
    }
}
