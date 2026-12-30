import Foundation
@testable import HealthLog
import Testing

/// The profile form saves field by field. A field that is not right stays back
/// on its own; it never keeps another one back.
@Suite("Edit profile: every valid field goes out on its own")
struct EditProfileScreenValidationTests {
    private static let stored = ProfileFormState(
        displayName: "Anna", dateOfBirth: nil, gender: .unspecified, heightCm: "170",
        fullName: "", insurerName: "", insuranceNumber: "", insurerIkNumber: ""
    )

    /// An account that never gave a name: registration does not ask for one.
    private static let nameless = ProfileFormState(
        displayName: "", dateOfBirth: nil, gender: .unspecified, heightCm: "",
        fullName: "", insurerName: "", insuranceNumber: "", insurerIkNumber: ""
    )

    private func patch(_ baseline: ProfileFormState, _ edit: (inout ProfileFormState) -> Void) -> ProfilePatch? {
        var form = baseline
        edit(&form)
        return ProfileFormDiff.patch(from: form, against: baseline, offersCountry: true)
    }

    @Test("a changed zone moves no birthday: another field goes out alone")
    func birthdayStaysAcrossZones() throws {
        let stored = try #require(WireDate.instant("1990-05-14T12:00:00.000Z"))
        let zones = try ["America/Los_Angeles", "Asia/Tokyo"].map { try #require(TimeZone(identifier: $0)) }
        var form = Self.stored
        form.dateOfBirth = PersonZone.$pinned.withValue(zones[0]) { CalendarDay(birthday: stored) }
        form.heightCm = "171"
        var baseline = Self.stored
        baseline.dateOfBirth = PersonZone.$pinned.withValue(zones[1]) { CalendarDay(birthday: stored) }
        let patch = PersonZone.$pinned.withValue(zones[1]) {
            ProfileFormDiff.patch(from: form, against: baseline, offersCountry: true)
        }
        #expect(patch == ProfilePatch(heightCm: .some(171)))
    }

    @Test("without a display name the other fields are saved")
    func namelessAccount() {
        var expected = ProfilePatch()
        expected.heightCm = .some(178)
        #expect(patch(Self.nameless) { $0.heightCm = "178" } == expected)
        expected = ProfilePatch()
        expected.insurerName = .some("Knappschaft")
        #expect(patch(Self.nameless) { $0.insurerName = "Knappschaft" } == expected)
    }

    @Test("an emptied display name is cleared")
    func clearedName() {
        var expected = ProfilePatch()
        expected.displayName = .some(nil)
        #expect(patch(Self.stored) { $0.displayName = "  " } == expected)
        #expect(EditProfileFormValidator.displayNameError(for: "") == nil)
    }

    /// Each field once invalid, with its height or name changed beside it.
    enum Broken: String, CaseIterable, Sendable {
        case displayName, height, fullName, insurer, insuranceNumber, groupNumber, insurerIK

        func apply(to form: inout ProfileFormState) {
            let long = String(repeating: "a", count: 200)
            switch self {
            case .displayName: form.displayName = long
            case .height: form.heightCm = "17"
            case .fullName: form.fullName = long
            case .insurer: form.insurerName = long
            case .insuranceNumber: form.insuranceNumber = long
            case .groupNumber:
                form.insuranceCountry = "US"
                form.insuranceGroupNumber = long
            case .insurerIK: form.insurerIkNumber = "1234"
            }
        }
    }

    @Test("a field that is not right stays back alone", arguments: Broken.allCases)
    func brokenFieldStaysAlone(broken: Broken) {
        #expect(patch(Self.stored) { broken.apply(to: &$0) } == nil, "nothing to send")
        var expected = ProfilePatch()
        expected.gender = .some(GenderOption.female.serverValue)
        let mixed = patch(Self.stored) {
            broken.apply(to: &$0)
            $0.gender = .female
        }
        #expect(mixed == expected)
    }

    @Test("an unchanged form sends nothing")
    func unchanged() {
        #expect(patch(Self.stored) { _ in } == nil)
    }

    @Test("the length limit of the display name says so")
    func tooLongDisplayNameIsError() {
        #expect(EditProfileFormValidator.displayNameError(for: String(repeating: "a", count: 51))
            == String(localized: "50 characters max."))
        #expect(EditProfileFormValidator.displayNameError(for: "Anna") == nil)
    }
}
