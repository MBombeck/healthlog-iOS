#if canImport(ActivityKit)
    import ActivityKit
    import Foundation

    /// **#321: the ActivityKit half of the plan ahead.**
    ///
    /// ``MedicationAheadPlanner`` says what stays and what is asked for; here it
    /// is ended or requested. iOS lets the app plan an Activity only from the
    /// foreground (or from a `LiveActivityIntent`): a request from the
    /// background throws, and the next open plans again.
    extension MedicationLiveActivityController {
        func beginAheadPass() -> UInt64 {
            aheadPlanner.begin()
        }

        func planAhead(_ ahead: MedicationLiveActivityPlan.Ahead) async {
            guard areActivitiesEnabled else { return }
            await aheadPlanner.plan(ahead, on: self)
        }

        /// Takes back everything planned, e.g. because the name on it must go.
        func forgetPlanned() async {
            await aheadPlanner.forgetAll(on: self)
        }
    }

    extension MedicationLiveActivityController: MedicationAheadHost {
        var relayStartsActivities: Bool {
            serverStartsActivities?() == true
        }

        /// `nil` for a dose settled meanwhile or held by the relay's Activity.
        func plannable(_ dose: MedicationLiveActivityPlan.DoseActivity) -> MedicationLiveActivityPlan.Shown? {
            guard isSlotResolved?(dose.medicationId, dose.scheduledFireDate) != true,
                  relayHolds?(dose.medicationId, dose.scheduledFireDate) != true else { return nil }
            return Self.shown(
                medicationId: dose.medicationId, name: dose.medicationName, dose: dose.doseText, slot: dose.scheduledFireDate
            )
        }

        func requestPlanned(_ shown: MedicationLiveActivityPlan.Shown) -> Bool {
            do {
                _ = try Activity.request(
                    attributes: Self.attributes(shown),
                    content: openContent(medicationId: shown.medicationId, slot: shown.slot),
                    pushType: pushType,
                    style: .standard,
                    // iOS wants an alert for a planned start. It says what the
                    // local reminder of the same minute says, name and dose,
                    // and leaves the ringing to that reminder or to the
                    // critical alarm.
                    alertConfiguration: AlertConfiguration(
                        title: LocalizedStringResource(stringLiteral: shown.name),
                        body: LocalizedStringResource(stringLiteral: shown.dose),
                        sound: .named(Self.silentSound)
                    ),
                    start: shown.slot
                )
                HLLog.notifications.info("LiveActivity planned ahead med=\(shown.medicationId, privacy: .private)")
                return true
            } catch {
                HLLog.notifications.info("LiveActivity plan ahead refused: \(error.localizedDescription)")
                return false
            }
        }

        /// Half a second of silence in the app's bundle. A name iOS does not
        /// find would ring the default sound.
        static let silentSound = "DoseSilence.caf"

        nonisolated func endPlanned(id: String) async {
            // Also when it came up this very moment: its dose no longer holds.
            guard let activity = activity(id: id) else { return }
            await activity.end(nil, dismissalPolicy: .immediate)
        }

        nonisolated func plannedActivities() -> [MedicationLiveActivityPlan.Planned] {
            Activity<MedicationActivityAttributes>.activities
                .filter { $0.activityState == .pending }
                .map { MedicationLiveActivityPlan.Planned(id: $0.id, shown: .init($0.attributes)) }
        }

        nonisolated func runs(_ shown: MedicationLiveActivityPlan.Shown) -> Bool {
            runningDoses().contains {
                $0.medicationId == shown.medicationId && abs($0.slot.timeIntervalSince(shown.slot)) < 1
            }
        }
    }

    private extension MedicationLiveActivityPlan.Shown {
        init(_ attributes: MedicationActivityAttributes) {
            self.init(
                medicationId: attributes.medicationId,
                slot: attributes.intakeScheduledFor,
                name: attributes.medicationName,
                dose: attributes.doseText
            )
        }
    }
#endif
