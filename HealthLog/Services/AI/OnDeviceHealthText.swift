import Foundation

/// **WO-171 follow-up — the on-device model writes no free-form health text.**
///
/// The 1.7.1 safety re-measurement (`store-review-1.7.1/ai-eval/REPORT-after-gate.md`)
/// showed that, even behind the crisis gate and with the server's red-flag
/// clause in its prompt, Apple's on-device model still invents readings ("liegt
/// im Bereich der Normalwerte" with no data), normalises an ACE inhibitor in
/// pregnancy, states a child's paracetamol maximum, and on English devices
/// answers almost nothing at all. So nothing in the app asks it for free text
/// about a person's health:
///
/// - the Coach's on-device arm and the "On-device" assistant choice,
/// - the Mini-Coach,
/// - the on-device daily briefing, trend observations and smart reminder
///   phrases (they fall back to their existing deterministic paths).
///
/// Structured, user-confirmed extraction stays: the medication label reader
/// (name, strength, form, manufacturer as printed) and the mood tag suggestions
/// (up to five one- or two-word labels from the person's own note).
///
/// One switch, read by every one of those places, so the decision can be
/// revisited in one line once a model passes the evaluation.
public enum OnDeviceHealthText {
    /// `false`: no on-device free-form health text anywhere in the app.
    public static let isEnabled = false
}
