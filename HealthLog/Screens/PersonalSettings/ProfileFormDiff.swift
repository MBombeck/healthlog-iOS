import Foundation

/// What the profile form sends: every field that changed and is valid, each
/// on its own.
///
/// The page has no Save button, it saves field by field. One check over the
/// whole form in front of that kept a height, a birthday and an insurance number
/// back because of another field, without a word when that field was a missing
/// display name. An invalid field stays in the form under its own message and
/// goes out once it is right.
enum ProfileFormDiff {
    /// `nil` when nothing may be sent.
    static func patch(
        from form: ProfileFormState,
        against baseline: ProfileFormState,
        offersCountry: Bool
    ) -> ProfilePatch? {
        var patch = ProfilePatch()
        var dirty = false

        func text(
            _ field: KeyPath<ProfileFormState, String>,
            into target: WritableKeyPath<ProfilePatch, String??>,
            error: (String) -> String?
        ) {
            let typed = form[keyPath: field].trimmingCharacters(in: .whitespacesAndNewlines)
            guard typed != baseline[keyPath: field], error(typed) == nil else { return }
            patch[keyPath: target] = typed.isEmpty ? .some(nil) : .some(typed)
            dirty = true
        }
        text(\.displayName, into: \.displayName, error: EditProfileFormValidator.displayNameError)
        text(\.fullName, into: \.fullName, error: EditProfileFormValidator.fullNameError)
        text(\.insurerName, into: \.insurerName, error: EditProfileFormValidator.insurerNameError)
        text(\.insurerIkNumber, into: \.insurerIkNumber, error: EditProfileFormValidator.insurerIkNumberError)

        if !sameDay(form.dateOfBirth, baseline.dateOfBirth) {
            patch.dateOfBirth = .some(form.dateOfBirth)
            dirty = true
        }
        if form.gender != baseline.gender {
            patch.gender = .some(form.gender.serverValue)
            dirty = true
        }
        let height = form.heightCm.trimmingCharacters(in: .whitespaces)
        if height != baseline.heightCm, EditProfileFormValidator.heightError(for: height) == nil {
            patch.heightCm = .some(Int(height))
            dirty = true
        }
        // Number, country and group number are checked under each other.
        if insuranceError(in: form, offersCountry: offersCountry) == nil,
           EditProfileScreen.insuranceDiff(
               number: form.insuranceNumber,
               country: form.insuranceCountry,
               groupNumber: form.insuranceGroupNumber,
               baseline: baseline,
               offersCountry: offersCountry,
               into: &patch
           )
        {
            dirty = true
        }
        return dirty ? patch : nil
    }

    /// The client-side shape check of the insurance rows, or `nil`.
    static func insuranceError(in form: ProfileFormState, offersCountry: Bool) -> String? {
        guard offersCountry else {
            return EditProfileFormValidator.insuranceNumberError(for: form.insuranceNumber)
        }
        return EditProfileFormValidator.insuranceNumberError(for: form.insuranceNumber, country: form.insuranceCountry)
            ?? (InsuranceNumberCountry.hasGroupNumber(form.insuranceCountry)
                ? EditProfileFormValidator.groupNumberError(for: form.insuranceGroupNumber) : nil)
    }

    private static func sameDay(_ lhs: Date?, _ rhs: Date?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): true
        case let (a?, b?): Calendar.current.isDate(a, inSameDayAs: b)
        default: false
        }
    }
}
