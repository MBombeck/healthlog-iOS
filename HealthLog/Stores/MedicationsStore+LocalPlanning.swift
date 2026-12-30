import Foundation

extension MedicationsStore {
    /// Minimum gap between foreground-triggered forced loads. Short enough that
    /// a real resume after a glance still revalidates promptly, long enough to
    /// swallow a multi-event scenePhase flap.
    static let foregroundRevalidateThrottle: TimeInterval = 3

    /// What the local planners reconcile against. A device that does not plan
    /// reminders (an iPad next to an active iPhone, ``ReminderDevicePolicy``)
    /// reconciles against nothing, which cancels whatever it armed earlier.
    var plannedMedications: [Medication] {
        localPlanningGate?() ?? true ? dueMedications : []
    }

    // MARK: - No list yet

    /// **Whether there is a medication list at all.** A button outside the app
    /// starts the app for one dose, and the dose is known before the list. An
    /// empty list then means "not read", not "no medication": every planner
    /// took it for the second, and cancelled the alarms, the snoozes and the
    /// planned Live Activity of every other medication.
    var hasMedicationList: Bool {
        hasLoadedMedications || !medications.isEmpty
    }

    /// Whether the planners may replace what is armed. A device that does not
    /// plan clears everything, whatever list it holds.
    var mayReplacePlans: Bool {
        hasMedicationList || localPlanningGate?() == false
    }

    /// Whether today's doses are known in part at least; without that a count
    /// of zero says nothing.
    var knowsDoses: Bool {
        hasMedicationList || !todayIntakes.isEmpty
    }

    /// For a surface written from the whole list. Without one the change is
    /// kept and told again when the list is there (``tellHeldChange()``).
    func hasListForChange() -> Bool {
        if !hasMedicationList { contract.changeAwaitsList = true }
        return hasMedicationList
    }

    /// The list is there. A change nobody could read against it is told now,
    /// if today's doses are known well enough to say anything.
    func tellHeldChange() {
        guard contract.changeAwaitsList, hasMedicationList, hasListOfToday, isDoseStateConfirmed() else { return }
        contract.changeAwaitsList = false
        onIntakesDidChange?()
    }
}
