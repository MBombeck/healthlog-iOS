import SwiftUI

/// **The insurance number by country** (server 1.50.0, key
/// `profile.insurance-number-country`, #203).
///
/// With the key the section asks for the country first (every ISO country,
/// by name, as the web lists them; Germany until one is stored), names the
/// number the way that country does and, for a US plan only, asks for the
/// group number. The server checks the number under its country and names a
/// refusal per field; each reason stands under its own row. Without the key
/// the row is the KVNR row it always was and no country is sent.
///
/// The number shown is the server's display form (`insuranceNumberDisplay`);
/// the app never formats it. Sensitive PII: never logged.
extension EditProfileScreen {
    /// Whether the connected server checks the number under its country.
    var offersInsuranceCountry: Bool {
        ServerFeatureKeys.isOpen(.profileInsuranceNumberCountry, in: featureKeys)
    }

    /// The rows the insurance number takes in the identity section.
    @ViewBuilder var insuranceRows: some View {
        if offersInsuranceCountry {
            insuranceCountryRow
            insuranceNumberRow(label: Self.numberLabel(for: insuranceCountry))
            if InsuranceNumberCountry.hasGroupNumber(insuranceCountry) {
                insuranceGroupNumberRow
            }
        } else {
            insuranceNumberRow(label: String(localized: "Insurance number"))
        }
    }

    private var insuranceCountryRow: some View {
        VStack(alignment: .leading, spacing: HLSpace.xs) {
            Picker(selection: $insuranceCountry) {
                ForEach(Self.countryOptions(), id: \.code) { option in
                    Text(verbatim: option.name).tag(option.code)
                }
            } label: {
                HLRowTitle("editProfile.insurance.country")
            }
            // About 250 countries: a list of its own, not a menu.
            .pickerStyle(.navigationLink)
            .accessibilityIdentifier("editProfile.insuranceCountry")
            rejectionText(for: "insuranceNumberCountry")
        }
    }

    private func insuranceNumberRow(label: String) -> some View {
        VStack(alignment: .leading, spacing: HLSpace.xs) {
            identifierRow(label: label) {
                TextField(String(localized: "Optional"), text: $insuranceNumber)
                    // An opaque identifier: no content type, no autocorrect.
                    // A checked number is written in capitals; a member ID
                    // is kept as typed. The server runs the real check.
                    .textContentType(.none)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(Self.capitalizes(insuranceCountry, offersCountry: offersInsuranceCountry)
                        ? .characters : .never)
                    .accessibilityIdentifier("editProfile.insuranceNumber")
            }
            rejectionText(for: "insuranceNumber")
        }
    }

    private var insuranceGroupNumberRow: some View {
        VStack(alignment: .leading, spacing: HLSpace.xs) {
            identifierRow(label: String(localized: "editProfile.insurance.groupNumber")) {
                TextField(String(localized: "Optional"), text: $insuranceGroupNumber)
                    .textContentType(.none)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .accessibilityIdentifier("editProfile.insuranceGroupNumber")
            }
            rejectionText(for: "insuranceGroupNumber")
        }
    }

    /// Label and field side by side; where a long label ("Sozial-
    /// versicherungsnummer (SVNR)") leaves the field no room, one above the
    /// other.
    @ViewBuilder
    private func identifierRow(label: String, @ViewBuilder field: () -> some View) -> some View {
        let field = field()
        if !offersInsuranceCountry {
            // Without the key the row stays the one it always was.
            LabeledContent {
                field.multilineTextAlignment(.trailing)
            } label: {
                HLRowTitle(Text(verbatim: label))
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(1)
            }
        } else {
            stackingRow(label: label, field: field)
        }
    }

    private func stackingRow(label: String, field: some View) -> some View {
        ViewThatFits(in: .horizontal) {
            LabeledContent {
                field
                    .multilineTextAlignment(.trailing)
            } label: {
                HLRowTitle(Text(verbatim: label))
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(1)
            }
            VStack(alignment: .leading, spacing: HLSpace.xxs) {
                HLRowTitle(Text(verbatim: label))
                field
            }
        }
    }

    /// The server's reason for refusing `path`, under its row.
    @ViewBuilder func rejectionText(for path: String) -> some View {
        if let field = settings.rejectedProfileFields.first(where: { $0.path == path }) {
            HLFormErrorText(field.reasonText)
                .hlText(.rowSubtitle)
                .accessibilityIdentifier("editProfile.rejection.\(path)")
        }
    }

    /// The client-side shape check of the insurance rows, or `nil`.
    var insuranceValidationError: String? {
        guard offersInsuranceCountry else {
            return EditProfileFormValidator.insuranceNumberError(for: insuranceNumber)
        }
        return EditProfileFormValidator.insuranceNumberError(for: insuranceNumber, country: insuranceCountry)
            ?? (InsuranceNumberCountry.hasGroupNumber(insuranceCountry)
                ? EditProfileFormValidator.groupNumberError(for: insuranceGroupNumber) : nil)
    }

    /// Folds the insurance rows into `patch`; `true` when one diverged.
    func applyInsuranceDiff(to patch: inout ProfilePatch) -> Bool {
        Self.insuranceDiff(
            number: insuranceNumber,
            country: insuranceCountry,
            groupNumber: insuranceGroupNumber,
            baseline: baseline,
            offersCountry: offersInsuranceCountry,
            into: &patch
        )
    }

    /// The insurance half of the form diff, free of view state for the tests.
    ///
    /// The number is sent as typed (the server normalises it). The country
    /// goes only to a server with the key, and only when it changed; the
    /// number is then checked under it in the same request. The group number
    /// goes only while the country is US: a change to any other country
    /// clears it on the server.
    nonisolated static func insuranceDiff(
        number: String,
        country: String,
        groupNumber: String,
        baseline: ProfileFormState,
        offersCountry: Bool,
        into patch: inout ProfilePatch
    ) -> Bool {
        var dirty = false
        let trimmedNumber = number.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedNumber != baseline.insuranceNumber {
            patch.insuranceNumber = trimmedNumber.isEmpty ? .some(nil) : .some(trimmedNumber)
            dirty = true
        }
        guard offersCountry else { return dirty }
        let countryChanged = country != baseline.insuranceCountry
        if countryChanged {
            patch.insuranceNumberCountry = .some(country)
            dirty = true
        }
        if InsuranceNumberCountry.hasGroupNumber(country) {
            let trimmedGroup = groupNumber.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedGroup != baseline.insuranceGroupNumber || (countryChanged && !trimmedGroup.isEmpty) {
                patch.insuranceGroupNumber = trimmedGroup.isEmpty ? .some(nil) : .some(trimmedGroup)
                dirty = true
            }
        }
        return dirty
    }

    /// The paths the insurance rows show their refusal under.
    nonisolated static func isInsurancePath(_ path: String) -> Bool {
        ["insuranceNumber", "insuranceNumberCountry", "insuranceGroupNumber"].contains(path)
    }

    /// The refusals shown under their own row instead of in the summary
    /// section: the insurance rows and the date of birth.
    nonisolated static func showsRejectionAtField(_ path: String) -> Bool {
        isInsurancePath(path) || path == "dateOfBirth"
    }

    /// A checked number is typed in capitals; a member ID as it is written.
    nonisolated static func capitalizes(_ country: String, offersCountry: Bool) -> Bool {
        !offersCountry || InsuranceNumberCountry.checkedCountries.contains(country)
    }

    /// The number's name in its country, as the web form names it.
    nonisolated static func numberLabel(for country: String) -> String {
        switch country {
        case "DE": String(localized: "editProfile.insurance.number.DE")
        case "AT": String(localized: "editProfile.insurance.number.AT")
        case "CH": String(localized: "editProfile.insurance.number.CH")
        case "NL": String(localized: "editProfile.insurance.number.NL")
        case "FR": String(localized: "editProfile.insurance.number.FR")
        case "US": String(localized: "editProfile.insurance.number.US")
        default: String(localized: "Insurance number")
        }
    }

    /// The countries by name in the app language, built once per language.
    static func countryOptions() -> [(code: String, name: String)] {
        let language = AppLanguage.current.rawValue
        if let cached = InsuranceCountryOptionsCache.options, cached.language == language {
            return cached.list
        }
        let list = InsuranceNumberCountry.options(locale: Locale(identifier: language))
        InsuranceCountryOptionsCache.options = (language, list)
        return list
    }
}

/// The sorted country list of the last language asked for.
@MainActor
private enum InsuranceCountryOptionsCache {
    static var options: (language: String, list: [(code: String, name: String)])?
}
