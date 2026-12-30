import SwiftUI

// MARK: - Workout enrichment sections (7.8 — #67)

/// Split note (file_length-discipline): the server-enrichment surfaces
/// (per-km splits, own-history comparison) plus the HR-zone derivation
/// helpers live here so `WorkoutDetailView.swift` stays under the 600-line
/// cap. Pure section move — the `body` in the main file references these
/// members across the extension boundary (same type, same module).
extension WorkoutDetailView {
    // MARK: - HR-zone derivation

    /// Resolve the zone slices to render: the server-computed `zones` win when
    /// present (they carry the `tanaka` computed path too, not just WHOOP), else
    /// the legacy `metadata.zoneDurations` WHOOP map. Positive-only, ordered by
    /// zone index. `nonisolated` — pure derive helper, exercised off-main in
    /// tests.
    nonisolated static func resolvedZones(from workout: WorkoutListEntryDTO) -> [HRZone] {
        if let server = workout.zones, !server.zones.isEmpty {
            // Apple's zones take the same colours from the server as from the phone.
            let onRamp = server.source != nil || server.zones.count > 5
            let mapped = server.zones.compactMap { band -> HRZone? in
                guard band.seconds > 0 else { return nil }
                return HRZone(
                    index: band.zone,
                    label: zoneLabel(band.zone),
                    seconds: band.seconds,
                    ramp: onRamp ? HRZone.ramp(band.zone, of: server.zones.count) : nil
                )
            }
            .sorted { $0.index < $1.index }
            if !mapped.isEmpty { return mapped }
        }
        return orderedZones(from: workout.metadata?.zoneDurations)
    }

    /// Map the raw `zoneDurations` dict (WHOOP: `zone_zero_milli` …
    /// `zone_five_milli`, milliseconds) into an ordered, labelled, positive-only
    /// list. Sorting by the canonical zone order keeps zone-0 → zone-5 left to
    /// right regardless of dict iteration order.
    nonisolated static func orderedZones(from raw: [String: Double]?) -> [HRZone] {
        guard let raw else { return [] }
        return raw.compactMap { key, millis -> HRZone? in
            guard millis > 0, let index = zoneIndex(for: key) else { return nil }
            return HRZone(index: index, label: zoneLabel(index), seconds: millis / 1000)
        }
        .sorted { $0.index < $1.index }
    }

    /// Parse the zone index out of a WHOOP-style key (`zone_three_milli` → 3).
    ///
    /// Strips the leading `zone` token BEFORE matching number words — otherwise
    /// the literal `"zone"` substring contains `"one"` and every key would
    /// resolve to 1. Matches the remainder against the worded ordinal, then
    /// falls back to a trailing digit (`zone_3`).
    nonisolated static func zoneIndex(for key: String) -> Int? {
        let lowered = key.lowercased()
        // Drop the leading "zone" so "zone_one" → "_one_" and "zone_..." can't
        // false-match the "one" inside "zone".
        let remainder = lowered.replacingOccurrences(of: "zone", with: "")
        let words: [(String, Int)] = [
            ("zero", 0), ("one", 1), ("two", 2), ("three", 3), ("four", 4), ("five", 5)
        ]
        for (word, idx) in words where remainder.contains(word) {
            return idx
        }
        // Fallback: a trailing digit (`zone_3`).
        if let digit = remainder.last(where: \.isNumber), let idx = Int(String(digit)) { return idx }
        return nil
    }

    nonisolated static func zoneLabel(_ index: Int) -> String {
        "Z\(index)"
    }

    // MARK: - Splits section (server-computed per-km splits)

    /// Per-kilometre splits from the server `splits[]`, one shared row each:
    /// the km index with the unit-adapted pace (min/km, min/mi) under it, the
    /// split duration as the value. Hidden for indoor / route-less workouts
    /// (server sends nil / empty).
    @ViewBuilder
    var splitsSection: some View {
        if let splits = resolved.splits, !splits.isEmpty {
            HLCard("workout.splits.title", layout: .rows) {
                ForEach(splits) { split in
                    HLRow(
                        title: Text("workout.splits.km \(split.km)"),
                        detail: WorkoutFormatter.paceLabel(secondsPerKm: Double(split.paceSecPerKm)).map { Text($0) },
                        value: WorkoutFormatter.duration(split.durationSec).map { Text($0) }
                    )
                }
            }
        }
    }

    // MARK: - Sport-context section (own-history comparison)

    /// Muted comparison line against the user's own 180-day average for this
    /// sport (server `sportContext`). Comparison is to own history only — never
    /// a population band. Hidden when the server sends no baseline.
    @ViewBuilder
    var sportContextSection: some View {
        // Guard on the avg duration (a real baseline always has one) rather than
        // `ctx.count` — the count is a session tally, not a collection size.
        if let ctx = resolved.sportContext, ctx.avgDurationSec > 0 {
            HLCard("workout.sportContext.title \(ctx.count)") {
                VStack(alignment: .leading, spacing: HLSpace.sm) {
                    HStack(spacing: HLLayout.statCellGap) {
                        if let dur = WorkoutFormatter.duration(ctx.avgDurationSec) {
                            sportContextStat(labelKey: "Duration", value: dur)
                        }
                        if let dist = ctx.avgDistanceM, dist > 0 {
                            sportContextStat(
                                labelKey: "Distance",
                                value: WorkoutFormatter.distanceLabel(metres: dist)
                            )
                        }
                        if let hr = ctx.avgAvgHr, hr > 0 {
                            sportContextStat(labelKey: "workout.stat.avgHeartRate", value: "\(Int(hr.rounded())) bpm")
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// A raster cell in the compact value form: label over figure. The
    /// figures are preformatted (a stopwatch length, a distance), so they take
    /// the compact value role directly.
    private func sportContextStat(labelKey: LocalizedStringKey, value: String) -> some View {
        VStack(alignment: .leading, spacing: HLSpace.xxs) {
            Text(labelKey)
                .font(.hlCaption)
                .foregroundStyle(HLText.secondary)
            Text(value)
                .hlText(.compactValue)
        }
    }
}
