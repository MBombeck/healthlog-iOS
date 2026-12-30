import Foundation
#if canImport(HealthKit)
    import HealthKit
#endif

#if canImport(HealthKit)

    /// Default Read/Write/Event type-sets + the protocol-seam instance
    /// accessors. Extracted from `HealthKitService.swift` (file_length
    /// discipline — pure move, no behaviour change). The sets are static
    /// computed values with no actor-state read, so the instance accessors
    /// stay `nonisolated`.
    public extension HealthKitService {
        // MARK: - Default Type-Sets

        static var defaultReadTypes: Set<HKObjectType> {
            defaultReadTypes(rmssd: HeartRateVariabilityRMSSD.sampleType)
        }

        /// The quantity types that joined the read set after 1.6.
        private static let laterQuantityIdentifiers = AppleHealthIngestQuantityTypes.allIdentifiers
            + HealthKitWheelchairTypes.identifiers
            + HealthKitWorkoutDistanceTypes.identifiers

        /// The read set for a system that resolves RMSSD to `rmssd` (iOS 27
        /// and later) or to `nil` (everything older). The type is
        /// read-only and joins the set only where it resolves, so an older
        /// system asks for exactly what it asked for before. A function of its
        /// input so a test can pin the iOS 27 shape on an older simulator.
        static func defaultReadTypes(rmssd: HKQuantityType?) -> Set<HKObjectType> {
            var set = Set<HKObjectType>()
            // Vitals (point metrics, latest semantics)
            set.insert(HKQuantityType(.bodyMass))
            set.insert(HKQuantityType(.bodyFatPercentage))
            set.insert(HKQuantityType(.bodyTemperature))
            set.insert(HKQuantityType(.bloodPressureSystolic))
            set.insert(HKQuantityType(.bloodPressureDiastolic))
            set.insert(HKQuantityType(.bloodGlucose))
            set.insert(HKQuantityType(.oxygenSaturation))
            // Respiratory rate (breaths/min). Apple Watch + supported
            // sensors write it overnight; closes the stale v0.5.6-deferred note.
            set.insert(HKQuantityType(.respiratoryRate))
            // Cardio (point + cumulative)
            set.insert(HKQuantityType(.heartRate))
            set.insert(HKQuantityType(.restingHeartRate))
            set.insert(HKQuantityType(.heartRateVariabilitySDNN))
            if let rmssd {
                set.insert(rmssd)
            }
            set.insert(HKQuantityType(.vo2Max))
            // Activity (cumulative, sum semantics)
            set.insert(HKQuantityType(.stepCount))
            set.insert(HKQuantityType(.activeEnergyBurned))
            // Resting energy (server v1.47.1). Like the v1.44 types it joins
            // the sheet unconditionally; nothing is sent before the server maps
            // it, and a returning install is asked after the "what is new" card.
            set.insert(HKQuantityType(.basalEnergyBurned))
            // 1.7: insulin, inhaler, spirometry, effort, cycling, running
            // form and rowing. Same rule as resting energy: in the first sheet,
            // nothing sent before the server maps the type, and a returning
            // install is asked after the "new data types" card, never at launch.
            // The wheelchair day totals (server 1.51.0) follow the same rule.
            // The workout distances (#377) are read through the workout.
            for identifier in laterQuantityIdentifiers {
                if let type = HKObjectType.quantityType(forIdentifier: HKQuantityTypeIdentifier(rawValue: identifier)) {
                    set.insert(type)
                }
            }
            set.insert(HKQuantityType(.flightsClimbed))
            set.insert(HKQuantityType(.distanceWalkingRunning))
            // Mobility + body-composition additions. iPhone reports
            // walkingSpeed / walkingAsymmetry / walkingStepLength automatically
            // when carried during walks; BMI is written by Apple's Health-App
            // whenever weight + height are present, plus by most smart scales.
            set.insert(HKQuantityType(.walkingSpeed))
            set.insert(HKQuantityType(.walkingAsymmetryPercentage))
            set.insert(HKQuantityType(.walkingStepLength))
            // Sibling of walking asymmetry. Apple Health surfaces
            // the four-metric mobility cluster (speed / asymmetry / step
            // length / double-support); we now cover all four.
            set.insert(HKQuantityType(.walkingDoubleSupportPercentage))
            // Apple walking-steadiness fall-risk classifier.
            set.insert(HKQuantityType(.appleWalkingSteadiness))
            set.insert(HKQuantityType(.bodyMassIndex))
            // Waist circumference, also written back (#374).
            // An installation that answered the sheet before 1.4 is asked once
            // (`HKReadinessStore.requestLateReadAuthorizationIfNeeded`).
            set.insert(HKQuantityType(.waistCircumference))
            // Nine additive quantity signals the server maps
            // end-to-end (server v1.10.0). Collected via the Spezi
            // `CollectSamples` path; their read auth must join the always-on
            // sheet so the collectors don't trip `HKErrorAuthorizationDenied`.
            set.insert(HKQuantityType(.walkingHeartRateAverage))
            set.insert(HKQuantityType(.heartRateRecoveryOneMinute))
            set.insert(HKQuantityType(.appleSleepingWristTemperature))
            set.insert(HKQuantityType(.appleSleepingBreathingDisturbances))
            set.insert(HKQuantityType(.leanBodyMass))
            set.insert(HKQuantityType(.sixMinuteWalkTestDistance))
            set.insert(HKQuantityType(.stairAscentSpeed))
            set.insert(HKQuantityType(.stairDescentSpeed))
            set.insert(HKQuantityType(.numberOfTimesFallen))
            // The exercise and stand rings, stand hours, mindful
            // sessions and AFib burden, mapped by the server since v1.44.0
            // (State of Mind is already here, see below). Read only. Like RMSSD
            // they join the onboarding sheet unconditionally, so a new install
            // is asked once and never again; nothing is collected or sent before
            // the server maps them (`HealthKitServerTypeGate`). An installation
            // that answered the sheet before is asked once, after an
            // explanation (`HKReadinessStore.requestLateReadAuthorizationIfNeeded`).
            set.insert(HKQuantityType(.appleExerciseTime))
            set.insert(HKQuantityType(.appleStandTime))
            set.insert(HKCategoryType(.appleStandHour))
            set.insert(HKCategoryType(.mindfulSession))
            set.insert(HKQuantityType(.atrialFibrillationBurden))
            // Six categorical EVENT classes collected by the
            // dedicated `HeartHealthEventImporter` (not expressible in the
            // Spezi `CollectSamples` DSL the same way the importer needs).
            // Their read auth must also join the always-on sheet.
            set.formUnion(Self.eventReadTypes)
            // Sleep (per-stage rows server-side)
            set.insert(HKCategoryType(.sleepAnalysis))
            // Audio exposure
            set.insert(HKQuantityType(.environmentalAudioExposure))
            set.insert(HKQuantityType(.headphoneAudioExposure))
            // Time in Daylight (iOS 17+) — referenziert via raw identifier so the
            // build doesn't require the symbol on older SDKs. The HK runtime just
            // ignores unknown identifiers if the device's iOS version doesn't
            // support it.
            if let timeInDaylight = HKObjectType
                .quantityType(forIdentifier: HKQuantityTypeIdentifier(rawValue: "HKQuantityTypeIdentifierTimeInDaylight"))
            {
                set.insert(timeInDaylight)
            }
            // v1.15 W-WORKOUT — workout sessions. Collected via the dedicated
            // `WorkoutHealthKitImporter` (HKWorkout is not expressible in the
            // SpeziHealthKit `CollectSamples` DSL), uploaded to
            // `POST /api/workouts/batch`, surfaced in the existing Workouts UI.
            // Read-only — we never write HKWorkout back, so it stays out of
            // `defaultWriteTypes`.
            set.insert(HKObjectType.workoutType())
            // **16-03 / decision E2 (operator, 2026-08-22): "EKG und Stimmung
            // wandern in das erste HealthKit-Sheet."**
            //
            // Both were deliberate exclusions, and both reasons expired. The
            // ECG's was that until server v1.35.3 there was nowhere to send a
            // waveform, so asking for it in onboarding would have been an empty
            // promise; the route exists now. The mood sync's was that it is a
            // device-local concern the server knows nothing about — still true,
            // and still not a reason to bury it under Einstellungen → Apple
            // Health → Weitere Synchronisierungen, which is the drawer the
            // operator called unauffindbar and the reason he did not find
            // either type in the first sheet's list.
            //
            // Apple always asks: "in the first sheet" means the types are in
            // this set, not that anything is granted silently. The
            // corresponding device-local sync stores turn on when the
            // onboarding grant completes — see `FirstSheetSyncAdoption`.
            //
            // **Medications are NOT here, and this is the fence.** The operator's
            // own E2 wording named EKG and Stimmung and excluded medications:
            // `HKUserAnnotatedMedicationType` is iOS-26-only and accepts ONLY
            // `requestPerObjectReadAuthorization`. Handing it to
            // `requestAuthorization(toShare:read:)` — which is exactly what this
            // set is handed to — is an invalid argument that raises an
            // uncatchable ObjC NSException and SIGABRTs the process (documented
            // in `AppleHealthMedicationReader.requestAuthorization()`).
            // `FirstSheetTypeSetTests.medicationTypeIsFencedOutOfEveryDefaultSet`
            // pins that permanently.
            //
            // iOS 18.0 is the deployment target (`project.yml`), so neither
            // needs a runtime OS gate: State of Mind is iOS 18+, the ECG type is
            // far older.
            set.insert(HKObjectType.electrocardiogramType())
            set.insert(HKObjectType.stateOfMindType())
            return set
        }

        /// The categorical EVENT-class category types the
        /// ``HeartHealthEventImporter`` reads. Each is a discrete on-device
        /// notification (the device's own certified verdict), NOT a continuous
        /// reading; the server ingests the classification result and never
        /// re-classifies. Read-only — these are never written back, so they
        /// stay out of ``defaultWriteTypes``. `sleepApneaEvent` and
        /// `appleWalkingSteadinessEvent` are iOS 18+; the rest are older, but
        /// the whole app targets iOS 18 so no per-symbol availability guard is
        /// required — the HK runtime simply ignores an unknown identifier.
        static var eventReadTypes: Set<HKObjectType> {
            var set = Set<HKObjectType>()
            set.insert(HKCategoryType(.irregularHeartRhythmEvent))
            set.insert(HKCategoryType(.highHeartRateEvent))
            set.insert(HKCategoryType(.lowHeartRateEvent))
            set.insert(HKCategoryType(.appleWalkingSteadinessEvent))
            set.insert(HKCategoryType(.sleepApneaEvent))
            set.insert(HKCategoryType(.environmentalAudioExposureEvent))
            set.insert(HKCategoryType(.headphoneAudioExposureEvent))
            return set
        }

        /// The GPS track of a workout. Deliberately
        /// NOT in ``defaultReadTypes``: routes are location data, so the app
        /// asks for them only when the person switches "Send routes" on
        /// (``HealthKitService/requestWorkoutRouteAuthorization()``), never in
        /// the first sheet and never by itself after an update. Read-only.
        /// The workout type rides along: HealthKit grants a route only with
        /// its parent and aborts the process on a request without it
        /// (#1741, ``HealthKitParentTypes``). Workouts are in the first sheet
        /// anyway, so this asks nothing new.
        static var workoutRouteReadTypes: Set<HKObjectType> {
            HealthKitParentTypes.closing([HKSeriesType.workoutRoute()])
        }

        /// Write-types-set spans every kind that can be entered
        /// manually via `MeasureSheetView`. Before this expansion, only weight,
        /// BP, glucose, pulse made it back into HK on manual entry — every
        /// other kind (BodyFat, BodyTemp, SpO2, BodyWater, BoneMass, RHR, HRV,
        /// VO2 max, BMI) silently bypassed the round-trip. Operator perception:
        /// "ich erfasse hier was, aber Apple Health sieht es nicht."
        ///
        /// The set lines up 1:1 with the `writeMeasurement` switch below — if
        /// you add a new manual-entry kind, you MUST extend BOTH or the system
        /// sheet won't ask for the new permission and saves will throw at
        /// runtime with `HKErrorAuthorizationDenied`.
        static var defaultWriteTypes: Set<HKSampleType> {
            var set = Set<HKSampleType>()
            // Original four (v0.4.x baseline).
            set.insert(HKQuantityType(.bodyMass))
            set.insert(HKQuantityType(.bloodPressureSystolic))
            set.insert(HKQuantityType(.bloodPressureDiastolic))
            set.insert(HKQuantityType(.bloodGlucose))
            // v0.5.4 BF-5 expansion — every manual-entry kind round-trips into HK.
            set.insert(HKQuantityType(.heartRate))
            set.insert(HKQuantityType(.bodyFatPercentage))
            set.insert(HKQuantityType(.bodyTemperature))
            set.insert(HKQuantityType(.oxygenSaturation))
            set.insert(HKQuantityType(.restingHeartRate))
            set.insert(HKQuantityType(.heartRateVariabilitySDNN))
            set.insert(HKQuantityType(.vo2Max))
            set.insert(HKQuantityType(.bodyMassIndex))
            // Waist (#374). An installation from before is asked once,
            // from the "new types" card (`featureLateReadTypes`).
            set.insert(HKQuantityType(.waistCircumference))
            // The mood sync is read AND write: moods the user
            // records in HealthLog are mirrored into Apple Health's State of
            // Mind (`MoodStore.writeMood`), so a read-only membership would
            // ship a sync whose writes silently no-op with
            // `HKErrorAuthorizationDenied`. The ECG type is deliberately NOT
            // here — the app never writes a waveform back, and keeping it out
            // is also what stops an added read type from moving
            // `HKReadinessStore`'s connection state, which is derived from
            // write types alone.
            //
            // A device that granted the old write set stays "connected": this
            // type and waist are `HKReadinessStore.lateShareIdentifiers`, an
            // open offer on the "new types" card until iOS has an answer.
            // Pinned in `HealthKitUpdateConnectionTests`.
            set.insert(HKObjectType.stateOfMindType())
            return set
        }

        // MARK: - Instance accessors for HealthKitServiceProtocol

        /// Instance-level read of ``defaultReadTypes`` so the protocol seam
        /// works without callers having to know about a concrete static. The
        /// access is `nonisolated` because the underlying static is a pure
        /// computed value with no actor-state read.
        nonisolated func defaultReadTypes() -> Set<HKObjectType> {
            Self.defaultReadTypes
        }

        /// Instance-level read of ``defaultWriteTypes`` — same rationale as
        /// ``defaultReadTypes()``.
        nonisolated func defaultWriteTypes() -> Set<HKSampleType> {
            Self.defaultWriteTypes
        }
    }

#endif
