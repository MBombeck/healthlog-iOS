// App-target UI and bundle checks, which the SPM library build has no part of.
#if !SWIFT_PACKAGE && canImport(UIKit)

    import Foundation
    @testable import HealthLog
    import SwiftUI
    import Testing
    import UIKit

    /// The lock screen and the app-switcher cover show the app's heart (the
    /// `HeartMark` vector), not an SF Symbol, and the heart stands in the exact
    /// middle in both states, so switching between them moves nothing.
    /// Variant D: the cover is the heart alone; the lock adds only a quiet
    /// line at the foot and the sign-out symbol at the top trailing corner,
    /// and the whole surface unlocks.
    @MainActor
    @Suite("Root privacy shield heart")
    struct RootPrivacyShieldHeartTests {
        private static let size = CGSize(width: 390, height: 844)
        private static let hint = "Face ID, Touch ID or device passcode are unavailable on this device. Please enable them in the iPhone Settings or sign out here."

        @Test("The shield draws the HeartMark asset; the only SF Symbol is the sign-out glyph")
        func usesHeartMarkAsset() throws {
            #expect(HeartMarkView.assetName == "HeartMark")
            let source = try Self.source("HealthLog/App/RootPrivacyShield.swift")
            #expect(!source.contains("heart.text.square.fill"))
            #expect(!source.contains("lock.shield.fill"))
            #expect(!source.contains("Image(systemName:"))
            #expect(source.contains("HeartMarkView()"))
            #expect(RootPrivacyShield.signOutSymbol == "rectangle.portrait.and.arrow.right")
        }

        @Test("HeartMark ships as a template image")
        func heartMarkIsTemplate() throws {
            let image = try #require(UIImage(named: HeartMarkView.assetName))
            #expect(image.renderingMode == .alwaysTemplate)
        }

        @Test(
            "Cover and lock show the heart pixel for pixel at the same place, in the exact middle",
            arguments: [ColorScheme.light, .dark]
        )
        func heartDoesNotMove(scheme: ColorScheme) throws {
            let cover = try Self.render(Self.shield(.inactive, scheme: scheme))
            for hint in [nil, Self.hint] {
                let locked = try Self.render(Self.shield(.biometricLocked, scheme: scheme, hint: hint))
                // The heart's band, with room above and below, is the same.
                let top = Int(Self.size.height / 2 - HLIconSize.cover / 2 - HLSpace.lg)
                let bottom = Int(Self.size.height / 2 + HLIconSize.cover / 2 + HLSpace.lg)
                let rowBytes = Int(Self.size.width) * 4
                #expect(Array(cover.rgba[top * rowBytes ..< bottom * rowBytes]) == Array(locked.rgba[top * rowBytes ..< bottom * rowBytes]))
            }
            // And the heart is really drawn there, centred both ways.
            let background = cover.pixel(x: 4, y: 4)
            let box = try #require(cover.bounds { $0 != background })
            #expect(abs(box.midX - Self.size.width / 2) <= 1.5)
            #expect(abs(box.midY - Self.size.height / 2) <= 1.5)
        }

        @Test("The cover is the heart alone: no text, no button", arguments: [ColorScheme.light, .dark])
        func coverIsHeartOnly(scheme: ColorScheme) throws {
            let cover = try Self.render(Self.shield(.inactive, scheme: scheme))
            let background = cover.pixel(x: 4, y: 4)
            let box = try #require(cover.bounds { $0 != background })
            #expect(box.height <= HLIconSize.cover + 1)
            #expect(box.width <= HLIconSize.cover * 1.5)
        }

        @Test("The lock draws the sign-out glyph at the top trailing corner and a line at the foot")
        func lockChromeAtTheEdges() throws {
            let locked = try Self.render(Self.shield(.biometricLocked, scheme: .light))
            let background = locked.pixel(x: 4, y: 4)
            let inked = { (rows: Range<Int>, columns: Range<Int>) in
                rows.contains { y in columns.contains { x in locked.pixel(x: x, y: y) != background } }
            }
            let width = Int(Self.size.width), height = Int(Self.size.height)
            // Top trailing corner: the sign-out glyph, nothing at the leading side.
            #expect(inked(0 ..< 60, width - 70 ..< width))
            #expect(!inked(0 ..< 60, 0 ..< width - 70))
            // The foot: the quiet line, under the heart.
            #expect(inked(height - 120 ..< height, 0 ..< width))
        }

        @Test("Without Face ID and passcode the foot shows the hint instead of the tap line")
        func hintReplacesTapLine() throws {
            #expect(RootPrivacyShield.footerText(unavailabilityHint: nil) == "privacyShield.tapToUnlock")
            #expect(RootPrivacyShield.footerText(unavailabilityHint: "") == "privacyShield.tapToUnlock")
            #expect(RootPrivacyShield.footerText(unavailabilityHint: Self.hint) == LocalizedStringKey(Self.hint))
            let tap = try Self.render(Self.shield(.biometricLocked, scheme: .light))
            let hint = try Self.render(Self.shield(.biometricLocked, scheme: .light, hint: Self.hint))
            let rowBytes = Int(Self.size.width) * 4
            let footTop = Int(Self.size.height / 2 + HLIconSize.cover / 2 + HLSpace.lg) * rowBytes
            #expect(Array(tap.rgba[footTop...]) != Array(hint.rgba[footTop...]))
        }

        @Test("A tap on the surface unlocks; without Face ID and passcode it does nothing")
        func tapUnlocks() throws {
            var unlocks = 0
            let action = try #require(RootPrivacyShield.unlockAction(unavailabilityHint: nil) { unlocks += 1 })
            action()
            #expect(unlocks == 1)
            #expect(RootPrivacyShield.unlockAction(unavailabilityHint: Self.hint) { unlocks += 1 } == nil)
            // The surface is that button, it is disabled when there is no way
            // to unlock, and it carries the stable identifier.
            let surface = try #require(Self.member("private func unlockSurface(", in: Self.source("HealthLog/App/RootPrivacyShield.swift")))
            #expect(surface.contains("Button(action: { action?() }"))
            #expect(surface.contains(".disabled(action == nil)"))
            #expect(surface.contains("LockOverlay.unlockButtonIdentifier"))
            #expect(surface.contains("privacyShield.unlock"))
            #expect(!surface.contains("onSignOut"))
        }

        @Test("Sign out is its own element with its own identifier, outside the surface")
        func signOutStandsAlone() throws {
            let source = try Self.source("HealthLog/App/RootPrivacyShield.swift")
            let button = try #require(Self.member("private var signOutButton: some View {", in: source))
            #expect(button.contains("Button(action: onSignOut)"))
            #expect(button.contains("Label(\"Sign out\", systemImage: Self.signOutSymbol)"))
            #expect(button.contains("HLHitTarget.minimum"))
            #expect(button.contains("LockOverlay.signOutButtonIdentifier"))
            #expect(!button.contains("onUnlock"))
            // The locked session still asks before it signs out.
            let root = try Self.source("HealthLog/App/RootView.swift")
            #expect(root.contains("onSignOut: { lockLogoutConfirmation.request() }"))
        }

        // MARK: - Helpers

        private struct Pixels {
            struct RGB: Equatable {
                let r: UInt8, g: UInt8, b: UInt8
            }

            let width: Int
            let height: Int
            let rgba: [UInt8]

            func pixel(x: Int, y: Int) -> RGB {
                let i = (y * width + x) * 4
                return RGB(r: rgba[i], g: rgba[i + 1], b: rgba[i + 2])
            }

            func bounds(where match: (RGB) -> Bool) -> CGRect? {
                var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1
                for y in 0 ..< height {
                    for x in 0 ..< width where match(pixel(x: x, y: y)) {
                        minX = min(minX, x)
                        maxX = max(maxX, x)
                        minY = min(minY, y)
                        maxY = max(maxY, y)
                    }
                }
                guard maxX >= 0 else { return nil }
                return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
            }
        }

        private static func shield(
            _ reason: RootPrivacyShieldReason,
            scheme: ColorScheme,
            hint: String? = nil
        ) -> some View {
            RootPrivacyShield(reason: reason, unavailabilityHint: hint, onUnlock: {}, onSignOut: {})
                .frame(width: size.width, height: size.height)
                .environment(\.colorScheme, scheme)
                .environment(\.locale, Locale(identifier: "en"))
                .transaction { $0.disablesAnimations = true }
        }

        private static func source(_ relative: String) throws -> String {
            try String(contentsOfFile: repoFile(relative), encoding: .utf8)
        }

        /// The text from `signature` to the brace that closes it.
        private static func member(_ signature: String, in source: String) -> String? {
            guard let start = source.range(of: signature) else { return nil }
            var depth = 0
            var index = start.lowerBound
            var opened = false
            while index < source.endIndex {
                let character = source[index]
                if character == "{" { depth += 1
                    opened = true
                }
                if character == "}" {
                    depth -= 1
                    if opened, depth == 0 { return String(source[start.lowerBound ... index]) }
                }
                index = source.index(after: index)
            }
            return nil
        }

        private static func render(_ view: some View) throws -> Pixels {
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            let image = try #require(renderer.cgImage, "did not render")
            let width = image.width, height = image.height
            var rgba = [UInt8](repeating: 0, count: width * height * 4)
            let context = try #require(CGContext(
                data: &rgba,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return Pixels(width: width, height: height, rgba: rgba)
        }

        private static func repoFile(_ relative: String) -> String {
            URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent(relative).path
        }
    }

#endif
