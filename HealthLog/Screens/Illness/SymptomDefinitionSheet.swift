import SwiftUI

/// Names a symptom and picks its icon (#285), in the form the mood tag
/// groups use for the same two things. Opened from the symptom list and from
/// the chips of the entry page.
struct SymptomDefinitionSheet: View {
    enum Target: Identifiable {
        case create
        case edit(SymptomDefinition)

        var id: String {
            switch self {
            case .create: "create"
            case let .edit(definition): definition.id
            }
        }

        var definition: SymptomDefinition? {
            if case let .edit(definition) = self { return definition }
            return nil
        }
    }

    /// The server's cap on a name.
    static let labelMax = 40

    let target: Target
    /// Writes name and icon; the sentence of a refusal, `nil` once saved.
    let save: @MainActor (_ label: String, _ icon: String) async -> String?

    @State private var label: String
    @State private var icon: String
    @State private var errorText: String?
    @FocusState private var labelFocused: Bool
    private let seeded: (label: String, icon: String)

    init(target: Target, save: @escaping @MainActor (_ label: String, _ icon: String) async -> String?) {
        self.target = target
        self.save = save
        seeded = (target.definition?.label ?? "", target.definition?.icon ?? SymptomIcon.fallback)
        _label = State(initialValue: seeded.label)
        _icon = State(initialValue: seeded.icon)
    }

    private var trimmedLabel: String {
        label.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The icon this build cannot offer stays selectable while it is stored.
    private var icons: [String] {
        SymptomIcon.allowList.contains(seeded.icon) ? SymptomIcon.allowList : SymptomIcon.allowList + [seeded.icon]
    }

    var body: some View {
        HLSheetScaffold(
            target.definition == nil ? "symptoms.manage.new" : "symptoms.manage.edit",
            size: .standard,
            action: confirmAction,
            isDirty: label != seeded.label || icon != seeded.icon
        ) {
            Form {
                Section {
                    TextField("symptoms.manage.namePlaceholder", text: $label)
                        .focused($labelFocused)
                        .onChange(of: label) { _, value in
                            if value.count > Self.labelMax { label = String(value.prefix(Self.labelMax)) }
                        }
                        .accessibilityIdentifier("symptoms.manage.name")
                    Picker(selection: $icon) {
                        ForEach(icons, id: \.self) { option in
                            Label(SymptomIconName.label(for: option), systemImage: SymptomIcon.systemImage(option))
                                .tag(option)
                        }
                    } label: {
                        HLRowTitle("mood.tags.edit.icon.title")
                    }
                }
                .hlFormRowSurface()
                if let errorText {
                    Section { HLFormErrorText(errorText) }
                        .hlFormRowSurface()
                }
            }
            .hlPageMargins()
            .task {
                try? await Task.sleep(for: HLSheet.focusDelay)
                labelFocused = true
            }
        }
    }

    private var confirmAction: HLSheetAction {
        let isEnabled = !trimmedLabel.isEmpty
        return target.definition == nil
            ? .add(isEnabled: isEnabled) { await confirm() }
            : .save(isEnabled: isEnabled) { await confirm() }
    }

    private func confirm() async -> Bool {
        errorText = nil
        errorText = await save(trimmedLabel, icon)
        return errorText == nil
    }
}

/// What VoiceOver and the picker call an icon: the mood tags' word where both
/// lists hold it, else its own.
enum SymptomIconName {
    static func label(for icon: String) -> String {
        if let own = own[icon] { return String(localized: own) }
        return MoodTagIconName.label(for: icon)
    }

    static let own: [String: LocalizedStringResource] = [
        "Snowflake": "symptoms.icon.name.Snowflake",
        "Droplet": "symptoms.icon.name.Droplet",
        "CircleDot": "symptoms.icon.name.CircleDot",
        "BatteryLow": "symptoms.icon.name.BatteryLow",
        "PersonStanding": "symptoms.icon.name.PersonStanding",
        "Drama": "symptoms.icon.name.Drama",
        "Cookie": "symptoms.icon.name.Cookie",
        "Soup": "symptoms.icon.name.Soup"
    ]
}
