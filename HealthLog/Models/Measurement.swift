import Foundation

/// Domain enum for metric types. Server source of truth:
/// `src/app/api/dashboard/summary/route.ts:25-35` +
/// `src/app/api/measurements/series/route.ts:20-31`.
///
/// Raw values match the server kind enum (`.spo2` is `"oxygenSaturation"`,
/// `.bodyWater` is `"totalBodyWater"`). Every kind the server emits needs a
/// case: an unknown one would make the dashboard summary fail to decode.
/// `.bodyTemperature` is a display label for HK write-through samples; the
/// server has no series kind for it, so the series endpoint is never asked.
public enum MetricKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case weight
    case bloodPressure
    case pulse
    case glucose
    case bodyFat
    case bodyTemperature
    case spo2 = "oxygenSaturation"
    case bodyWater = "totalBodyWater"
    case boneMass
    case sleep
    case steps
    /// Resting heart rate (Apple Watch low-activity average). Server enum
    /// `RESTING_HEART_RATE`; raw value matches `seriesKindKey` for
    /// `/api/measurements/series?kind=restingHeartRate` (camelCase per
    /// server zod schema).
    case restingHeartRate
    /// Heart-rate variability — Apple's SDNN (Standard Deviation of NN
    /// intervals, ms). Server enum `HEART_RATE_VARIABILITY`. Raw key
    /// `hrv` keeps the camelCase, but the server-series key is
    /// `heartRateVariability`.
    case hrv = "heartRateVariability"
    /// Cardio fitness — VO₂ max (mL/(kg·min)). Server enum `VO2_MAX`.
    case vo2Max
    /// Walking speed (m/s). **Server-persisted since v1.6.0** —
    /// Prisma `WALKING_SPEED`, mapped from `HKQuantityTypeIdentifierWalking-
    /// Speed`. Collected via the HK observer + uploaded over the
    /// `hkIdentifier` batch path; the `/api/measurements` list decodes the
    /// `WALKING_SPEED` wire rows back to this kind. The series endpoint still
    /// doesn't list it, so `kindSupportsSeries` stays false and detail reads
    /// off the list page + HK cache.
    case walkingSpeed
    /// Walking asymmetry percentage (%). **Server-persisted since v1.5.5.**
    case walkingAsymmetry = "walkingAsymmetryPercentage"
    /// Average step length (m). **Server-persisted since v1.6.0** —
    /// Prisma `WALKING_STEP_LENGTH`, mapped from `HKQuantityTypeIdentifier-
    /// WalkingStepLength`. Same list/HK-cache surface semantics as
    /// `walkingSpeed`.
    case walkingStepLength
    /// Body Mass Index (kg/m²). Server-sourced: the comprehensive digest carries
    /// `comprehensive.bmi` + `comprehensive.bmiClassification` (server enum
    /// `BODY_MASS_INDEX`, derived from weight + height). Also readable from HK
    /// directly (Apple Watch + Health-App write it) when no server is paired.
    case bmi = "bodyMassIndex"
    /// Walking double-support percentage (%) — the fraction of each gait
    /// cycle where both feet are on the ground. Apple Health surfaces this
    /// next to walking asymmetry on the Mobility row. Higher values
    /// indicate slower / more stabilising gait (relevant for fall-risk).
    /// **Server-persisted** — Prisma `MeasurementType.WALKING_DOUBLE_SUPPORT`
    /// (`src/lib/validations/measurement.ts`, %). The `/api/measurements` list
    /// decodes the `WALKING_DOUBLE_SUPPORT` wire rows back to this kind
    /// (`MeasurementDTO.toDomain()`). The series endpoint still doesn't list it,
    /// so detail reads off the list page + HK cache.
    case walkingDoubleSupport = "walkingDoubleSupportPercentage"
    /// Walking steadiness (%) — Apple's fall-risk mobility classifier
    /// (`HKQuantityTypeIdentifierAppleWalkingSteadiness`, iOS 15+). A
    /// percentage (0–100) the iPhone derives while carried during walks;
    /// Apple Health surfaces it on the Mobility row next to asymmetry +
    /// double-support. Server enum `WALKING_STEADINESS` exists since
    /// `v1.4.30`; collected via the HK observer + uploaded over the
    /// `hkIdentifier` batch path. The `/api/measurements/series` route
    /// doesn't list it, so `kindSupportsSeries` stays false and detail
    /// reads off the list page + HK cache — same surface semantics as
    /// `walkingDoubleSupport`. Raw value matches the camelCase form the
    /// server-series key would take; the wire `type` maps in
    /// `MeasurementDTO.swift`.
    case walkingSteadiness = "appleWalkingSteadiness"
    /// Respiratory rate (breaths / min). Apple Watch + supported sensors
    /// write this overnight + on demand; Apple Health surfaces it on the
    /// Respiratory row. Reference range lives in `MeasurementRanges`.
    /// **Server-persisted** — Prisma `MeasurementType.RESPIRATORY_RATE`
    /// (`src/lib/validations/measurement.ts`, breaths/min). The
    /// `/api/measurements` list decodes the `RESPIRATORY_RATE` wire rows back to
    /// this kind (`MeasurementDTO.toDomain()`); it is also on the Spezi observer
    /// upload path (mapped server-side since v1.5.5).
    case respiratoryRate
    /// Environmental audio exposure (dBA) — the ambient sound level the
    /// iPhone / Watch microphone measures. Apple Health surfaces this on the
    /// Hearing row alongside the headphone reading. Lower is healthier.
    /// **Server-persisted** — Prisma `MeasurementType.AUDIO_EXPOSURE_ENV`
    /// (`src/lib/validations/measurement.ts`, dBA). The `/api/measurements` list
    /// decodes the `AUDIO_EXPOSURE_ENV` wire rows back to this kind
    /// (`MeasurementDTO.toDomain()`); detail reads off the list page + HK cache.
    case audioExposureEnvironment = "environmentalAudioExposure"
    /// Headphone audio exposure (dBA) — the playback level via connected
    /// headphones. Apple Health pairs it with the environmental reading.
    /// **Server-persisted** — Prisma `MeasurementType.AUDIO_EXPOSURE_HEADPHONE`
    /// (`src/lib/validations/measurement.ts`, dBA). Same list/HK-cache surface
    /// semantics as the environmental sibling.
    case audioExposureHeadphone = "headphoneAudioExposure"
    /// Active energy burned (kcal) — the day's move-ring contribution Apple
    /// Health surfaces on the Activity row. Cumulative per-day aggregate
    /// (`stats:HK_ID:DAY`). Server **persists** the raw rows (Prisma
    /// `ACTIVE_ENERGY_BURNED`), but the `/api/measurements/series` +
    /// `/api/dashboard/summary` routes don't emit it yet — so
    /// `kindSupportsSeries` stays false and the surface reads off the
    /// `/api/measurements` list page + HK-cached sparkline. Raw value is the
    /// HK camelCase identifier; the wire `type` maps in `MeasurementDTO.swift`.
    case activeEnergy = "activeEnergyBurned"
    /// Flights climbed (count) — stairs ascended, Apple Health Activity row.
    /// Cumulative per-day aggregate. Server persists `FLIGHTS_CLIMBED`; same
    /// list/HK-cache surface semantics as `activeEnergy`.
    case flightsClimbed
    /// Walking + running distance (m) — Apple Health Activity row. Cumulative
    /// per-day aggregate. Server persists `WALKING_RUNNING_DISTANCE`; same
    /// list/HK-cache surface semantics as `activeEnergy`.
    case distanceWalkingRunning
    /// Time in daylight (min, iOS 17+) — minutes spent outdoors in daylight
    /// (iPhone 15+/Apple Watch). Cumulative per-day aggregate. Server persists
    /// `TIME_IN_DAYLIGHT`; same list/HK-cache surface semantics as
    /// `activeEnergy`.
    case timeInDaylight

    // MARK: - Web-parity body-composition + cardio additions

    //
    // The web app fully supports these eight kinds (dedicated insights
    // sub-pages + server/Withings ingestion + validation, see
    // `src/lib/validations/measurement.ts` + `src/lib/withings/`), but iOS had
    // ZERO of them — a user with a Withings scale / Body-Scan saw them on web
    // and they were invisible in iOS (W21 / AUDIT-FINAL-qol-webparity P1).
    //
    // **Read/display-only parity.** All eight are sourced server-side
    // (Withings sync for the body-composition + arterial metrics; Apple Health
    // server-prep for the HK-native trio). iOS surfaces them through the
    // existing `/api/measurements` read/list → tile → chart-detail path; none
    // get a manual-entry surface (`toCreateDTOs()` returns `[]` for them) and
    // none are added to the iOS HK collection registry — that would risk
    // sample duplication and isn't needed for the parity gap the audit names.
    // Raw values are the camelCase mirror of the server `MeasurementType`
    // enum; the `MeasurementWireDTO.toDomain()` mapping in `MeasurementDTO`
    // decodes the wire rows back to these kinds.

    /// Fat-free mass (kg) — Withings meastype 5 (Body+, Body Cardio/Comp/Scan).
    /// Algorithmically `weight − fat mass`. Server enum `FAT_FREE_MASS`.
    /// **Server/Withings-sourced only** — no Apple Health identifier.
    case fatFreeMass
    /// Lean body mass (kg) — body-composition counterpart to fat mass.
    /// Server enum `LEAN_BODY_MASS` (HealthKit `leanBodyMass` exists, but iOS
    /// receives this server-side; not collected via the HK registry today).
    case leanBodyMass
    /// Muscle mass (kg) — Withings meastype 76 (Body+ family). Server enum
    /// `MUSCLE_MASS`. **Server/Withings-sourced only** — no Apple Health
    /// identifier.
    case muscleMass
    /// Skin temperature (°C) — Withings meastype 73 (ScanWatch dermal reading).
    /// Server enum `SKIN_TEMPERATURE`. DISTINCT from `bodyTemperature` (surface
    /// temps run ~32 °C, core ~37 °C — sharing a bucket would corrupt
    /// analytics). Apple Health has `appleSleepingWristTemperature`, but iOS
    /// receives this server-side; not collected via the HK registry today.
    case skinTemperature
    /// Pulse-wave velocity (m/s) — Withings meastype 91 (Body Cardio/Scan).
    /// Arterial-stiffness indicator. Server enum `PULSE_WAVE_VELOCITY`.
    /// **Server/Withings-sourced only** — no Apple Health identifier.
    case pulseWaveVelocity
    /// Vascular age (years) — Withings meastype 155 (Body Scan). Composite of
    /// PWV + age. Server enum `VASCULAR_AGE`. **Server/Withings-sourced only**
    /// — no Apple Health identifier.
    case vascularAge
    /// Visceral fat (rating 1–12) — Withings meastype 170 (Body Comp/Scan).
    /// Withings' rating scale, not a percent. Server enum `VISCERAL_FAT`.
    /// **Server/Withings-sourced only** — no Apple Health identifier.
    case visceralFat
    /// Walking heart-rate average (bpm) — daily rollup distinct from
    /// `restingHeartRate` (sleep-window minimum) and spot `pulse`. Server enum
    /// `WALKING_HEART_RATE_AVERAGE` (HealthKit `walkingHeartRateAverage`
    /// exists, but iOS receives this server-side; not collected via the HK
    /// registry today).
    case walkingHeartRate = "walkingHeartRateAverage"
    /// Fat mass (kg) — Withings meastype 8 (Body+ family). The mass form of
    /// body-fat (distinct from `bodyFat` which is a percent), pairs with
    /// `fatFreeMass` so the two reconcile to total weight. Server enum
    /// `FAT_MASS`. **Server/Withings-sourced only** — no Apple Health
    /// identifier; not collected via the HK registry (read/display-only).
    case fatMass

    // MARK: - v1.10.0 web-parity additive HealthKit signals

    //
    // The web app gained dedicated Insights sub-pages for these seven signals
    // in v1.10.0 (`SUB_PAGE_METRIC` + `metric-status-registry`), but iOS had
    // ZERO of them — a user with an Apple Watch saw e.g. cardio-recovery /
    // wrist-temperature on web and they were invisible on iOS Insights.
    //
    // **Read/display-only parity** (same posture as the W21 body-composition
    // additions): all seven are sourced server-side (Apple Health → server
    // ingest, `apple-health-mapping.ts`); none gets a manual-entry surface
    // (`toCreateDTOs()` → `[]`) and none is collected via the iOS HK observer
    // registry today — so adding them is purely Insights display parity. Raw
    // values are the camelCase mirror of the HealthKit identifier; the wire
    // `type` maps in `MeasurementDTO.toDomain()`. A HK read-type would only be
    // needed if/when iOS collects these locally (out of scope here).

    /// Number of hard falls the iPhone/Watch detected (count/day). Apple
    /// surfaces this on the Mobility row. Fewer is better; zero is the target.
    /// Server enum `FALL_COUNT`.
    case falls = "fallCount"
    /// Estimated six-minute-walk-test distance (m) — Apple's passive estimate
    /// of the clinical 6MWT. Server enum `SIX_MINUTE_WALK_DISTANCE`.
    case sixMinuteWalk = "sixMinuteWalkTestDistance"
    /// Stair ascent speed (m/s) — Apple Mobility row. Faster is fitter.
    /// Server enum `STAIR_ASCENT_SPEED`.
    case stairAscentSpeed
    /// Stair descent speed (m/s) — gait companion to ascent speed. Server enum
    /// `STAIR_DESCENT_SPEED`.
    case stairDescentSpeed
    /// Sleep breathing disturbances — Apple's per-night breathing-disturbance
    /// index (count). Joins the sleep cluster. Fewer is better. Server enum
    /// `BREATHING_DISTURBANCES`.
    case breathingDisturbances
    /// Cardio recovery (bpm) — the heart-rate drop one minute after peak
    /// exercise. Higher is fitter. Server enum `CARDIO_RECOVERY`.
    case cardioRecovery
    /// Overnight wrist temperature (°C) — the absolute skin-side reading Apple
    /// records during sleep (distinct from `skinTemperature` / `bodyTemperature`).
    /// Server enum `WRIST_TEMPERATURE`.
    case wristTemperature
    /// Average heart rate (bpm) — WHOOP-native per-day/-session average HR.
    /// Read-only ingest (no client write path). Server enum `AVERAGE_HEART_RATE`
    /// (v1.12.8). Previously dropped by the tolerant list decoder.
    case averageHeartRate
    /// Max heart rate (bpm) — WHOOP-native per-day/-session peak HR. Read-only.
    /// Server enum `MAX_HEART_RATE` (v1.12.8).
    case maxHeartRate
    /// Sleep disturbance count — WHOOP-native count of awakenings/disturbances
    /// per night. Fewer is better. Read-only. Server enum
    /// `SLEEP_DISTURBANCE_COUNT` (v1.12.8). Joins the sleep cluster.
    case sleepDisturbanceCount

    // MARK: - v1.17.1 source-fixed render-only signals

    //
    // Four new server-stored `MeasurementType`s landed LIVE in v1.17.1
    // (`/api/version` 1.17.1). All four are SOURCE-FIXED, server-computed and
    // RENDER-ONLY on iOS — there is no manual-entry surface and no HK-write
    // path (`toCreateDTOs()` → `[]`, not in the iOS HK observer registry). iOS
    // just decodes + displays them through the existing list → tile →
    // chart-detail → insights path, exactly like the W21 / IC additive kinds.
    // Raw values are the camelCase mirror of the server `MeasurementType` enum;
    // the wire `type` maps in `MeasurementDTO.toDomain()`.

    /// Autonomic charge — Polar's per-night autonomic-nervous-system load index
    /// (Nightly Recharge ANS charge, a roughly −10…+10 standardised score).
    /// Server enum `ANS_CHARGE` (v1.17.1). Read/display-only.
    case ansCharge
    /// Cardio load — Polar training load (an arbitrary-unit cumulative strain
    /// score). Server enum `CARDIO_LOAD` (v1.17.1). Read/display-only.
    case cardioLoad
    /// Sleep score — a composite 0–100 nightly sleep-quality score (Oura /
    /// Polar / Fitbit emit this server-side). Server enum `SLEEP_SCORE`
    /// (v1.17.1). DISTINCT from `sleep` (time-asleep duration) — never share a
    /// bucket. Read/display-only.
    case sleepScore
    /// Body-temperature DEVIATION (°C) — Oura's SIGNED nightly offset from the
    /// user's personal baseline (e.g. `+0.3` / `−0.2`), NOT an absolute body
    /// temperature. Server enum `BODY_TEMPERATURE_DEVIATION` (v1.17.1). MUST be
    /// rendered with an explicit sign + a "deviation from baseline" label; it
    /// is categorically NOT `bodyTemperature` / `skinTemperature` /
    /// `wristTemperature` (those are absolute ~32–37 °C readings — sharing a
    /// bucket would corrupt analytics and mislead clinically). Read/display-only.
    case bodyTemperatureDeviation

    // MARK: - v1.25 clinical measurement types

    //
    // Four net-new server `MeasurementType`s landed in v1.25
    // (`src/lib/validations/measurement.ts` + `src/lib/signals/registry.ts`).
    // Unlike the W21 / IC / W-B189 read-only additions, three of these are
    // MANUAL clinical signals the user logs by hand (`toCreateDTOs()` emits a
    // wire row + the MeasureSheet exposes a capture input); waist-to-height is
    // render-only for v1. Pain + grip have no native HK type; waist is read
    // from Apple Health since B5 (1.4), see `waistCircumference` below.
    // Raw values are the camelCase mirror of
    // the server enum; the wire `type` maps in `MeasurementDTO.toDomain()`.

    /// Pain — 0–10 integer NRS (Numeric Rating Scale). Server enum `PAIN_NRS`
    /// (LOINC 72514-3, unit `score`), lower-is-better. **Manual-only** (no
    /// HealthKit type). Captured via a bespoke 0–10 integer picker in the
    /// MeasureSheet — NEVER the decimal text field (the server accepts any 0–10
    /// float, so the integer constraint is a client responsibility).
    case painNRS
    /// Grip strength (kg). Server enum `GRIP_STRENGTH` (0–120), higher-is-better.
    /// **Manual-only** — HealthKit has no grip-strength quantity type. Captured
    /// via the standard kg decimal field.
    case gripStrength
    /// Waist circumference (cm). Server enum `WAIST_CIRCUMFERENCE` (LOINC 8280-0,
    /// 30–250), lower-is-better. Captured via the standard cm decimal field and,
    /// since B5 (1.4), read from Apple Health: the server maps
    /// `HKQuantityTypeIdentifierWaistCircumference` (sent in metres, stored ×100
    /// in cm) since v1.25.0. Written back like the other manual kinds
    /// (#374).
    case waistCircumference
    /// Waist-to-height ratio (dimensionless, 0.2–1.5). Server enum
    /// `WAIST_TO_HEIGHT`, lower-is-better. **Render-only on iOS for v1.** The
    /// server stores it first-class, but there is no LOINC + no iOS
    /// height-in-capture source, so iOS DECODES + DISPLAYS it (tile / chart if it
    /// arrives) but has NO manual-entry path (`toCreateDTOs()` → `[]`, absent
    /// from the MeasureSheet picker). Manual / derived entry is deferred until a
    /// height source is decided.
    case waistToHeight

    // MARK: - Further server wire types

    //
    // Parity audit `05-measurements-labs.md` A2 counted 23 server
    // `MeasurementType`s with no `ServerMeasurementType` pendant; a
    // set-difference of the LIVE `prisma/schema.prisma` `enum MeasurementType`
    // against the iOS enum confirmed EXACTLY those 23 (no more, no fewer, and
    // no iOS-only case that the server does not know). Two of them already had
    // a domain kind — `ACTIVITY_STEPS` → `.steps` and `BODY_MASS_INDEX` →
    // `.bmi` — so only 21 NEW `MetricKind` cases are needed here.
    //
    // The steps case is the one that hurt: the server has stored
    // `ACTIVITY_STEPS` rows all along and the tolerant list decoder threw EVERY
    // one of them away, so the drill-down leaned on a `/series` workaround that
    // stamps a blanket `.appleHealth` source on synthesized rows.
    //
    // **Read/display-only, all 21.** None gets a manual-create arm
    // (`toCreateDTOs()` → `[]`) and none is added to the HK collection
    // registry: they are either server-COMPUTED (the four screener sums),
    // wearable-native ingest (WHOOP / Oura / Polar), or Apple-Health CATEGORY
    // events the app does not author. Build 1 removed nine kinds from the
    // MeasureSheet picker that could never serialize; none of these 21 re-opens
    // one, so the picker is untouched.
    //
    // Units mirror the server `getUnitForType` map
    // (`src/lib/validations/measurement.ts` L264-L396); raw values are the
    // camelCase mirror of the wire token.

    /// PHQ-9 depression-screener SUM score (0–27). Server enum `PHQ9_SCORE`,
    /// unit `score`. Since server v1.27.6 (migration 0225) these rows carry
    /// `source = COMPUTED` — the server derives the sum from the stored
    /// item responses, so the row is READ-ONLY on every surface.
    case phq9Score
    /// GAD-7 anxiety-screener SUM score (0–21). Server enum `GAD7_SCORE`,
    /// `source = COMPUTED`. Read-only, same contract as ``phq9Score``.
    case gad7Score
    /// WHO-5 well-being index (0–25 raw sum). Server enum `WHO5_SCORE`,
    /// `source = COMPUTED`. Read-only. HIGHER is better here — the only
    /// screener of the four whose polarity is inverted.
    case who5Score
    /// SCI (Sleep Condition Indicator) score (0–32). Server enum `SCI_SCORE`,
    /// `source = COMPUTED`. Read-only. Higher is better.
    case sciScore
    /// WHOOP/Oura recovery score (0–100). Server enum `RECOVERY_SCORE`.
    case recoveryScore
    /// Stress score (0–100). Server enum `STRESS_SCORE`. Lower is better.
    case stressScore
    /// Normalised strain score (0–100). Server enum `STRAIN_SCORE` — the
    /// COMPUTED 0–100 normalisation, DELIBERATELY distinct from WHOOP's native
    /// 0–21 ``dayStrain``. Collapsing the two would put a 0–21 reading on a
    /// 0–100 axis; the server keeps them apart and so does iOS.
    case strainScore
    /// Heart-rate variability as RMSSD (ms). Server enum `HRV_RMSSD`.
    /// **NOT** `.hrv` — that case is Apple's SDNN. RMSSD and SDNN are different
    /// statistics over the same NN-interval series and typically differ by tens
    /// of milliseconds, so sharing a bucket would corrupt the trend (same
    /// doctrine as `bodyTemperatureDeviation` vs `bodyTemperature`).
    case hrvRMSSD
    /// WHOOP native day strain (0–21). Server enum `DAY_STRAIN`.
    case dayStrain
    /// WHOOP native per-workout strain (0–21). Server enum `WORKOUT_STRAIN`.
    case workoutStrain
    /// Sleep performance (% of sleep need met). Server enum `SLEEP_PERFORMANCE`.
    case sleepPerformance
    /// Sleep efficiency (% of time in bed actually asleep). Server enum
    /// `SLEEP_EFFICIENCY`.
    case sleepEfficiency
    /// Sleep consistency (% — bed/wake-time regularity). Server enum
    /// `SLEEP_CONSISTENCY`.
    case sleepConsistency
    /// Sleep need (MINUTES). Server enum `SLEEP_NEED`, unit `minutes` (0–1440).
    /// Kept in minutes — unlike `SLEEP_DURATION`, whose list rows are converted
    /// to hours because `MetricKind.sleep` declares `"h"`. This kind declares
    /// `"min"`, so the wire value is a straight passthrough.
    case sleepNeed
    /// Sleep debt (MINUTES). Server 1.50 (#210) enum `SLEEP_DEBT`, unit
    /// `minutes` (0–1440): the debt a device (WHOOP) reports for one main
    /// sleep. Shown under all values only; the sleep page's debt card is its
    /// home.
    case sleepDebt
    /// Energy expenditure in KILOJOULES. Server enum `ENERGY_EXPENDITURE_KJ`.
    /// Distinct from `.activeEnergy` (kcal) — a 1:4.184 unit difference that
    /// would read as a 4× jump if the two shared a kind.
    case energyExpenditureKJ
    /// Oura resilience LEVEL (1–5 ordinal, not a continuous score). Server enum
    /// `RESILIENCE`, unit `level` — the level ordinal is encoded in the numeric
    /// value (`RESILIENCE_LEVELS`, `src/lib/oura/client`).
    case resilience
    /// Apple Health irregular-rhythm notification. Server enum
    /// `IRREGULAR_RHYTHM_NOTIFICATION`, unit `event`, band `1…1` — a CATEGORICAL
    /// occurrence, so the value is always `1` and the information is the
    /// timestamp, not the magnitude.
    case irregularRhythmNotification
    /// Apple Health high-heart-rate event. Server enum `HIGH_HEART_RATE_EVENT`,
    /// categorical (`1…1`).
    case highHeartRateEvent
    /// Apple Health low-heart-rate event. Server enum `LOW_HEART_RATE_EVENT`,
    /// categorical (`1…1`).
    case lowHeartRateEvent
    /// Apple Health walking-steadiness EVENT (the notification), distinct from
    /// the `.walkingSteadiness` PERCENTAGE. Server enum
    /// `WALKING_STEADINESS_EVENT`, categorical (`1…1`).
    case walkingSteadinessEvent
    /// Breathing-disturbance EVENT, distinct from the `.breathingDisturbances`
    /// COUNT. Server enum `BREATHING_DISTURBANCE_EVENT`, categorical (`1…1`).
    case breathingDisturbanceEvent
    /// Apple-Health audio-exposure EVENT (the loud-listening
    /// notification Apple fires when the rolling 7-day average crosses the WHO
    /// 80-dBA threshold), distinct from the `.audioExposureEnvironment` /
    /// `.audioExposureHeadphone` dBA READINGS. Server enum
    /// `AUDIO_EXPOSURE_EVENT`, categorical (`1…1`).
    ///
    /// It is the 77th and last server `MeasurementType`, and until this case
    /// existed it was the only one without a `MetricKind`: `toDomain()` returned
    /// `nil` and every row of the type was discarded on the way into the app,
    /// silently. Its five sibling events (`IRREGULAR_RHYTHM_NOTIFICATION`,
    /// `HIGH_HEART_RATE_EVENT`, `LOW_HEART_RATE_EVENT`,
    /// `WALKING_STEADINESS_EVENT`, `BREATHING_DISTURBANCE_EVENT`) all got a kind
    /// in Build 3 / item 3.3; this one was left behind, and it is treated
    /// exactly like them — `isCategoricalEvent`, unitless, read-only.
    case audioExposureEvent

    // MARK: - Garmin (server v1.47.0), read/display-only

    /// Garmin Body Battery, the day's highest charge (0–100). `BODY_BATTERY`.
    case bodyBattery
    /// Garmin all-day average stress (0–100), lower is calmer. `STRESS_LEVEL`,
    /// its own type because the computed HRV proxy owns `STRESS_SCORE`.
    case stressLevel
    /// Garmin training readiness (0–100), bridged in as `EXTERNAL`.
    case trainingReadiness
    /// Garmin seven-day acute training load (unit `load`, 0–3000), bridged in.
    case acuteTrainingLoad

    // MARK: - Apple Health types the server maps since v1.44.0

    /// Exercise ring minutes per day. `EXERCISE_MINUTES`.
    case exerciseMinutes
    /// Stand ring minutes per day. `STAND_MINUTES`.
    case standMinutes
    /// Stood hours per day. `STAND_HOURS`.
    case standHours
    /// Mindful minutes per day. `MINDFUL_MINUTES`, privacy-sensitive.
    case mindfulMinutes
    /// State of Mind valence −1…1, unitless. `STATE_OF_MIND_VALENCE`.
    case stateOfMindValence
    /// AFib burden, percent of the week. `AFIB_BURDEN`, privacy-sensitive.
    case afibBurden

    // MARK: - Server types the app shows but does not collect

    /// Blood ketones (beta-hydroxybutyrate), mmol/L. `BLOOD_KETONES`.
    case bloodKetones
    /// Resting energy, kcal per day. `BASAL_ENERGY_BURNED`.
    case basalEnergy
    /// Room CO₂, ppm. `INDOOR_CO2`.
    case indoorCO2
    /// Room temperature, °C. `INDOOR_TEMPERATURE`.
    case indoorTemperature
    /// Room relative humidity, percent. `INDOOR_HUMIDITY`.
    case indoorHumidity

    // MARK: - Bughunt 3 M11: Apple Health types the server stores

    /// Insulin, spirometry, running form, cycling and rowing, effort scores,
    /// the two notifications and the menopause states. Shown from the server
    /// only, like the read-only types above.
    /// `INSULIN_DELIVERY`.
    case insulinDelivery
    /// `PEAK_EXPIRATORY_FLOW`.
    case peakExpiratoryFlow
    /// `FEV1`.
    case fev1
    /// `FVC`.
    case fvc
    /// `INHALER_USAGE`.
    case inhalerUsage
    /// `RUNNING_POWER`.
    case runningPower
    /// `RUNNING_SPEED`.
    case runningSpeed
    /// `RUNNING_STRIDE_LENGTH`.
    case runningStrideLength
    /// `RUNNING_VERTICAL_OSCILLATION`.
    case runningVerticalOscillation
    /// `RUNNING_GROUND_CONTACT_TIME`.
    case runningGroundContactTime
    /// `CYCLING_DISTANCE`.
    case cyclingDistance
    /// `ROWING_DISTANCE`.
    case rowingDistance
    /// `ROWING_SPEED`.
    case rowingSpeed
    /// `WHEELCHAIR_PUSHES`, a day total (server 1.51.0, #219).
    case wheelchairPushes
    /// `WHEELCHAIR_DISTANCE`, a day total in metres (server 1.51.0, #219).
    case wheelchairDistance
    /// `PHYSICAL_EFFORT`.
    case physicalEffort
    /// `WORKOUT_EFFORT_SCORE`.
    case workoutEffortScore
    /// `ESTIMATED_WORKOUT_EFFORT_SCORE`.
    case estimatedWorkoutEffortScore
    /// `HYPERTENSION_EVENT`.
    case hypertensionEvent
    /// `LOW_CARDIO_FITNESS_EVENT`.
    case lowCardioFitnessEvent
    /// `BLEEDING_AFTER_MENOPAUSE`.
    case bleedingAfterMenopause
    /// `MENOPAUSAL_STATE`.
    case menopausalState

    // MARK: - Server 1.51: Withings Body Scan and Garmin intensity minutes

    /// Extracellular water, kg. `EXTRACELLULAR_WATER` (Withings Body Scan).
    case extracellularWater
    /// Intracellular water, kg. `INTRACELLULAR_WATER` (Withings Body Scan).
    case intracellularWater
    /// Withings' Nerve Response Score, 0 to 100. `NERVE_RESPONSE_SCORE`.
    case nerveResponseScore
    /// Garmin moderate intensity minutes, a day total. `MODERATE_ACTIVITY_MINUTES`.
    case moderateActivityMinutes
    /// Garmin vigorous intensity minutes, a day total. `VIGOROUS_ACTIVITY_MINUTES`.
    case vigorousActivityMinutes
    /// The person's own rating of a night, 1 very poor to 5 very good.
    /// `SLEEP_QUALITY_SELF`, unit `score`, written by ``SleepNightRatingSave``
    /// (server 1.51, feature `sleep.night-rating`). Deleted like any reading.
    case sleepQualitySelf

    // MARK: - Build 7 / item 7.3 — mood dashboard tile

    //
    // The `/api/dashboard/summary` route emits a `kind: "mood"` tile since server
    // v1.31.0. Mood is the ONE dashboard metric that is NOT a `Measurement`
    // — the server derives it from the canonical `buildMoodDailySeries` output
    // (the same daily series the web mood analytics reads), emitted only when the
    // account has ever logged a mood (`entryCount > 0`). It therefore has NO
    // server `MeasurementType` / `ServerMeasurementType` pendant, no wire→domain
    // decode arm, and no manual-create arm (`toCreateDTOs()` falls through to
    // `[]`): mood is logged through its own State-of-Mind / `log_mood` path, and
    // this case exists purely so the summary tile decodes + renders (the tolerant
    // `DashboardMetric.SkipUnknown` used to drop it). The `bmi` sibling already
    // had a case (`"bodyMassIndex"`) but the summary sends the short `"bmi"`
    // token — that alias is bridged in `DashboardMetric.init(from:)`.
    case mood

    // MARK: - The generic arm for a type this build does not know

    /// A server `MeasurementType` that postdates this build.
    ///
    /// A decode-only sentinel, never a metric. `ServerMeasurementType` maps any
    /// raw value it does not recognise onto its own `.unknown`, which lands
    /// here, so the row is **carried and rendered generically** instead of being
    /// discarded by `TolerantMeasurementWire` — the failure mode PR #109 hit
    /// four times over on the source enum (`COMPUTED`, `STRAVA`/`OURA`/`POLAR`/
    /// `NIGHTSCOUT`, `TELEGRAM`/`MCP`, `EXTERNAL`), each time after the data had
    /// already been invisible in the app for releases.
    ///
    /// What it deliberately does NOT do: claim a unit, a plausible range, a
    /// polarity, an Apple-Health identifier, a FHIR mapping or a place in the
    /// doctor report. We do not know what the number means, so nothing may
    /// compute with it — ``isUnknown`` is the single predicate every such gate
    /// reads. It is likewise absent from ``selectableCases``, so it can never
    /// become a pickable metric; only a row the server actually sent can put it
    /// on screen.
    case unknown

    public var id: String {
        rawValue
    }

    /// `true` only for the ``unknown`` sentinel: a row whose server
    /// type postdates this build. Most gates that must not compute with it are
    /// exhaustive switches the compiler forces to take a position; this
    /// predicate serves the callers with no switch to hang the decision on —
    /// the doctor-report aggregators, the glance headline, the bucket summary,
    /// the coach digest.
    public var isUnknown: Bool {
        self == .unknown
    }

    /// Every kind this build can actually name: `allCases` minus the
    /// ``unknown`` decode sentinel. Read it wherever kinds are ENUMERATED rather
    /// than looked up, so the sentinel never presents itself as a metric someone
    /// could choose. Surfaces mapping an *existing* row still read `allCases`.
    public static var selectableCases: [MetricKind] {
        allCases.filter { !$0.isUnknown }
    }

    /// Build 3 / item 3.3 (+ audit B-4) — the six CATEGORICAL Apple-Health events whose
    /// server band is `1…1`: the value carries no information, only the
    /// occurrence and its timestamp do. Surfaces that would otherwise print a
    /// meaningless "1" use this to render an occurrence label instead.
    public var isCategoricalEvent: Bool {
        switch self {
        case .irregularRhythmNotification, .highHeartRateEvent, .lowHeartRateEvent,
             .walkingSteadinessEvent, .breathingDisturbanceEvent,
             // The sixth, added when the type stopped being dropped.
             .audioExposureEvent:
            true
        default:
            false
        }
    }

    public var unit: String {
        switch self {
        case .weight: "kg"
        case .bloodPressure: "mmHg"
        case .pulse: "bpm"
        case .glucose: "mg/dL"
        case .bodyFat: "%"
        case .bodyTemperature: "°C"
        case .spo2: "%"
        case .bodyWater: "kg"
        case .boneMass: "kg"
        case .sleep: "h"
        case .steps: ""
        case .restingHeartRate: "bpm"
        case .hrv: "ms"
        case .vo2Max: "mL/kg·min"
        case .walkingSpeed: "m/s"
        case .walkingAsymmetry: "%"
        case .walkingStepLength: "m"
        case .bmi: "kg/m²"
        case .walkingDoubleSupport: "%"
        case .walkingSteadiness: "%"
        case .respiratoryRate: "br/min"
        case .audioExposureEnvironment, .audioExposureHeadphone: "dBA"
        case .activeEnergy: "kcal"
        case .flightsClimbed: ""
        case .distanceWalkingRunning: "m"
        case .timeInDaylight: "min"
        // Web-parity additions.
        case .fatFreeMass, .leanBodyMass, .muscleMass, .fatMass: "kg"
        case .skinTemperature: "°C"
        case .pulseWaveVelocity: "m/s"
        case .vascularAge: "years"
        case .visceralFat: ""
        case .walkingHeartRate: "bpm"
        // v1.10.0 additive signals (units mirror the server
        // `measurementTypeEnum` unit map + the metric-status registry).
        case .falls: ""
        case .sixMinuteWalk: "m"
        case .stairAscentSpeed, .stairDescentSpeed: "m/s"
        case .breathingDisturbances: ""
        case .cardioRecovery: "bpm"
        case .wristTemperature: "°C"
        // v1.12.8 WHOOP-native types (read-only display parity).
        case .averageHeartRate, .maxHeartRate: "bpm"
        case .sleepDisturbanceCount: ""
        // v1.17.1 source-fixed render-only signals.
        // ANS-charge / cardio-load / sleep-score are unitless scores; the
        // body-temperature DEVIATION carries °C but is a SIGNED offset (see
        // `MetricKindDescriptor.FormatStyle.signedDecimal1`).
        case .ansCharge, .cardioLoad, .sleepScore: ""
        case .bodyTemperatureDeviation: "°C"
        // v1.25 clinical types. Pain NRS + waist-to-height ratio are
        // dimensionless (no unit suffix); grip is kg, waist is cm.
        case .painNRS, .waistToHeight: ""
        case .gripStrength: "kg"
        case .waistCircumference: "cm"
        // Build 3 / item 3.3 — units mirror the server `getUnitForType` map.
        // The four screener sums, the recovery/stress/strain scores and the two
        // WHOOP strain readings are unitless `score` values; the five
        // categorical events carry `event` (band `1…1`) and render as an
        // occurrence, so an empty unit is the honest label.
        case .phq9Score, .gad7Score, .who5Score, .sciScore,
             .recoveryScore, .stressScore, .strainScore,
             .dayStrain, .workoutStrain, .resilience,
             .irregularRhythmNotification, .highHeartRateEvent, .lowHeartRateEvent,
             .walkingSteadinessEvent, .breathingDisturbanceEvent,
             // The audio-exposure EVENT is the sixth categorical
             // occurrence (band `1…1`), unitless like its five siblings.
             .audioExposureEvent: ""
        case .hrvRMSSD: "ms"
        case .sleepPerformance, .sleepEfficiency, .sleepConsistency: "%"
        case .sleepNeed, .sleepDebt: "min"
        case .energyExpenditureKJ: "kJ"
        // Build 7 / item 7.3 — mood is a unitless daily score; the summary tile
        // reads its label from the server `unitKey` anyway (empty here).
        case .mood: ""
        // Garmin scores and the load are unitless (`score` / `load`).
        case .bodyBattery, .stressLevel, .trainingReadiness, .acuteTrainingLoad: ""
        // Server `unit-map.ts`: minutes, hours, valence (bare), %.
        case .exerciseMinutes, .standMinutes, .mindfulMinutes: "min"
        case .standHours: "h"
        case .stateOfMindValence: ""
        case .afibBurden: "%"
        // Server `unit-map.ts`: mmol/L, kcal, ppm, celsius, percent.
        case .bloodKetones: "mmol/L"
        case .basalEnergy: "kcal"
        case .indoorCO2: "ppm"
        case .indoorTemperature: "°C"
        case .indoorHumidity: "%"
        // Server `unit-map.ts` through the web's `unit-label.ts`: IU and puffs
        // are words, score, event, state and flow show no unit.
        case .insulinDelivery, .inhalerUsage: unitWord.map { String(localized: $0) } ?? ""
        case .peakExpiratoryFlow: "L/min"
        case .fev1: "L"
        case .fvc: "L"
        case .runningPower: "W"
        case .runningSpeed: "m/s"
        case .runningStrideLength: "m"
        case .runningVerticalOscillation: "cm"
        case .runningGroundContactTime: "ms"
        case .cyclingDistance: "m"
        case .rowingDistance: "m"
        // The web shows a count without a unit word (`unit-label.ts`).
        case .wheelchairPushes: ""
        case .wheelchairDistance: "m"
        case .rowingSpeed: "m/s"
        case .physicalEffort: "kcal/kg/h"
        case .workoutEffortScore: ""
        case .estimatedWorkoutEffortScore: ""
        case .hypertensionEvent: ""
        case .lowCardioFitnessEvent: ""
        case .bleedingAfterMenopause: ""
        case .menopausalState: ""
        // Server 1.51 `unit-map.ts`: kg, kg, score, minutes, minutes.
        case .extracellularWater, .intracellularWater: "kg"
        case .nerveResponseScore: ""
        case .moderateActivityMinutes, .vigorousActivityMinutes: "min"
        // `score` on the server, a level 1 to 5: no unit shown.
        case .sleepQualitySelf: ""
        // The unknown sentinel has no unit, because this build does
        // not know what the number is. An invented one would be a lie printed
        // next to a health value.
        case .unknown: ""
        }
    }

    /// The units that are words. Every other one is a symbol that reads the
    /// same in each language.
    private var unitWord: String.LocalizationValue? {
        switch self {
        case .insulinDelivery: "measurements.unit.insulinUnits"
        case .inhalerUsage: "measurements.unit.puffs"
        default: nil
        }
    }

    /// ``unit`` in the language of `bundle`, for a page printed in another
    /// language than the app's.
    func unit(in bundle: Bundle) -> String {
        unitWord.map { String(localized: $0, bundle: bundle) } ?? unit
    }

    /// Localised display title. Resolves through `MetricKindDescriptor`'s
    /// `LocalizedStringResource` catalogue so EN-locale users get English
    /// titles ("Weight" / "Blood pressure") instead of the German source
    /// strings. The descriptor entries are the single source of truth for
    /// both DE (source) and EN (translation) — see
    /// `HealthLog/Resources/Localizable.xcstrings`.
    ///
    /// Prior versions hard-coded the
    /// German strings here, which surfaced "Gewicht" / "Blutdruck" /
    /// "Schlaf" as nav-titles + chart axes on every EN locale. App-Store
    /// EN review would have flagged this; the descriptor route fixes
    /// every ~46 call-site in one hop.
    public var displayName: String {
        String(localized: descriptor.title)
    }
}

/// Domain-Type für eine Messung. Wert-Container ist enum-basiert, damit BP zwei Werte tragen kann.
///
/// **BP pair-id note:** the server stores Blutdruck als ZWEI Wire-Rows
/// (`BLOOD_PRESSURE_SYS` + `BLOOD_PRESSURE_DIA`) mit geteiltem `externalId`.
/// `MeasurementAggregator.mergeBloodPressure` merged sie zu einem Domain-
/// Measurement, dessen `id` die systolische Wire-ID ist. Die diastolische
/// Peer-ID landet in `bloodPressureDiastolicId`, damit Edit-Pfade beide
/// Server-Rows aktualisieren können (T-1 BP-DIA paired patch).
///
/// **A changed reading is a changed copy** (`var next = reading; next.note = …`),
/// never a second `init`: the initialiser does not know the fields the server
/// adds (zone, mirror flag, night split, origin), so a rebuilt reading lost them
/// on every edit. `ReadingOriginTests` and the lint rule
/// `hl_no_rebuilt_measurement` hold that.
public struct Measurement: Codable, Sendable, Identifiable, Hashable {
    public internal(set) var id: String
    public let kind: MetricKind
    public internal(set) var recordedAt: Date
    public internal(set) var value: MeasurementValue
    public internal(set) var note: String?
    public let source: MeasurementSource
    public let externalUUID: String?
    /// Server-side `BLOOD_PRESSURE_DIA` row id, only set when `kind == .bloodPressure` and the merge had
    /// both halves on hand. `nil` for scalar measurements und für BP-Halbpaare die solo aus dem Server
    /// kamen (Aggregator-Fallback). Edit-Pfade fanout PATCH auf beide Peers nur wenn dieser Wert gesetzt
    /// ist — sonst greift der historische Single-PATCH-Pfad (systolic only).
    public internal(set) var bloodPressureDiastolicId: String?
    /// Discriminator-Context für Blutzucker-Messungen. Nur belegt wenn
    /// `kind == .glucose` und der Server-Record (oder die User-Eingabe)
    /// einen Context gesetzt hat; erlaubt Series-Charts + Alerts pro Context
    /// (T-2, AC10). Sonst `nil`. Wire-Key `glucoseContext`.
    ///
    /// **CU-18 / Server-Migration 0274:** auch auf `kind == .glucose` ist
    /// `nil` ein regulärer Zustand — kein Lesepfad darf einen Kontext
    /// annehmen oder defaulten. Ebenso, wenn der Server ein iOS unbekanntes
    /// Literal schickt: `MeasurementWireDTO` mappt es auf `nil` statt zu
    /// werfen, die Zeile bleibt erhalten und wird ohne Kontext-Label
    /// gerendert.
    public internal(set) var glucoseContext: GlucoseContext?
    /// A sleep row's night and naps (``SleepNightSplit``), else `nil`.
    public internal(set) var sleepSplit: SleepNightSplit?
    /// MIRROR (1.5) — the server's `appleHealthMirror`, `nil` without the key (``isServerMirrorAllowed``).
    public internal(set) var appleHealthMirror: Bool?
    /// #181 (server 1.49.0) — the IANA zone the reading was taken in, `nil`
    /// for the profile zone and on an older server (``ReadingTimeZone``).
    public internal(set) var timeZone: String?
    /// #294 — the app, the device and the way of recording behind a
    /// relayed reading, `nil` when the server names none.
    public internal(set) var origin: ReadingOrigin?

    public init(
        id: String,
        kind: MetricKind,
        recordedAt: Date,
        value: MeasurementValue,
        note: String? = nil,
        source: MeasurementSource = .manual,
        externalUUID: String? = nil,
        bloodPressureDiastolicId: String? = nil,
        glucoseContext: GlucoseContext? = nil
    ) {
        self.id = id
        self.kind = kind
        self.recordedAt = recordedAt
        self.value = value
        self.note = note
        self.source = source
        self.externalUUID = externalUUID
        self.bloodPressureDiastolicId = bloodPressureDiastolicId
        self.glucoseContext = glucoseContext
    }

    /// **v1.27.6 / v1.28.11 — server-owned rows are read-only.** A `COMPUTED` measurement
    /// (e.g. a PHQ-9 / GAD-7 screening sum score, re-attributed from `MANUAL` by server migration 0225) is
    /// derived server-side; the provider-ingest sources `STRAVA` / `OURA` / `POLAR` / `NIGHTSCOUT` are
    /// wearable/CGM rows the server owns and never accepts on a client write path (not in
    /// `WRITABLE_MEASUREMENT_SOURCES`). For all of these, hand-editing or deleting the value is meaningless /
    /// would be rejected, so the list surface gates its Edit/Delete affordances off when this is `true` — the
    /// row renders but never offers a value-edit path.
    ///
    /// **The server rule this mirrors** (`src/app/api/measurements/[id]/route.ts`,
    /// `PUT`): a value edit is refused with 409
    /// `measurement.update.server_owned_source` whenever the stored `source` is
    /// outside the set the edit gate reads. Up to v1.39.0 that set is
    /// `WRITABLE_MEASUREMENT_SOURCES` (`{MANUAL, APPLE_HEALTH}`). `TELEGRAM` and
    /// `MCP` are absent from it, so the server refuses their value edits exactly
    /// as it does `COMPUTED`'s — they belong in this column. Two limits of the
    /// mirror are deliberate and pre-date these cases: the server still allows a
    /// `measuredAt` / note edit on a server-owned row, and its DELETE handler
    /// carries no source gate at all, so this flag is stricter than the server on
    /// both counts.
    ///
    /// **#111 / server PR #892 — `EXTERNAL` is the owner's to correct.** A row
    /// written through the `measurements:write` ingest token (Home Assistant
    /// bridge, a scale script) carries `EXTERNAL`. No client may *name* that
    /// source — it stays out of `WRITABLE_MEASUREMENT_SOURCES`, which the server
    /// publishes as `ingest.writeAllowlist` — but the hardware behind the token is
    /// the person's own, so #892 moves the edit gate onto a separate
    /// `USER_CORRECTABLE_MEASUREMENT_SOURCES` that includes it. The value stays
    /// editable, and so it sits in the editable column. (Nothing here ever sends
    /// `source` back: the `PUT` body is value / `measuredAt` / notes only.)
    ///
    /// Exhaustive over `MeasurementSource` on purpose: adding a source forces a
    /// decision here (compiler-enforced), so a new read-only ingest can't slip
    /// through as accidentally editable. `whoop` / `fitbit` / `googleHealth` stay
    /// in the editable column to preserve their pre-#46 behaviour, even though
    /// the server refuses their value edits too. A synthetic id
    /// (`day:` / `hour:` / `sleep:`) names no row, whatever its source.
    var isServerDerivedReadOnly: Bool {
        if isSyntheticServerRow { return true }
        return switch source {
        case .computed, .strava, .oura, .polar, .nightscout, .healthConnect, .garmin, .telegram, .mcp: true
        case .manual, .appleHealth, .external, .withings, .whoop, .fitbit, .googleHealth, .import_: false
        // A source we cannot name is server-owned until proven
        // otherwise: `WRITABLE_MEASUREMENT_SOURCES` is `{MANUAL, APPLE_HEALTH}`
        // and every value added since is outside it, so offering a value edit
        // the server would refuse with 409 is the likelier mistake.
        case .unknown: true
        }
    }
}

public enum MeasurementValue: Codable, Sendable, Hashable {
    case scalar(Double)
    case bloodPressure(systolic: Double, diastolic: Double)

    private enum CodingKeys: String, CodingKey {
        case scalar
        case systolic
        case diastolic
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let s = try container.decodeIfPresent(Double.self, forKey: .systolic),
           let d = try container.decodeIfPresent(Double.self, forKey: .diastolic)
        {
            self = .bloodPressure(systolic: s, diastolic: d)
        } else if let scalar = try container.decodeIfPresent(Double.self, forKey: .scalar) {
            self = .scalar(scalar)
        } else {
            throw DecodingError.dataCorruptedError(
                forKey: .scalar,
                in: container,
                debugDescription: "MeasurementValue must encode either scalar or systolic+diastolic"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .scalar(v):
            try container.encode(v, forKey: .scalar)
        case let .bloodPressure(s, d):
            try container.encode(s, forKey: .systolic)
            try container.encode(d, forKey: .diastolic)
        }
    }
}

public enum MeasurementSource: String, Codable, Sendable {
    case manual
    /// Server-Wire-Form: `APPLE_HEALTH`. Domain-Enum behält camelCase, das Coding-
    /// Mapping zu/von Wire findet in `MeasurementDTO.swift` statt.
    case appleHealth
    case withings
    /// Server-Wire-Form: `WHOOP`. Server-owned read-only ingest (recovery/strain/
    /// sleep/HR via BYO-key OAuth). Kein Client-Write-Pfad.
    case whoop
    /// Server-Wire-Form: `FITBIT` (Google-Health-/Fitbit-Provider, v1.12.0).
    /// Server-owned read-only ingest — wie WHOOP/Withings, kein Client-Write-Pfad.
    case fitbit
    /// Server-Wire-Form: `GOOGLE_HEALTH` (Google-Health-API-Provider, Server
    /// v1.27.0). Server-owned read-only ingest — wie WHOOP/Fitbit, kein
    /// Client-Write-Pfad.
    case googleHealth
    /// Server-Wire-Form: `COMPUTED` — server-derived rows (Read-Enum seit v1.10).
    /// Seit Server v1.27.6 tragen Screening-Summenscores (PHQ-9 / GAD-7 / WHO-5)
    /// diese Source statt `MANUAL` (Re-Attribution als Migration 0225).
    /// **Server-derived, read-only:** ein abgeleiteter Score darf NIE einen
    /// Value-Edit/Delete-Pfad anbieten — bearbeiten wäre bedeutungslos (siehe
    /// ``Measurement/isServerDerivedReadOnly``). Ohne diesen Case droppt der
    /// tolerante List-Decoder jede COMPUTED-Zeile still (gleiche Failure-Mode wie
    /// GOOGLE_HEALTH, #40) → die Zeilen verschwinden aus der Liste.
    case computed
    /// Server-Wire-Form: `STRAVA` (Server v1.28.11, iOS #46). Server-owned
    /// read-only Workout-/Aktivitäts-Ingest — kein Client-Write-Pfad (nicht in
    /// `WRITABLE_MEASUREMENT_SOURCES`). Edit/Delete-Affordances sind gated
    /// (siehe ``Measurement/isServerDerivedReadOnly``).
    case strava
    /// Server-Wire-Form: `OURA`. Die App shippt bereits eine Oura-Integration
    /// (`ouraIntegrationStore`). Server-owned read-only ingest — kein
    /// Client-Write-Pfad.
    case oura
    /// Server-Wire-Form: `POLAR`. Die App shippt bereits eine Polar-Integration
    /// (`polarIntegrationStore`). Server-owned read-only ingest — kein
    /// Client-Write-Pfad.
    case polar
    /// Server-Wire-Form: `NIGHTSCOUT`. Die App shippt bereits eine Nightscout-
    /// Integration (`nightscoutIntegrationStore`). Server-owned read-only ingest
    /// (CGM-Glukose) — kein Client-Write-Pfad.
    case nightscout
    /// Server-Wire-Form: `HEALTH_CONNECT` (Server v1.42.0).
    /// Rows from the web Health Connect import. Read-only, never written by
    /// the app, never mirrored into Apple Health.
    case healthConnect
    /// Server-Wire-Form: `GARMIN` (Server v1.47.0, #162). Server-side pull,
    /// read-only, never written by the app, never mirrored into Apple Health.
    case garmin
    /// Server-Wire-Form: `TELEGRAM` (Server v1.19.2). Numerische Antwort auf
    /// eine Telegram-Erinnerung, aus dem chat-gebundenen Webhook geschrieben —
    /// kein Client-Write-Pfad.
    case telegram
    /// Server-Wire-Form: `MCP` (Server v1.22.0). Über die bestätigte
    /// MCP-Write-Fläche unter einem `health:write`-Token geschrieben — kein
    /// Client-Write-Pfad.
    case mcp
    /// Server-Wire-Form: `EXTERNAL` (Server-PR #892, iOS #106). Zeilen aus einem
    /// Ingest-Bearer-Token (Home-Assistant-Bridges, Waagen-Skripte). Kein
    /// Client darf diese Source *nennen* (nicht in
    /// `WRITABLE_MEASUREMENT_SOURCES`), aber der Wert gehört der Person und
    /// bleibt korrigierbar (#111, Server-PR #892:
    /// `USER_CORRECTABLE_MEASUREMENT_SOURCES`), siehe
    /// ``Measurement/isServerDerivedReadOnly``.
    case external
    case import_ = "import"
    /// A source value this build does not know (see
    /// `MeasurementDTO+UnknownType.swift`). Four times running, a source the
    /// server had shipped cost every row that carried it: `COMPUTED`, then
    /// `STRAVA`/`OURA`/`POLAR`/`NIGHTSCOUT`, then `TELEGRAM`/`MCP`, then
    /// `EXTERNAL`. Naming the source is still real work — the label, the
    /// filter chip, the read-only and mirror decisions all want a real answer —
    /// but the row no longer waits for it.
    case unknown
}
