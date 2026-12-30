import AppIntents

// The two settings of "My value" next to its metric (#369). Compiled into
// the widget extension of the iPhone and of the Watch, so both offer the same
// choices; each reads the words from its own catalog.

extension WidgetValueLook: AppEnum {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "widget.value.look")

    static let caseDisplayRepresentations: [WidgetValueLook: DisplayRepresentation] = [
        .automatic: DisplayRepresentation(title: "widget.value.look.automatic"),
        .valueOnly: DisplayRepresentation(title: "widget.value.look.value_only"),
        .withTrend: DisplayRepresentation(title: "widget.value.look.with_trend")
    ]
}

extension WidgetValueTap: AppEnum {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "widget.value.tap")

    static let caseDisplayRepresentations: [WidgetValueTap: DisplayRepresentation] = [
        .log: DisplayRepresentation(title: "widget.value.tap.log"),
        .view: DisplayRepresentation(title: "widget.value.tap.view")
    ]
}

extension WidgetValueChoice.Group {
    /// The heading over this part of the list.
    var title: LocalizedStringResource {
        switch self {
        case .body: "widget.value.group.body"
        case .restAndMood: "widget.value.group.rest_and_mood"
        case .own: "widget.value.group.own"
        }
    }
}
