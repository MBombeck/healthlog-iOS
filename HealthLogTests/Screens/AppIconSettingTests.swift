// App-target UI and bundle checks, which the SPM library build has no part of.
#if !SWIFT_PACKAGE && canImport(UIKit)

    import Foundation
    @testable import HealthLog
    import Testing
    import UIKit

    /// The App icon row in Settings > Appearance: name to value, state from
    /// `alternateIconName`, the quiet failure line, and that the built bundle
    /// really carries both alternates.
    @MainActor
    @Suite("App icon setting")
    struct AppIconSettingTests {
        @MainActor
        private final class FakeIcons: AppIconSwitching {
            var supportsAlternateIcons = true
            var alternateIconName: String?
            var failure: (any Error)?
            private(set) var requested: [String?] = []

            init(current: String? = nil) {
                alternateIconName = current
            }

            func setAlternateIconName(_ alternateIconName: String?) async throws {
                requested.append(alternateIconName)
                if let failure { throw failure }
                self.alternateIconName = alternateIconName
            }
        }

        private struct Refused: Error {}

        // MARK: - Choice

        @Test("Each choice maps to its icon set name, the default to nil")
        func namesMapToValues() {
            #expect(AppIconChoice.standard.alternateIconName == nil)
            #expect(AppIconChoice.light.alternateIconName == "AppIconLight")
            #expect(AppIconChoice.christmas.alternateIconName == "AppIconChristmas")
            #expect(AppIconChoice.cyber.alternateIconName == "AppIconCyber")
            #expect(AppIconChoice.gold.alternateIconName == "AppIconGold")
            #expect(AppIconChoice.allCases == [.standard, .light, .christmas, .cyber, .gold])
        }

        @Test("Name, preview and icon set follow from the case, so a new icon is one case")
        func namesFollowTheCase() {
            #expect(AppIconChoice.standard.previewImage == "AppIconPreview/Default")
            #expect(AppIconChoice.christmas.previewImage == "AppIconPreview/Christmas")
            #expect(AppIconChoice.gold.label == "settings.appIcon.gold")
            #expect(AppIconChoice.cyber.label == "settings.appIcon.cyber")
        }

        // MARK: - One line

        /// Alex, 29 Nov 2026: with "Weihnachten" chosen the picker broke into
        /// two lines. The row now puts the name under its title when the two
        /// do not fit side by side, so the name has the whole row. On the
        /// narrowest phone (SE, 375 pt) that row holds every name in every
        /// language up to the accessibility size AX3 without shrinking; above
        /// it the name shrinks a little (at most to 70 %), it never wraps.
        @Test(
            "Every icon name fits the row of the narrowest phone in one line",
            arguments: ["de", "en", "nl", "ko", "es"]
        )
        func namesFitOneLine(language: String) throws {
            let path = try #require(Bundle.main.path(forResource: language, ofType: "lproj"))
            let bundle = try #require(Bundle(path: path))
            let chevron: CGFloat = 24
            let row = 375 - 2 * HLLayout.pageMargin - 2 * HLLayout.cardInset - chevron
            for size in [UIContentSizeCategory.large, .extraExtraExtraLarge, .accessibilityMedium, .accessibilityLarge] {
                let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: UITraitCollection(preferredContentSizeCategory: size))
                for choice in AppIconChoice.allCases {
                    let name = bundle.localizedString(forKey: choice.label, value: nil, table: "Localizable")
                    #expect(name != choice.label, "no \(language) name for \(choice)")
                    let width = (name as NSString).size(withAttributes: [.font: font]).width
                    #expect(width <= row, "\(language) \(name) is \(width) pt at \(size.rawValue), the row \(row)")
                    let largest = UIFont.preferredFont(
                        forTextStyle: .body,
                        compatibleWith: UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge)
                    )
                    let widest = (name as NSString).size(withAttributes: [.font: largest]).width
                    #expect(widest * AppIconPickerRow.nameMinimumScale <= row, "\(name) does not fit even shrunk at AX5")
                }
            }
        }

        @Test("The reported name reads back to its choice", arguments: AppIconChoice.allCases)
        func roundTrip(choice: AppIconChoice) {
            #expect(AppIconChoice(alternateIconName: choice.alternateIconName) == choice)
        }

        @Test("An unknown icon name reads as the default")
        func unknownNameFallsBack() {
            #expect(AppIconChoice(alternateIconName: "AppIconRetired") == .standard)
        }

        // MARK: - Setting

        @Test("An existing install without an alternate starts on the default")
        func existingInstallStartsOnDefault() {
            let setting = AppIconSetting(icons: FakeIcons())
            #expect(setting.choice == .standard)
            #expect(setting.didFail == false)
            #expect(setting.isAvailable)
        }

        @Test("The current state comes from alternateIconName")
        func stateFromSystem() {
            #expect(AppIconSetting(icons: FakeIcons(current: "AppIconChristmas")).choice == .christmas)
            #expect(AppIconSetting(icons: FakeIcons(current: "AppIconLight")).choice == .light)
            #expect(AppIconSetting(icons: FakeIcons(current: "AppIconGold")).choice == .gold)
        }

        @Test("Picking a choice asks iOS for its name, the default for nil")
        func selectSwitches() async {
            let icons = FakeIcons()
            let setting = AppIconSetting(icons: icons)
            await setting.select(.light)
            #expect(setting.choice == .light)
            await setting.select(.standard)
            #expect(setting.choice == .standard)
            #expect(icons.requested == ["AppIconLight", nil])
            #expect(setting.didFail == false)
        }

        @Test("Picking the current choice does nothing")
        func selectSameIsNoOp() async {
            let icons = FakeIcons(current: "AppIconLight")
            let setting = AppIconSetting(icons: icons)
            await setting.select(.light)
            #expect(icons.requested.isEmpty)
        }

        @Test("A refused switch shows the real icon and the quiet line, the next success clears it")
        func failureRevertsAndReports() async {
            let icons = FakeIcons(current: "AppIconLight")
            icons.failure = Refused()
            let setting = AppIconSetting(icons: icons)
            await setting.select(.christmas)
            #expect(setting.choice == .light)
            #expect(setting.didFail)

            icons.failure = nil
            await setting.select(.christmas)
            #expect(setting.choice == .christmas)
            #expect(setting.didFail == false)
        }

        @Test("Without alternate icon support the row is not offered")
        func unavailableHidesRow() {
            let icons = FakeIcons()
            icons.supportsAlternateIcons = false
            #expect(AppIconSetting(icons: icons).isAvailable == false)
        }

        // MARK: - Built bundle

        @Test("The built Info.plist lists both alternates under CFBundleIcons")
        func bundleListsAlternates() throws {
            let icons = try #require(Bundle.main.infoDictionary?["CFBundleIcons"] as? [String: Any])
            let alternates = try #require(icons["CFBundleAlternateIcons"] as? [String: Any])
            for name in AppIconChoice.allCases.compactMap(\.alternateIconName) {
                #expect(alternates[name] != nil, "missing alternate \(name)")
            }
            let primary = try #require(icons["CFBundlePrimaryIcon"] as? [String: Any])
            #expect(primary["CFBundleIconName"] as? String == "AppIcon")
        }

        @Test("Every choice has its own preview image", arguments: AppIconChoice.allCases)
        func previewImagesShip(choice: AppIconChoice) {
            #expect(UIImage(named: choice.previewImage) != nil)
        }
    }

#endif
