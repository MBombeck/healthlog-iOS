import Foundation
#if canImport(PassKit)
    import PassKit
#endif

/// A pass PassKit is ready to show in its add sheet. `pass` is `nil` only in
/// tests, where no signed bytes exist.
public struct PreparedWalletPass: Identifiable {
    public let id = UUID()
    #if canImport(PassKit)
        public let pass: PKPass?
    #endif
    /// The version the sheet adds, remembered once it is in Wallet.
    public let summary: EmergencyWalletPass
}

/// A pass that is in Wallet. `passURL` opens it there ("View in Wallet").
public struct InstalledWalletPass: Sendable, Equatable {
    public let passURL: URL?

    public init(passURL: URL?) {
        self.passURL = passURL
    }
}

/// Everything the Wallet card asks of PassKit (#193). A seam so the
/// store's rules are tested without Wallet.
@MainActor
public protocol EmergencyWalletLibrary: AnyObject {
    /// Wallet exists on this device and can take a pass.
    var canAddPasses: Bool { get }
    /// The pass as Wallet holds it, `nil` when it is not in Wallet.
    func installedPass(typeIdentifier: String, serialNumber: String) -> InstalledWalletPass?
    /// Turns downloaded bytes into a pass for the add sheet. Throws on bytes
    /// PassKit does not accept.
    func prepare(_ data: Data, summary: EmergencyWalletPass) throws -> PreparedWalletPass
    /// `replacePass(with:)`: `true` when Wallet took the new version.
    func replace(with data: Data) throws -> Bool
    func remove(typeIdentifier: String, serialNumber: String)
}

#if canImport(PassKit) && canImport(UIKit)
    /// The live library over `PKPassLibrary`.
    @MainActor
    public final class PassKitWalletLibrary: EmergencyWalletLibrary {
        private let library = PKPassLibrary()

        public init() {}

        public var canAddPasses: Bool {
            PKPassLibrary.isPassLibraryAvailable() && PKAddPassesViewController.canAddPasses()
        }

        public func installedPass(typeIdentifier: String, serialNumber: String) -> InstalledWalletPass? {
            guard PKPassLibrary.isPassLibraryAvailable(),
                  let pass = library.pass(withPassTypeIdentifier: typeIdentifier, serialNumber: serialNumber) else
            {
                return nil
            }
            return InstalledWalletPass(passURL: pass.passURL)
        }

        public func prepare(_ data: Data, summary: EmergencyWalletPass) throws -> PreparedWalletPass {
            try PreparedWalletPass(pass: PKPass(data: data), summary: summary)
        }

        public func replace(with data: Data) throws -> Bool {
            try library.replacePass(with: PKPass(data: data))
        }

        public func remove(typeIdentifier: String, serialNumber: String) {
            guard let pass = library.pass(withPassTypeIdentifier: typeIdentifier, serialNumber: serialNumber) else { return }
            library.removePass(pass)
        }
    }
#endif
