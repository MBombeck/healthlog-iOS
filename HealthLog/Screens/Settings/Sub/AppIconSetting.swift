import Observation
import SwiftUI
import UIKit

/// The home screen icon the person picks under Settings > Appearance.
///
/// Each alternate is an icon set in `Assets.xcassets` named in
/// `ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES` (project.yml); actool
/// writes those names into the built Info.plist under
/// `CFBundleIcons/CFBundleAlternateIcons`. The preview is its own image
/// asset (`AppIconPreview/…`) with the icon shape baked in, because a menu
/// item draws a plain image and drops any clip shape.
///
/// A new icon is one case here: its icon set `AppIcon<Name>`, its preview
/// `AppIconPreview/<Name>` and its name `settings.appIcon.<case>` follow from
/// the case, and the picker (``AppIconPickerRow``) lists every case.
enum AppIconChoice: String, CaseIterable, Identifiable, Sendable {
    case standard
    case light
    case christmas
    case cyber
    case gold

    var id: String {
        rawValue
    }

    /// The part of the asset names that names this icon ("Christmas").
    nonisolated var assetName: String {
        self == .standard ? "Default" : rawValue.prefix(1).uppercased() + rawValue.dropFirst()
    }

    /// The name `setAlternateIconName(_:)` takes; `nil` is the primary icon.
    nonisolated var alternateIconName: String? {
        self == .standard ? nil : "AppIcon\(assetName)"
    }

    /// Reads what `UIApplication.alternateIconName` reports. A name the app no
    /// longer ships falls back to the primary icon, which is what iOS shows.
    nonisolated init(alternateIconName: String?) {
        self = Self.allCases.first { $0.alternateIconName == alternateIconName } ?? .standard
    }

    /// Catalog key of the name in the picker.
    var label: String {
        "settings.appIcon.\(rawValue)"
    }

    var previewImage: String {
        "AppIconPreview/\(assetName)"
    }
}

/// The App icon row: its title and the chosen icon's name, always on one line
/// each (Alex, 29 Nov 2026: "Weihnachten" broke into two lines).
///
/// The system menu picker gave its label only the room the title left and
/// wrapped the name under the preview it carried. Here the name stands alone
/// with the menu's chevrons, its previews only in the open menu, and the row
/// puts the name under the title when the two do not fit side by side (a
/// long name, a large text size, the narrowest phone). Only a name wider than
/// the whole row shrinks, never wraps.
struct AppIconPickerRow: View {
    let setting: AppIconSetting

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: HLSpace.md) {
                title
                Spacer(minLength: 0)
                picker
            }
            VStack(alignment: .leading, spacing: HLSpace.xs) {
                title
                picker
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var title: some View {
        Text("settings.appIcon")
            .hlText(.rowTitle)
            .lineLimit(1)
            .minimumScaleFactor(Self.nameMinimumScale)
    }

    private var picker: some View {
        Menu {
            Picker(
                selection: Binding(
                    get: { setting.choice },
                    set: { choice in Task { await setting.select(choice) } }
                )
            ) {
                ForEach(AppIconChoice.allCases) { option in
                    Label {
                        Text(LocalizedStringKey(option.label))
                    } icon: {
                        Image(option.previewImage)
                    }
                    .tag(option)
                }
            } label: {
                Text("settings.appIcon")
            }
            .pickerStyle(.inline)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: HLSpace.xxs) {
                Text(LocalizedStringKey(setting.choice.label))
                    .lineLimit(1)
                    .minimumScaleFactor(Self.nameMinimumScale)
                Image(systemName: "chevron.up.chevron.down")
                    .imageScale(.small)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityLabel(Text("settings.appIcon"))
        .accessibilityValue(Text(LocalizedStringKey(setting.choice.label)))
        .accessibilityIdentifier("settings.dashboard.appIconPicker")
    }

    /// How far a name may shrink before it would have to wrap. Reached only
    /// by a name wider than the whole row.
    static let nameMinimumScale: CGFloat = 0.7
}

/// The part of `UIApplication` the icon setting uses, so tests can stand in.
@MainActor
protocol AppIconSwitching: AnyObject {
    var supportsAlternateIcons: Bool { get }
    var alternateIconName: String? { get }
    func setAlternateIconName(_ alternateIconName: String?) async throws
}

extension UIApplication: AppIconSwitching {}

/// State of the App icon row: the current choice as iOS reports it, and a
/// quiet failure line when a switch did not take.
@MainActor
@Observable
final class AppIconSetting {
    @ObservationIgnored private let icons: any AppIconSwitching
    private(set) var choice: AppIconChoice
    private(set) var didFail = false

    init(icons: any AppIconSwitching = UIApplication.shared) {
        self.icons = icons
        choice = AppIconChoice(alternateIconName: icons.alternateIconName)
    }

    /// `false` where the platform cannot swap icons (an iPhone app on a Mac):
    /// the row is not shown there.
    var isAvailable: Bool {
        icons.supportsAlternateIcons
    }

    func select(_ newChoice: AppIconChoice) async {
        guard newChoice != choice else { return }
        choice = newChoice
        didFail = false
        do {
            try await icons.setAlternateIconName(newChoice.alternateIconName)
        } catch {
            // Show what is really on the home screen, not the wish.
            choice = AppIconChoice(alternateIconName: icons.alternateIconName)
            didFail = true
        }
    }
}
