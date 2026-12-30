import Foundation
import Observation

/// Whether completed PHQ-9 and GAD-7 check-ins also go to Apple Health
/// (#323). Off until the person allows it: asked once, under the first
/// result, and from then on a switch on the Apple Health page.
///
/// The answer is kept per account and server, so another account on this
/// phone is asked itself. The answers of the check-in on screen are held in
/// memory until its result closes, so a yes covers that one too; they are
/// never stored or logged.
@MainActor
@Observable
final class AssessmentHealthExport {
    enum Choice: String {
        case on
        case off
    }

    static let keyPrefix = "hl.mentalHealth.writeToAppleHealth."

    private(set) var choice: Choice?
    private(set) var isRequesting = false
    /// Apple Health did not allow it on the last try; iOS never asks twice.
    private(set) var wasRefused = false

    private var held: AssessmentHealthCopy?
    private let writer: any AssessmentHealthWriting
    private let keychain: KeychainStoring
    private let defaults: UserDefaults
    /// Someone else's record must never reach this phone's Apple Health.
    private let isOwnRecord: @MainActor () -> Bool
    @ObservationIgnored private var lastKey: String?

    init(
        writer: any AssessmentHealthWriting,
        keychain: KeychainStoring,
        defaults: UserDefaults = .standard,
        isOwnRecord: @escaping @MainActor () -> Bool
    ) {
        self.writer = writer
        self.keychain = keychain
        self.defaults = defaults
        self.isOwnRecord = isOwnRecord
        reloadChoice()
    }

    var isAvailable: Bool {
        !DemoMode.isActive && isOwnRecord()
    }

    var isEnabled: Bool {
        choice == .on
    }

    /// Whether the result on screen carries the one question.
    var offersCard: Bool {
        held != nil && choice == nil && isAvailable
    }

    /// Reads the signed-in account's answer.
    func reloadChoice() {
        choice = key().flatMap { defaults.string(forKey: $0) }.flatMap(Choice.init(rawValue:))
    }

    /// Keeps the check-in for the question under its result.
    func hold(_ copy: AssessmentHealthCopy?) {
        reloadChoice()
        held = copy
    }

    /// The result closed: its answers go.
    func release() {
        held = nil
    }

    /// Writes a completed check-in when the person allowed it. Best effort:
    /// a refusal changes nothing about the check-in.
    func write(_ copy: AssessmentHealthCopy?) async {
        guard let copy, isEnabled, isAvailable else { return }
        do {
            try await writer.save(copy)
        } catch {
            HLLog.healthKit.warning("assessment copy to Apple Health failed")
        }
    }

    /// "Allow" under the result: the system sheet, then this check-in.
    func allow() async {
        let copy = held
        await setEnabled(true)
        // Refused in the sheet: that was the answer, the card stays away.
        if choice == nil, wasRefused { record(.off) }
        await write(copy)
    }

    func decline() {
        record(.off)
    }

    /// The switch. On stays on only once Apple Health allows writing.
    func setEnabled(_ on: Bool) async {
        guard on else { return record(.off) }
        guard !isRequesting, isAvailable, let account = key() else { return }
        isRequesting = true
        defer { isRequesting = false }
        do {
            try await writer.requestAuthorization()
        } catch {
            HLLog.healthKit.error("assessment authorization request failed")
            return
        }
        let allowed = await writer.isAllowed()
        // Signed out or switched account while the sheet was up.
        guard key() == account else { return }
        wasRefused = !allowed
        if allowed { record(.on) }
    }

    func clearOnLogout() {
        held = nil
        choice = nil
        wasRefused = false
    }

    /// Account deletion: the answer goes with the account.
    func forgetChoice() {
        if let key = key() ?? lastKey { defaults.removeObject(forKey: key) }
        clearOnLogout()
    }

    private func record(_ value: Choice) {
        guard let key = key() else { return }
        defaults.set(value.rawValue, forKey: key)
        choice = value
        if value == .off { held = nil }
    }

    private func key() -> String? {
        guard let owner = HealthSyncSwitchMemory.ownerToken(keychain: keychain) else { return nil }
        let key = Self.keyPrefix + owner
        lastKey = key
        return key
    }
}

extension AppContainer {
    /// Account deletion: the ECG switch and the check-in switch go with it.
    func forgetSensitiveHealthSwitches() {
        ecgHealthSyncStore.forgetRememberedChoice()
        mentalHealthStore.appleHealth?.forgetChoice()
    }
}

#if canImport(HealthKit)
    extension AppContainer {
        /// Only where the app has Apple Health at all.
        func wireAssessmentHealthExport() {
            guard healthKit != nil else { return }
            mentalHealthStore.appleHealth = AssessmentHealthExport(
                writer: AssessmentHealthWriter(),
                keychain: keychain,
                isOwnRecord: { [weak self] in
                    guard case let .authenticated(user)? = self?.authStore.phase else { return false }
                    return MedicationCompositionAccess.isOwnRecord(user.accountAccess)
                }
            )
        }
    }
#endif
