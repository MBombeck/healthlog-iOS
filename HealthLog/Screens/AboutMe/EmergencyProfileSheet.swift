import SwiftUI

/// Edits the emergency profile (#280): three choices and three texts, in
/// the form of the other record sheets. Save is off until something changed;
/// only the changed fields are sent.
struct EmergencyProfileSheet: View {
    let store: EmergencyProfileStore
    let profile: EmergencyProfile

    @State private var draft: EmergencyProfileDraft

    init(store: EmergencyProfileStore, profile: EmergencyProfile) {
        self.store = store
        self.profile = profile
        _draft = State(initialValue: EmergencyProfileDraft(profile))
    }

    private var hasChanges: Bool {
        !draft.patch(from: profile).isEmpty
    }

    var body: some View {
        HLSheetScaffold(
            "emergencyProfile.title",
            action: .save(isEnabled: hasChanges) { await store.save(draft) },
            isDirty: hasChanges
        ) {
            Form {
                Group {
                    choicesSection
                    textSection(
                        "emergencyProfile.contacts",
                        placeholder: "emergencyProfile.contacts.placeholder",
                        text: $draft.contacts,
                        stored: profile.contacts,
                        max: EmergencyProfileDraft.contactsMax
                    )
                    textSection(
                        "emergencyProfile.implants",
                        placeholder: "emergencyProfile.implants.placeholder",
                        text: $draft.implants,
                        stored: profile.implants,
                        max: EmergencyProfileDraft.implantsMax
                    )
                    textSection(
                        "emergencyProfile.note",
                        placeholder: "emergencyProfile.note.placeholder",
                        text: $draft.note,
                        stored: profile.note,
                        max: EmergencyProfileDraft.noteMax
                    )
                    if let error = store.saveError {
                        Section { HLFormErrorText(error) }
                    }
                }
                .hlFormRowSurface()
            }
            .hlPageMargins()
        }
        .onAppear { store.clearSaveError() }
    }

    private var choicesSection: some View {
        Section {
            picker(
                "emergencyProfile.bloodType",
                selection: $draft.bloodType,
                values: EmergencyProfileCopy.choices(EmergencyBloodType.choices, stored: profile.bloodType),
                label: EmergencyProfileCopy.label
            )
            picker(
                "emergencyProfile.organDonor",
                selection: $draft.organDonor,
                values: EmergencyProfileCopy.choices(OrganDonorStatus.choices, stored: profile.organDonor),
                label: EmergencyProfileCopy.label
            )
            picker(
                "emergencyProfile.advanceDirective",
                selection: $draft.advanceDirective,
                values: EmergencyProfileCopy.choices(AdvanceDirectiveStatus.choices, stored: profile.advanceDirective),
                label: EmergencyProfileCopy.label
            )
        } footer: {
            Text("emergencyProfile.usage")
        }
    }

    private func picker<Value: Hashable>(
        _ title: LocalizedStringKey,
        selection: Binding<Value?>,
        values: [Value],
        label: @escaping (Value) -> String
    ) -> some View {
        Picker(selection: selection) {
            Text("emergencyProfile.value.none").tag(nil as Value?)
            ForEach(values, id: \.self) { value in
                Text(verbatim: label(value)).tag(Optional(value))
            }
        } label: {
            HLRowTitle(title)
        }
    }

    private func textSection(
        _ title: LocalizedStringKey,
        placeholder: LocalizedStringKey,
        text: Binding<String>,
        stored: EmergencyText,
        max: Int
    ) -> some View {
        Section {
            TextField(placeholder, text: text, axis: .vertical)
                .lineLimit(2 ... 6)
                .onChange(of: text.wrappedValue) { _, value in
                    if value.count > max { text.wrappedValue = String(value.prefix(max)) }
                }
                .accessibilityLabel(Text(title))
        } header: {
            Text(title)
        } footer: {
            if stored == .unreadable {
                Text("emergencyProfile.unreadable.hint")
            }
        }
    }
}
