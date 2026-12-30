#!/usr/bin/env bash
# Self-test of the lint rules that hold a mistake which came back more than
# once: each rule finds the wrong form and leaves the right one alone. A regex
# that no longer matches is silent, so without this nobody would notice.
#
# Usage: scripts/test-lint-rules.sh        (needs swiftlint)
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
command -v swiftlint >/dev/null || { echo "test-lint-rules: swiftlint is not installed" >&2; exit 2; }
root="$(mktemp -d "${TMPDIR:-/tmp}/lint-rules.XXXXXX")"
trap 'rm -rf -- "$root"' EXIT
mkdir -p "$root/HealthLogTests" "$root/HealthLog/Screens" "$root/HealthLog/Services"

cat >"$root/HealthLogTests/Waits.swift" <<'SWIFT'
func waits() async throws {
    try await Task.sleep(for: .milliseconds(50))
    #expect(done)

    try? await Task.sleep(nanoseconds: 50_000_000)

    // the drain has run by now
    #expect(calls == 1)
    await Task.sleep(1)
    let row = try #require(rows.first)
    #expect(await eventually { done })
    #expect(await stays { !failed })
    for _ in 0 ..< 10 where !done {
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(done)
    stub.answer { try await Task.sleep(for: .milliseconds(5)) }
    #expect(done)
}

func folders() {
    let a = FileManager.default.temporaryDirectory.appendingPathComponent("fixed")
    let b = URL.temporaryDirectory.appending(path: "fixed")
    let c = NSTemporaryDirectory() + "fixed"
    let d = URL(filePath: "/tmp").appending(path: "fixed")
    let e = URL.temporaryDirectory.appending(path: "run-\(UUID().uuidString)")
    let f = "/tmpfile"
}
SWIFT
cat >"$root/HealthLog/Services/Callbacks.swift" <<'SWIFT'
@MainActor func callbacks() {
    node.installTap(onBus: 0, bufferSize: 1024, format: node.outputFormat(forBus: 0)) { buffer, _ in
        use(buffer)
    }
    task = recognizer.recognitionTask(with: request, resultHandler: { _, _ in })
    SFSpeechRecognizer.requestAuthorization { _ in }
    scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) { _ in }
    controller.completionWithItemsHandler = { _, _, _, _ in done() }

    node.installTap(onBus: 0, bufferSize: 1024, format: format, block: Self.makeTapBlock(for: request))
    task = recognizer.recognitionTask(with: request, resultHandler: Self.makeResultHandler())
    if task == nil { return }
    controller.completionWithItemsHandler = Self.completionHandler(done)
    // installTap(onBus: 0) { buffer in }
}
SWIFT
cat >"$root/HealthLog/Services/WidgetSnapshotWriter+Test.swift" <<'SWIFT'
func make(from score: Int?, asOf: Date = .now) {}
func read(scoreAsOf: Date? = Date()) {}
func plain(asOf: Date, now: Date = .now, recordedAt: Date = .now) {}
let partial = Snapshot(steps: 1, generatedAt: now)
let whole = Snapshot(steps: 1, generatedAt: mapped.generatedAt)
let kept = Snapshot(steps: 1, generatedAt: current.generatedAt)
SWIFT
cat >"$root/HealthLog/Screens/Dose.swift" <<'SWIFT'
let a = Text(medication.dose)
let b = List(detail: \.dose)
let c = Text(medication.shownDose)
let d = medication.dose.isEmpty
let e = Text("med.dose.state.taken")
let f = running.map(\.dose)
let g = Text("\(med.dose), daily")
let h = option.currentMedication?.dose
let i = medications.map(\.dose)
let j = Text(MedicationDoseText.shown(row.dose))
SWIFT
mkdir -p "$root/HealthLog/Stores" "$root/HealthLog/Services/PDF"
cat >"$root/HealthLog/Services/PDF/Report.swift" <<'SWIFT'
draw(text: row.shownDose)
draw(text: MedicationDoseText.shown(row.dose))
draw(text: String(localized: "report.title"))
draw(text: "\(value) \(kind.unit)")
draw(text: DoctorReportStrings.dose(med.dose, spec.cover.locale))
draw(text: MedicationDoseText.shown(stored, locale: locale, bundle: bundle))
draw(text: String(localized: key, bundle: bundle))
draw(text: kind.unit(in: bundle))
draw(text: DoctorReportStrings.text(.title, locale))
SWIFT
cat >"$root/HealthLog/Services/Dose.swift" <<'SWIFT'
content.body = medication.dose
content.body = medication.shownDose
SWIFT
cat >"$root/HealthLog/Stores/Dose.swift" <<'SWIFT'
let copy = Medication(dose: medication.dose)
SWIFT

want="$(sort <<'LIST'
HealthLog/Screens/Dose.swift:1 shown_dose
HealthLog/Screens/Dose.swift:2 shown_dose
HealthLog/Screens/Dose.swift:7 shown_dose
HealthLog/Screens/Dose.swift:8 shown_dose
HealthLog/Screens/Dose.swift:9 shown_dose
HealthLog/Services/Dose.swift:1 shown_dose
HealthLog/Services/PDF/Report.swift:1 report_language
HealthLog/Services/PDF/Report.swift:2 report_language
HealthLog/Services/PDF/Report.swift:3 report_language
HealthLog/Services/PDF/Report.swift:4 report_language
HealthLog/Services/Callbacks.swift:2 system_callback_literal
HealthLog/Services/Callbacks.swift:5 system_callback_literal
HealthLog/Services/Callbacks.swift:6 system_callback_literal
HealthLog/Services/Callbacks.swift:7 system_callback_literal
HealthLog/Services/Callbacks.swift:8 system_callback_literal
HealthLog/Services/WidgetSnapshotWriter+Test.swift:1 value_age_default
HealthLog/Services/WidgetSnapshotWriter+Test.swift:2 value_age_default
HealthLog/Services/WidgetSnapshotWriter+Test.swift:4 widget_snapshot_stamp
HealthLogTests/Waits.swift:2 fixed_wait_before_expectation
HealthLogTests/Waits.swift:5 fixed_wait_before_expectation
HealthLogTests/Waits.swift:22 shared_test_folder
HealthLogTests/Waits.swift:23 shared_test_folder
HealthLogTests/Waits.swift:24 shared_test_folder
HealthLogTests/Waits.swift:25 shared_test_folder
LIST
)"
rules='fixed_wait_before_expectation|shared_test_folder|system_callback_literal|value_age_default|widget_snapshot_stamp|shown_dose|report_language'
got="$(cd "$root" && swiftlint lint --quiet --no-cache --config "$here/.swiftlint.yml" 2>/dev/null |
    sed -nE "s#^.*/(HealthLog[^:]*):([0-9]+):.*\(($rules)\)\$#\1:\2 \3#p" | sort -u || true)"

if [[ "$got" != "$want" ]]; then
    echo "test-lint-rules: FAIL (< wanted, > reported)" >&2
    diff <(printf '%s\n' "$want") <(printf '%s\n' "$got") >&2 || true
    exit 1
fi
echo "test-lint-rules: PASS ($(printf '%s\n' "$want" | wc -l | tr -d ' ') findings, every counter-example left alone)"
