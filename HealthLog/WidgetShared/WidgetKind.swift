import Foundation

/// **Stable widget `kind` identifiers.**
///
/// Shared by the app (which reloads timelines by kind via
/// `WidgetCenter.shared.reloadTimelines(ofKind:)`) and the extension
/// (which declares each `Widget` with the matching `kind:`). Keeping the
/// strings here is the single source of truth so a reload and a widget
/// declaration can never disagree on the identifier.
public enum WidgetKind {
    /// The next-scheduled-dose widget (small / medium / Lock-Screen
    /// accessories) with the interactive "Genommen" button.
    public static let nextDose = "dev.healthlog.app.widgets.next-dose"

    /// Today's-adherence compliance-ring widget (small / accessoryCircular).
    public static let compliance = "dev.healthlog.app.widgets.compliance"

    /// The "Erfassen" Control Center / Action-Button
    /// control that opens the app's capture flow (``OpenCaptureIntent``).
    public static let captureControl = "dev.healthlog.app.widgets.control.capture"

    /// The "Nächste Dosis – Genommen" control that
    /// one-tap marks the next due dose taken (``MarkNextDoseTakenIntent``).
    public static let markNextDoseControl = "dev.healthlog.app.widgets.control.next-dose-taken"

    /// The "Stimmung erfassen" Control Center /
    /// Action-Button control that opens the app's mood quick-entry sheet
    /// (``LogMoodControlIntent``).
    public static let logMoodControl = "dev.healthlog.app.widgets.control.log-mood"

    /// The interactive Home / Lock-Screen mood widget
    /// (recent mood glance + a tap-a-face quick-log row).
    public static let mood = "dev.healthlog.app.widgets.mood"

    /// "My rings" (#379). The identifier is the one of the health score
    /// widget it grew out of, so a widget placed before keeps its place and,
    /// without a choice, its look.
    public static let healthScore = "dev.healthlog.app.widgets.health-score"

    /// **v0.15 companion-#3** — the latest-measurement glance widget
    /// (systemSmall + accessoryRectangular + accessoryInline). Shows the most
    /// recent reading for the default metric — value + unit + relative time.
    public static let latestMeasurement = "dev.healthlog.app.widgets.latest-measurement"

    /// "My overview" (#370, #379): freely chosen slots, small, medium and
    /// large.
    public static let overview = "dev.healthlog.app.widgets.overview"
}
