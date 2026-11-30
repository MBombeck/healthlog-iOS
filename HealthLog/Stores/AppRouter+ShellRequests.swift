import Foundation

/// A quick-capture request the shell presents as a sheet.
enum ShellQuickRequest: Equatable {
    case mood
    case medicationQuickIntake
    case measurePrefill(MetricKind)
    case capture
}

/// The counter values the shell and its screens have already acted on.
struct ShellRequestMarks: Equatable {
    var mood = 0
    var medicationQuickIntake = 0
    var measurePrefill = 0
    var capture = 0
    var askCoach = 0
    var symptomQuickEntry = 0
}

/// Z1 — the request counters as requests to pick up, not only edges to watch.
///
/// A tap on a mood reminder, a widget, the "Erfassen" control or a quick
/// action bumps a counter. With the app lock on, the same foreground locks
/// the app and takes the shell off screen, so its `.onChange` never sees the
/// edge; the shell built after Face ID starts from the bumped value. The
/// shell and the screens therefore take every request through these
/// functions, on the edge and again when they appear. Each request comes out
/// exactly once.
extension AppRouter {
    /// The shell's requests nobody has acted on yet, oldest kind first.
    func consumeShellRequests() -> [ShellQuickRequest] {
        var requests: [ShellQuickRequest] = []
        if moodQuickEntryRequestCount != shellRequestMarks.mood {
            shellRequestMarks.mood = moodQuickEntryRequestCount
            requests.append(.mood)
        }
        if medicationQuickIntakeRequestCount != shellRequestMarks.medicationQuickIntake {
            shellRequestMarks.medicationQuickIntake = medicationQuickIntakeRequestCount
            requests.append(.medicationQuickIntake)
        }
        if measurePrefillRequestCount != shellRequestMarks.measurePrefill {
            shellRequestMarks.measurePrefill = measurePrefillRequestCount
            if let kind = consumeMeasurePrefillKind() { requests.append(.measurePrefill(kind)) }
        }
        if captureRequestCount != shellRequestMarks.capture {
            shellRequestMarks.capture = captureRequestCount
            requests.append(.capture)
        }
        return requests
    }

    /// A compact "Erfassen" selects the Log tab and lets the shell snap it
    /// back. A shell that was not on screen for that finds Log still selected:
    /// it opens the picker and the tab returns to Today.
    func consumeStrandedCaptureTab() -> Bool {
        guard selectedTab == .measure else { return false }
        selectedTab = .home
        return true
    }

    /// Insights' Coach request (``askCoachRequestCount``), once.
    func consumeAskCoachRequest() -> Bool {
        guard askCoachRequestCount != shellRequestMarks.askCoach else { return false }
        shellRequestMarks.askCoach = askCoachRequestCount
        return true
    }

    /// Today's symptom request (``symptomQuickEntryRequestCount``), once.
    func consumeSymptomQuickEntryRequest() -> Bool {
        guard symptomQuickEntryRequestCount != shellRequestMarks.symptomQuickEntry else { return false }
        shellRequestMarks.symptomQuickEntry = symptomQuickEntryRequestCount
        return true
    }
}
