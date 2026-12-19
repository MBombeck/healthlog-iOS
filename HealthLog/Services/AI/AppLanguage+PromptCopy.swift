import Foundation

/// Per-language copy selection for the on-device prompt builders.
///
/// Every builder in `Services/AI` used to branch on
/// `locale.language.languageCode?.identifier ?? "de"` with a German
/// `default:`, so a Dutch reader (and every device language the app does not
/// ship) got German prompts and German model output. The builders now resolve
/// the locale through `AppLanguage.resolve(_: Locale)` (unknown languages
/// read English, like the interface) and pick their copy here. The switch is
/// exhaustive on purpose: a new interface language fails to compile at
/// every prompt instead of silently inheriting one of the others.
extension AppLanguage {
    /// The variant for this language.
    ///
    /// **`zh` is the one deferred language.** `zh-Hans` ships `pending` first,
    /// with `MDRSafetyFilter.rows(for:)` and the ask classifier returning
    /// nothing, so ``OnDeviceLanguageGate`` keeps every on-device path closed
    /// for it and no builder here is ever called with Chinese. Passing `zh`
    /// is therefore optional for now and falls back to the English copy; the
    /// Chinese prompts land with the safety rows, and that change removes the
    /// default so the compiler names every one of the 53 call sites.
    func pick<Value>(de: Value, en: Value, nl: Value, ko: Value, es: Value, ru: Value, zh: Value? = nil) -> Value {
        switch self {
        case .de: de
        case .en: en
        case .nl: nl
        case .ko: ko
        case .es: es
        case .ru: ru
        case .zhHans: zh ?? en
        }
    }
}
