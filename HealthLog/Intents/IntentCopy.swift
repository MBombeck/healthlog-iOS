import AppIntents
import Foundation

/// Shared, localized result dialogs for the
/// HealthLog App Intents. Centralised so the three intents speak with
/// one voice and the strings live in a single place for the xcstrings
/// catalogue.
enum IntentCopy {
    /// User is not signed in — the write would 401, so we ask them to
    /// open the app and sign in rather than firing a doomed request.
    static var signInRequired: IntentDialog {
        IntentDialog(
            LocalizedStringResource(
                "Open HealthLog and sign in first, then try again.",
                comment: "AppIntents — not signed in"
            )
        )
    }

    /// The dialog for a write the repository durably queued, chosen by
    /// why it was queued. A 429 (the server's write ceiling, with or without
    /// `record_write.rate_limited`) is not "offline": the phone is online and
    /// the entry is saved, it just waits a moment. Everything else keeps
    /// the offline dialog.
    static func queued(after error: HLError) -> IntentDialog {
        IntentDialog(queuedResource(after: error))
    }

    /// The string behind ``queued(after:)`` — split out so a test can read the key.
    static func queuedResource(after error: HLError) -> LocalizedStringResource {
        if case .rateLimited = error {
            return LocalizedStringResource(
                "intents.queued.rateLimited",
                defaultValue: "Saved. The server is busy right now, so it will sync automatically in a moment.",
                comment: "AppIntents — write queued because the server rate-limited it (HTTP 429); no action needed"
            )
        }
        // Network error on a retriable write — the value is safely on the
        // Outbox and will sync on the next app foreground.
        return LocalizedStringResource(
            "Saved offline — it will sync the next time you open HealthLog.",
            comment: "AppIntents — write queued on the outbox"
        )
    }

    /// Non-retriable failure — the server rejected the write. Generic
    /// copy; the user can retry from inside the app.
    static var writeFailed: IntentDialog {
        IntentDialog(
            LocalizedStringResource(
                "Couldn't save that right now. Please try again in the app.",
                comment: "AppIntents — non-retriable write failure"
            )
        )
    }

    /// The "next dose – taken" control fired on a snapshot the app has not
    /// refreshed for too long: its next dose may be long past.
    static var snapshotStale: IntentDialog {
        IntentDialog(
            LocalizedStringResource(
                "Your doses are out of date. Open HealthLog, then try again.",
                comment: "AppIntents — next-dose control fired on an out-of-date widget snapshot; nothing recorded"
            )
        )
    }

    /// The "next dose – taken" control fired for a dose a widget or control
    /// tap already saved.
    static var alreadyRecorded: IntentDialog {
        IntentDialog(
            LocalizedStringResource(
                "This dose is already recorded.",
                comment: "AppIntents — next-dose control fired for a dose that was already saved; nothing recorded again"
            )
        )
    }

    /// The "next dose – taken" control fired but the
    /// App Group snapshot has no due dose (nothing scheduled in-window /
    /// everything already taken). Reassures the user there was nothing to do.
    static var noDoseDue: IntentDialog {
        IntentDialog(
            LocalizedStringResource(
                "No dose is due right now.",
                comment: "AppIntents — next-dose control fired with no due dose"
            )
        )
    }

    /// The "next dose – taken" control fired while no dose is next, but an
    /// earlier one of today is neither taken nor skipped. Nothing is recorded.
    static var earlierDoseOpen: IntentDialog {
        IntentDialog(
            LocalizedStringResource(
                "intents.nextDose.earlierOpen",
                defaultValue: "An earlier dose is still open. You can record it in HealthLog.",
                comment: "AppIntents — next-dose control fired while only an earlier dose of today is open; nothing recorded"
            )
        )
    }

    /// The "next dose – taken" control fired minutes after a take, and the
    /// next dose is hours off.
    static var takenJustNow: IntentDialog {
        IntentDialog(
            LocalizedStringResource(
                "intents.nextDose.takenJustNow",
                defaultValue: "You took this medication a few minutes ago. You can record the next dose in HealthLog.",
                comment: "AppIntents: next-dose control fired right after a take; nothing recorded"
            )
        )
    }

    /// The module behind the intent is switched off for the account. Says
    /// so and where the switch is; nothing was recorded or read.
    static func moduleOff(_ module: ModuleKey) -> IntentDialog {
        IntentDialog(moduleOffResource(module))
    }

    /// The string behind ``moduleOff(_:)``, split out so a test can read the key.
    static func moduleOffResource(_ module: ModuleKey) -> LocalizedStringResource {
        switch module {
        case .medications:
            LocalizedStringResource(
                "intents.moduleOff.medications",
                defaultValue: "Medications are switched off in HealthLog. You can switch them on in Settings, Modules.",
                comment: "AppIntents — the medications module is off for the account; nothing recorded"
            )
        case .mood:
            LocalizedStringResource(
                "intents.moduleOff.mood",
                defaultValue: "Mood is switched off in HealthLog. You can switch it on in Settings, Modules.",
                comment: "AppIntents — the mood module is off for the account; nothing recorded"
            )
        case .glucose:
            LocalizedStringResource(
                "intents.moduleOff.glucose",
                defaultValue: "Blood glucose is switched off in HealthLog. You can switch it on in Settings, Modules.",
                comment: "AppIntents — the glucose module is off for the account; nothing recorded"
            )
        default:
            LocalizedStringResource(
                "intents.moduleOff.generic",
                defaultValue: "This part of HealthLog is switched off. You can switch it on in Settings, Modules.",
                comment: "AppIntents — the module behind the intent is off for the account; nothing recorded"
            )
        }
    }

    /// Blood-pressure systolic ≤ diastolic — a transposed entry.
    static var bpOrderInvalid: LocalizedStringResource {
        LocalizedStringResource(
            "Systolic must be higher than diastolic. Please check the values.",
            comment: "AppIntents — BP order validation"
        )
    }

    /// #318 — the pair and the pulse are saved: values, units, time.
    /// No rating of the values.
    static func bpLoggedWithPulse(systolic: String, diastolic: String, pulse: String, time: String) -> LocalizedStringResource {
        LocalizedStringResource(
            "intents.bp.loggedWithPulse",
            defaultValue: "Logged \(systolic)/\(diastolic) mmHg blood pressure and a pulse of \(pulse) bpm at \(time).",
            comment: "AppIntents — blood pressure and pulse logged; systolic, diastolic, pulse, time of the reading"
        )
    }

    /// #318 — the pair is saved, the pulse beside it was refused.
    static func bpPulseNotSaved(systolic: String, diastolic: String) -> LocalizedStringResource {
        LocalizedStringResource(
            "intents.bp.pulseNotSaved",
            defaultValue: "Logged \(systolic)/\(diastolic) mmHg blood pressure. The pulse couldn't be saved, please add it in the app.",
            comment: "AppIntents — blood pressure saved, the pulse write failed for good"
        )
    }

    /// The generic log-measurement intent received a value
    /// outside the kind's plausible range (a transposed / fat-fingered entry).
    static var measurementOutOfRange: LocalizedStringResource {
        LocalizedStringResource(
            "intents.logMeasurement.outOfRange",
            defaultValue: "That value looks out of range. Please check it and try again.",
            comment: "AppIntents — generic measurement value failed the plausibility range"
        )
    }
}
