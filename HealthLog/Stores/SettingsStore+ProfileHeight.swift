import Foundation

// The empty profile height, filled from Apple Health (#297).

extension SettingsStore {
    /// Set once this account had a height. An empty one after that is the
    /// person's own choice and stays empty. Per account, removed on logout.
    static let profileHeightSettledKey = "hl.settings.profileHeight.settled.v1"

    /// Whether the loaded profile has no height and never had one here.
    var profileHeightIsOpen: Bool {
        guard let profile else { return false }
        return profile.heightCm == nil && !defaults.bool(forKey: Self.profileHeightSettledKey)
    }

    /// Fills an empty height with the newest one from Apple Health. BMI and
    /// the targets on the server read it from the profile.
    ///
    /// Never replaces a value: the profile is read from the server right
    /// before the write, because the cached one can predate a height entered
    /// on the web. Quiet on a failure, the next foreground tries again; a
    /// refusal (4xx) settles it.
    ///
    /// - Returns: `true` when a height was written.
    @discardableResult
    func fillEmptyHeight(from latest: @Sendable () async -> Double?) async -> Bool {
        if profile?.heightCm != nil {
            defaults.set(true, forKey: Self.profileHeightSettledKey)
            return false
        }
        guard profileHeightIsOpen, let sessionLease = captureAuthenticatedSessionLease() else { return false }
        guard let heightCm = await ProfileHeight.wholeCentimetres(latest()) else { return false }
        do {
            try sessionLease.requireCurrent()
            let current = try await repo.profile()
            try sessionLease.requireCurrent()
            guard current.heightCm == nil else {
                defaults.set(true, forKey: Self.profileHeightSettledKey)
                return false
            }
            let patch = ProfilePatch(heightCm: .some(heightCm))
            let result = try await repo.patchProfile(patch)
            try sessionLease.requireCurrent()
            defaults.set(true, forKey: Self.profileHeightSettledKey)
            // The answer has no photo path; the held profile keeps it.
            let updated = result.merged(onto: profile ?? current, patch: patch)
            profile = updated
            if let swr {
                await swr.writeThrough(.userProfile, value: updated)
            }
            return !result.isPartial
        } catch is ProfileWriteRefusal {
            guard authenticatedEffectIsCurrent(sessionLease) else { return false }
            defaults.set(true, forKey: Self.profileHeightSettledKey)
            return false
        } catch let err as HLError {
            if authenticatedEffectIsCurrent(sessionLease), case let .server(status, _, _) = err, status == 422 {
                defaults.set(true, forKey: Self.profileHeightSettledKey)
            }
            return false
        } catch {
            return false
        }
    }
}
