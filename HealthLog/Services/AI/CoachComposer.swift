import Foundation

/// What stands in the coach's field: the words of the person, or the opener
/// of the page that asked the coach.
///
/// Kept with the conversation and not in the view, because the coach moves
/// between a column and a sheet while it is open (``HLBesideHost``) and a
/// half-typed question must move with it.
public struct CoachComposer: Equatable, Sendable {
    public var text = ""
    /// The opener offered last, to tell it from words of the person.
    private var offered = ""
    /// The tap that offered it. The same tap offers once, however often the
    /// view is built.
    private var launch: UUID?

    public init() {}

    /// Puts the opener of `launch` in the field, unless the person typed
    /// something there. An opener nobody touched gives way to the next one.
    /// Returns whether the field now holds the opener, so it can take the
    /// focus.
    @discardableResult
    public mutating func offer(_ seed: String?, launch: UUID) -> Bool {
        guard launch != self.launch else { return false }
        self.launch = launch
        guard text.isEmpty || text == offered else { return false }
        offered = seed?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        text = offered
        return !text.isEmpty
    }

    /// The coach is closed: what was not sent is gone, as with every sheet.
    public mutating func clear() {
        self = CoachComposer()
    }
}
