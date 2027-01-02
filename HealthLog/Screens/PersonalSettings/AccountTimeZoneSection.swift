import SwiftUI

/// #282 — the account time zone in the profile editor.
///
/// One row with the zone the server keeps for the account (days, reminders,
/// reports), which opens a searchable list of zones. While this device stands
/// in a zone whose clock shows another time, the section asks once, quietly,
/// under the row whether the account should follow. "Not now" is remembered
/// for that device zone (``AccountTimeZonePrompt``).
struct AccountTimeZoneSection: View {
    @Environment(SettingsStore.self) private var settings
    /// Set by the answer, so the question leaves at once; the stored "No"
    /// keeps it away on the next visit.
    @State private var answered = false
    @State private var isMoving = false

    var body: some View {
        Section {
            NavigationLink {
                AccountTimeZonePickerScreen()
            } label: {
                LabeledContent {
                    Text(verbatim: zoneName(settings.resolvedProfileTimeZone))
                } label: {
                    HLRowTitle("settings.timeZone.title")
                }
            }
            .accessibilityIdentifier("editProfile.timeZoneRow")
            if !answered, settings.asksToFollowDeviceTimeZone() {
                followPrompt(device: .current)
            }
        } footer: {
            // No header: it would only repeat the row's title.
            Text("settings.timeZone.footer")
        }
        .hlFormRowSurface()
    }

    private func followPrompt(device: TimeZone) -> some View {
        VStack(alignment: .leading, spacing: HLSpace.sm) {
            Text("settings.timeZone.follow.prompt \(zoneName(device))")
                .fixedSize(horizontal: false, vertical: true)
            HLButtonPair {
                HLButton("settings.timeZone.follow.accept", variant: .primary, isLoading: isMoving) {
                    Task {
                        isMoving = true
                        let moved = await settings.setAccountTimeZone(device.identifier)
                        isMoving = false
                        if moved { answered = true }
                    }
                }
                .accessibilityIdentifier("editProfile.timeZone.follow.accept")
            } secondary: {
                HLButton("settings.timeZone.follow.decline", variant: .secondary) {
                    settings.declineDeviceTimeZone(device)
                    answered = true
                }
                .accessibilityIdentifier("editProfile.timeZone.follow.decline")
            }
        }
        .padding(.vertical, HLSpace.xs)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("editProfile.timeZone.follow")
    }

    private func zoneName(_ zone: TimeZone) -> String {
        AccountTimeZonePickerScreen.title(zone)
    }
}

/// The zones to pick from, searchable, the account's zone checked. A tap
/// sets it (``SettingsStore/setAccountTimeZone(_:)``) and goes back.
struct AccountTimeZonePickerScreen: View {
    @Environment(SettingsStore.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private static let zones = AccountTimeZonePrompt.pickerZones()

    /// A zone by its place ("New York"), as the sleep screen names one.
    static func title(_ zone: TimeZone) -> String {
        ReadingTimeZone.placeName(zone)
    }

    var body: some View {
        let current = settings.resolvedProfileTimeZone.identifier
        List {
            Section {
                ForEach(AccountTimeZonePrompt.filter(Self.zones, query: query), id: \.self) { identifier in
                    row(identifier, isSelected: identifier == current)
                }
            }
            .hlFormRowSurface()
        }
        .hlPageMargins()
        .navigationTitle(Text("settings.timeZone.title"))
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: Text("settings.timeZone.search"))
        .accessibilityIdentifier("editProfile.timeZonePicker")
    }

    @ViewBuilder
    private func row(_ identifier: String, isSelected: Bool) -> some View {
        if let zone = TimeZone(identifier: identifier) {
            HLChoiceRow(
                title: Text(verbatim: Self.title(zone)),
                detail: zone.localizedName(for: .generic, locale: .current).map { Text(verbatim: $0) },
                isSelected: isSelected
            ) {
                guard !isSelected else { return }
                Task { await settings.setAccountTimeZone(identifier) }
                dismiss()
            }
            .accessibilityIdentifier("editProfile.timeZonePicker.row")
        }
    }
}
