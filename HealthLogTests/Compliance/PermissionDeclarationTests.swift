// HealthLogTests/Compliance/PermissionDeclarationTests.swift
//
// 1.0.3 / App Review audit row 26 (5.1.1(ii)) — a permission string the app can
// never show is a promise it does not keep, and Apple reads the Info.plist as a
// statement of intent. These two tests pin the declarations to the code that
// would actually trigger the prompt, so the plist cannot drift back into
// promising more than the binary does.
//
// Separate from `AppReviewConfigurationTests` only because that file already
// sits two lines under the 600-line lint ceiling.
import Foundation
@testable import HealthLog
import Testing

@Suite("Permission declarations match the code that would prompt")
struct PermissionDeclarationTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    private func text(_ relativePath: String) throws -> String {
        try String(contentsOf: Self.root.appendingPathComponent(relativePath), encoding: .utf8)
    }

    /// 1.0.3 / audit row 26 (5.1.1(ii)) — over-declared permissions.
    ///
    /// `NSPhotoLibraryUsageDescription` is gone because every photo entry point
    /// is the out-of-process SwiftUI picker, which never asks for library
    /// authorization. The grep is part of the assertion on purpose: the day
    /// someone reaches for `PHPhotoLibrary`, `PHPickerViewController`,
    /// `UIImagePickerController` or `import Photos`, this test fails and the key
    /// has to come back before that code ships.
    @Test("no photo-library permission is declared while every picker is out-of-process")
    func photoLibraryPermissionStaysUndeclared() throws {
        let project = try text("project.yml")
        let purposeFiles = try CatalogLanguages.listed.map { try text("HealthLog/Resources/\($0).lproj/InfoPlist.strings") }
        for file in [project] + purposeFiles {
            #expect(!file.contains("NSPhotoLibraryUsageDescription: ") && !file.contains("\"NSPhotoLibraryUsageDescription\" ="))
        }

        let sourceRoot = Self.root.appendingPathComponent("HealthLog")
        let enumerator = try #require(FileManager.default.enumerator(at: sourceRoot, includingPropertiesForKeys: nil))
        var offenders: [String] = []
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            guard let body = try? String(contentsOf: url, encoding: .utf8) else { continue }
            for line in body.split(separator: "\n") {
                // Skip prose: only a real call site or import counts.
                guard !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") else { continue }
                for symbol in ["PHPhotoLibrary", "PHPickerViewController", "UIImagePickerController(", "import Photos"]
                    where line.contains(symbol) && !line.contains("import PhotosUI")
                {
                    offenders.append("\(url.lastPathComponent): \(symbol)")
                }
            }
        }
        #expect(offenders.isEmpty, "an in-process photo API appeared — restore NSPhotoLibraryUsageDescription: \(offenders)")
    }

    /// #316 — the Bluetooth pairing is gone, and with it every reason to
    /// ask for Bluetooth: no purpose string, no framework, no package that
    /// brings one.
    @Test("nothing asks for Bluetooth")
    func bluetoothIsNotDeclaredOrLinked() throws {
        #expect(try !text("project.yml").contains("NSBluetooth"))
        for language in CatalogLanguages.listed {
            #expect(try !text("HealthLog/Resources/\(language).lproj/InfoPlist.strings").contains("NSBluetooth"), "\(language)")
        }
        let resolved = try text("HealthLog.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved").lowercased()
        for package in ["spezidevices", "spezibluetooth"] {
            #expect(!resolved.contains(package), "\(package) is resolved again")
        }
        let sources = try #require(FileManager.default.enumerator(
            at: Self.root.appendingPathComponent("HealthLog"),
            includingPropertiesForKeys: nil
        ))
        var offenders: [String] = []
        for case let url as URL in sources where url.pathExtension == "swift" {
            let body = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            if body.contains("import CoreBluetooth") || body.contains("import AccessorySetupKit") {
                offenders.append(url.lastPathComponent)
            }
        }
        #expect(offenders.isEmpty, "Bluetooth is used again, declare its purpose: \(offenders)")
    }

    /// A language in `CFBundleLocalizations` without its own
    /// purpose string shows the English one in the system prompt. Every
    /// listed language (also a `pending` one) carries every key English has.
    @Test("every listed language declares the same purpose strings as English")
    func everyListedLanguageHasEveryPurposeString() throws {
        let english = try purposeKeys("en")
        #expect(english.count >= 9)
        #expect(CatalogLanguages.listed.contains("nl"))
        for language in CatalogLanguages.listed {
            #expect(try purposeKeys(language) == english, "\(language).lproj/InfoPlist.strings differs from English")
        }
    }

    private func purposeKeys(_ language: String) throws -> Set<String> {
        let body = try text("HealthLog/Resources/\(language).lproj/InfoPlist.strings")
        return Set(body.split(separator: "\n").compactMap { line in
            line.hasPrefix("\"") ? line.split(separator: "\"").first.map(String.init) : nil
        })
    }
}
