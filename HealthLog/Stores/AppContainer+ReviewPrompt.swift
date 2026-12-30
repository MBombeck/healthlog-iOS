import Foundation

extension AppContainer {
    /// Reports recorded moods, sent questionnaires and logged seizures to the
    /// review prompt, and hands it the ranges measurements are checked
    /// against. Measurements are reported by the measure sheet and the watch
    /// capture, crisis cards by the cards. Safe to call more than once.
    func wireReviewPrompt(_ coordinator: ReviewPromptCoordinator) {
        guard coordinator.wiredContainer != ObjectIdentifier(self) else { return }
        coordinator.wiredContainer = ObjectIdentifier(self)

        coordinator.ranges = serverStatsStores.userThresholds

        let previousMood = moodStore.onLogged
        moodStore.onLogged = { [weak coordinator] score, outcome in
            previousMood?(score, outcome)
            coordinator?.recordCapture(flagged: ReviewPromptCaptureCheck.isFlagged(moodScore: score), outcome: outcome)
        }
        mentalHealthStore.onSubmitted = { [weak coordinator] in coordinator?.noteHardMoment() }
        seizuresStore.onSeizureLogged = { [weak coordinator] in coordinator?.noteHardMoment() }
    }
}
