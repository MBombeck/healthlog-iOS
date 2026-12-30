import Foundation

extension AppContainer {
    /// Whether the person may change the symptom list of the record on
    /// screen (#285).
    var canManageSymptoms: Bool {
        guard case let .authenticated(user) = authStore.phase else { return false }
        return user.accountAccess.canManageSymptoms
    }
}
