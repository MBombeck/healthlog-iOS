import Foundation

/// Waits until `condition` holds and says whether it did. For everything a test
/// waits for: a fixed `Task.sleep` before the expectation is either too short on
/// a loaded machine (red without a fault) or too long on an idle one, and the
/// lint rule `fixed_wait_before_expectation` refuses it.
///
///     #expect(await eventually { store.phase == .done })
///
/// Runs in the caller's isolation, so a main-actor test may read its store. The
/// limit is only reached by a test that fails.
func eventually(
    within limit: Duration = .seconds(10),
    isolation: isolated (any Actor)? = #isolation,
    _ condition: () async -> Bool
) async -> Bool {
    let deadline = ContinuousClock.now + limit
    while await !condition() {
        guard ContinuousClock.now < deadline else { return false }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return true
}

/// Says whether `condition` held the whole time: for "nothing came of it",
/// where there is no moment to wait for.
///
///     #expect(await stays { loginRequests.calls == 0 })
///
/// A busy machine can only make this wait longer, never make it fail.
func stays(
    for duration: Duration = .milliseconds(100),
    isolation: isolated (any Actor)? = #isolation,
    _ condition: () async -> Bool
) async -> Bool {
    let end = ContinuousClock.now + duration
    while ContinuousClock.now < end {
        guard await condition() else { return false }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return await condition()
}
