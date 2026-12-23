import Foundation

extension MedicationsStore {
    /// The list layout and, beside it, the operator's late / missed
    /// thresholds (#303), which the repository asks for at most once in
    /// six hours. The card, the Live Activity and the widget grade with them.
    func fetchListLayoutAndThresholds(sessionLease: AuthenticatedSessionLease) async {
        let repo = repo
        async let thresholds: () = repo.refreshReminderThresholds()
        await fetchListLayout(sessionLease: sessionLease)
        await thresholds
    }
}
