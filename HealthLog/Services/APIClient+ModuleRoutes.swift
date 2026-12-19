import Foundation

// MARK: - Module routes (#240)

extension APIClient {
    /// What `execute` and `streamLines` check before anything goes out: the
    /// second-factor hold, then the module map.
    func refuseBeforeSending(path: String, method: HTTPMethod, body: Data?) throws {
        try refuseWhileMfaEnrollmentHeld(path: path, method: method, body: body)
        try refuseWhileModuleOff(path: path)
    }

    /// Thrown before a request goes out when the server binds its route to a
    /// module that is off for the record (``ModuleRouteGate``). The caller
    /// sees the same ``HLError/moduleDisabled(_:)`` the server's `403` would
    /// have produced. ``ModuleGate`` is not told: the map the gate refused on
    /// came from it (or, before the first `/api/auth/me`, from its last copy).
    func refuseWhileModuleOff(path: String) throws {
        guard let module = moduleRoutes.blockingModule(for: path) else { return }
        throw HLError.moduleDisabled(module.wireKey)
    }

    /// The module a `403` names as switched off, or `nil` for any other
    /// refusal. `module.disabled`, `illness.disabled` and `seizures.disabled`
    /// carry `meta.module`; `cycle.disabled` (`src/lib/cycle/gate.ts`) carries
    /// none and is always the cycle module.
    nonisolated static func disabledModule(errorCode: String?, module: String?) -> String? {
        switch errorCode {
        case "module.disabled", "illness.disabled", "seizures.disabled":
            guard let module, !module.isEmpty else { return nil }
            return module
        case "cycle.disabled":
            if let module, !module.isEmpty { return module }
            return ModuleKey.cycle.wireKey
        default:
            return nil
        }
    }
}
