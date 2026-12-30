import Foundation

/// **The language the app's own interface renders in.**
///
/// iOS resolves `Bundle.main.preferredLocalizations` against the languages the
/// app ships (`CFBundleLocalizations`: de, en, nl, ko, es, ru, zh-Hans), so its first entry is the
/// language every catalogue string on screen is in. `Locale.current` is the
/// DEVICE language and can name one the app does not ship: a French phone
/// renders the English interface, yet `Locale.current.language.languageCode`
/// says "fr". Before this type, every `languageCode == "en" ? "en" : "de"`
/// branch sent that reader German server prose, German on-device prompts and
/// a German PDF under an English interface, and every Dutch reader the same.
///
/// Anything whose text must match the visible copy (server-rendered prose, the
/// on-device model's prompts and output language, the doctor report) reads
/// this type instead of `Locale.current`. `scripts/i18n-guard.py` fails the
/// lint step when app code outside this file asks for a language code or the
/// bundle's localizations; see `docs/localization.md`.
///
/// **Chinese is two tags, not one.** The bundle ships `zh-Hans` (the `.lproj`
/// name, `CFBundleLocalizations`, the catalog's localization key) while the
/// server's locale is `zh-CN` and its routes validate that enum, so
/// ``serverCode`` answers `zh-CN` for ``zhHans``. ``resolve(_:)`` cannot lean
/// on the primary subtag alone for Chinese: `zh-Hans-CN` has the primary `zh`,
/// which is no `rawValue`, so a Chinese phone would read the English
/// interface. Simplified tags fold to ``zhHans``, Traditional ones stay
/// English — the same aliases the server uses (`zh`, `zh-Hans`, `zh-SG` →
/// `zh-CN`; `zh-Hant`, `zh-TW`, `zh-HK` → English).
public enum AppLanguage: String, Sendable, CaseIterable, Equatable {
    case de
    case en
    case nl
    case ko
    case es
    case ru
    /// Simplified Chinese. The raw value is the bundle tag, not the server's
    /// `zh-CN`; see ``serverCode``.
    case zhHans = "zh-Hans"

    /// Tests only: pins ``current`` for the running task and its child tasks,
    /// so a request capture can run the same code under every interface
    /// language without relaunching the host app.
    @TaskLocal static var pinned: AppLanguage?

    /// The interface language right now. Never a language the app does not
    /// ship; English when the bundle answers nothing (the catalogue's
    /// `sourceLanguage` and the project's `developmentLanguage`).
    public static var current: AppLanguage {
        pinned ?? resolve(Bundle.main.preferredLocalizations.first)
    }

    /// Map a language tag ("nl", "nl-BE", "de_AT", "en-US", "zh-Hans-CN") to a
    /// shipped language. Anything else reads English, the language the
    /// interface itself falls back to.
    public static func resolve(_ identifier: String?) -> AppLanguage {
        guard let identifier else { return .en }
        return match(subtags(of: identifier)) ?? .en
    }

    /// Lowercased subtags of a tag, `-` or `_` separated ("zh_Hans_CN" →
    /// ["zh", "hans", "cn"]).
    static func subtags(of identifier: String) -> [String] {
        identifier
            .lowercased()
            .split(whereSeparator: { $0 == "-" || $0 == "_" })
            .map(String.init)
    }

    /// The shipped language a tag names, or `nil`. The primary subtag decides
    /// first, which is every language but Chinese; Chinese needs its script
    /// and region subtags, because "zh" alone names no `rawValue`.
    static func match(_ subtags: [String]) -> AppLanguage? {
        guard let primary = subtags.first else { return nil }
        if let exact = AppLanguage(rawValue: primary) { return exact }
        return chinese(subtags)
    }

    /// Chinese folds by script, then region. Only Simplified is shipped: a
    /// Traditional reader keeps the English interface rather than being handed
    /// a script they did not ask for, which is the server's own allowlist and
    /// the reason a Hong Kong phone must not land on `zh-Hans`.
    static func chinese(_ subtags: [String]) -> AppLanguage? {
        guard subtags.first == "zh" else { return nil }
        let rest = subtags.dropFirst()
        if rest.contains("hans") { return .zhHans }
        if rest.contains("hant") { return nil }
        if rest.contains(where: { $0 == "tw" || $0 == "hk" || $0 == "mo" }) { return nil }
        // A bare `zh`, a mainland/Singapore tag, or a region we ship no set
        // for (`zh-AU`): the server folds bare `zh` to Simplified, so the
        // interface does too.
        return .zhHans
    }

    /// The language the reader chose on this device, when the app ships it:
    /// the first entry of the device's language list (the per-app language
    /// setting leads that list). `nil` when that language is one the app does
    /// not ship. The interface then shows the English fallback, which is no
    /// choice of the reader's and must never be stored as their account
    /// language (``SettingsStore/backfillAccountLanguageIfNeeded(sessionLease:)``).
    public static var deviceChoice: AppLanguage? {
        chosen(preferredLanguage: pinnedPreferredLanguage ?? Locale.preferredLanguages.first)
    }

    /// Tests only: pins the device's first language tag for ``deviceChoice``.
    @TaskLocal static var pinnedPreferredLanguage: String?

    /// ``resolve(_:)`` without the English fallback: a shipped language for a
    /// tag that names one ("de-AT", "nl_BE", "zh-Hans"), else `nil`.
    public static func chosen(preferredLanguage identifier: String?) -> AppLanguage? {
        guard let identifier else { return nil }
        return match(subtags(of: identifier))
    }

    /// Same mapping for a `Locale`, for the services that take one as a
    /// parameter (on-device prompts, tests that pin a language).
    public static func resolve(_ locale: Locale) -> AppLanguage {
        resolve(locale.language.languageCode?.identifier)
    }

    /// A `Locale` for formatting in this language (dates, numbers, the
    /// on-device model's locale). Region-neutral on purpose: a Belgian reader
    /// of Dutch keeps their region through `Locale.current` wherever the
    /// region matters.
    public var locale: Locale {
        Locale(identifier: rawValue)
    }

    /// The `locale` for a server endpoint that accepts every interface
    /// language (narratives, status prose, derived insights, the health-record
    /// export, medication extraction, the screeners).
    ///
    /// Not always the raw value: Chinese is `zh-Hans` in the bundle and
    /// `zh-CN` on the server, whose routes validate `locales` as an enum and
    /// answer an unknown tag with a 422. ``acceptLanguageHeader`` keeps the
    /// bundle tag, because the server's `localeFromLanguageTag` folds
    /// `zh-Hans` to `zh-CN` itself.
    public var serverCode: String {
        switch self {
        case .de, .en, .nl, .ko, .es, .ru: rawValue
        case .zhHans: "zh-CN"
        }
    }

    /// Whether the on-device prompt builders have copy written in this
    /// language. `false` keeps ``OnDeviceLanguageGate`` closed for it even once
    /// its safety rows exist, so the model is never asked with another
    /// language's prompt under this interface.
    ///
    /// `zh-Hans` is `false` until the Chinese prompt copy lands at the 53
    /// `pick(...)` sites; the change that writes it removes this flag and the
    /// default on `pick(zh:)` together.
    var onDevicePromptCopyReady: Bool {
        switch self {
        case .de, .en, .nl, .ko, .es, .ru: true
        case .zhHans: false
        }
    }

    /// The `Accept-Language` every API request carries (#176): the interface
    /// language alone, so a server that ships it answers in it and one that
    /// does not falls back to the account language.
    public var acceptLanguageHeader: String {
        rawValue
    }

    // MARK: - Chat bodies (Coach, document chat)

    /// First server whose Coach and document chat bodies take every interface
    /// language (#157 point 2). Older servers validate `locale` as `de` or
    /// `en` and answer anything else with a 422.
    static let chatAllLanguagesMinimumServerVersion = "1.46.2"

    /// The `locale` for the two chat request bodies. German and English go to
    /// every server. Any other language goes only to a server known to be at
    /// least ``chatAllLanguagesMinimumServerVersion``; otherwise the field is
    /// left out and the server resolves the reader's language itself (account
    /// language, then `Accept-Language`). An unknown server version counts as
    /// too old.
    public func chatServerCode(serverAcceptsEveryLanguage: Bool) -> String? {
        switch self {
        case .de, .en: rawValue
        case .nl, .ko, .es, .ru, .zhHans: serverAcceptsEveryLanguage ? serverCode : nil
        }
    }

    /// ``chatServerCode(serverAcceptsEveryLanguage:)`` against the one
    /// remembered server version (``KnownServerVersion``).
    public func chatServerCode(defaults: UserDefaults = .standard) -> String? {
        chatServerCode(
            serverAcceptsEveryLanguage: KnownServerVersion.isAtLeast(
                Self.chatAllLanguagesMinimumServerVersion,
                defaults: defaults
            )
        )
    }

    // MARK: - Region

    /// The device region, when there is one. Region stays a device fact: the
    /// interface language never implies a country.
    static var deviceRegion: String? {
        Locale.current.region?.identifier
    }

    /// `<language>-<REGION>` from the device region, for fields that take a
    /// free language tag (the screener's `locale`, whose crisis set follows the
    /// country): `nl-BE`, `de-AT`, `en-US`, `zh-Hans-CN`, and `en-PT` for a
    /// Portuguese phone with the English interface. Just the language without
    /// a region.
    ///
    /// Chinese carries its script subtag here, and the server reads it: its
    /// region scan walks the subtags after the first and takes the first
    /// two-letter one, so `zh-Hans-CN` reaches the `CN` set (none today, so
    /// the international set) instead of stopping at `hans`.
    public var regionTag: String {
        regionTag(region: Self.deviceRegion)
    }

    func regionTag(region: String?) -> String {
        guard let region, !region.isEmpty else { return rawValue }
        return "\(rawValue)-\(region.uppercased())"
    }

    // MARK: - Formatting

    /// Language plus device region when that pairing is a real locale
    /// (`nl_BE` stays `nl_BE`, `en_DE` stays `en_DE`), else the language's
    /// home locale (`nl` on a German phone formats as `nl_NL`). For formatters
    /// whose month and weekday names must read in the interface language.
    public var formattingLocale: Locale {
        formattingLocale(region: Self.deviceRegion)
    }

    func formattingLocale(region: String?) -> Locale {
        if let region, !region.isEmpty {
            let paired = "\(rawValue)_\(region.uppercased())"
            if Locale.availableIdentifiers.contains(paired) {
                return Locale(identifier: paired)
            }
        }
        return Locale(identifier: homeLocaleIdentifier)
    }

    /// The locale a language formats in when the device region does not pair
    /// with it. Chinese keeps the conventional `zh_CN` rather than the
    /// script-only `zh_Hans`: month, weekday and number formats are what read
    /// here, and `zh_CN` is the identifier every formatter resolves.
    var homeLocaleIdentifier: String {
        switch self {
        case .de: "de_DE"
        case .en: "en_US"
        case .nl: "nl_NL"
        case .ko: "ko_KR"
        case .es: "es_ES"
        case .ru: "ru_RU"
        case .zhHans: "zh_CN"
        }
    }

    /// A locale in this language whose numeric date order is day, month,
    /// year, for the pinned DMY date preference (``HLDateFormat``). Month
    /// names follow the interface: before 1.5 every language got `de_DE`, so
    /// an English reader with DMY saw "17. Juni 2026".
    var dayMonthYearLocale: Locale {
        switch self {
        case .de: Locale(identifier: "de_DE")
        case .en: Locale(identifier: "en_GB")
        case .nl: Locale(identifier: "nl_NL")
        // No Korean locale orders a numeric date day first, and Korean spells
        // a date year first whatever the pick. The pick therefore governs the
        // numeric style only (`en_GB`: 17/06/2026); ``HLDateFormat`` renders
        // the spelled-out styles in Korean.
        case .ko: Locale(identifier: "en_GB")
        case .es: Locale(identifier: "es_ES")
        // Russian orders a numeric date day first: 17.06.2026.
        case .ru: Locale(identifier: "ru_RU")
        // Chinese writes a date year first (2026年12月6日) for the same
        // reason, and `zh_CN` is a year-first locale besides. The pick governs
        // the numeric style only, and ``HLDateFormat`` renders the spelled-out
        // styles in Chinese.
        case .zhHans: Locale(identifier: "en_GB")
        }
    }

    /// Whether this language writes a date year first however the reader picks
    /// (`2026년 6월 17일`, `2026年6月17日`). ``HLDateFormat`` reads this to let a
    /// year-first language govern the spelled-out styles while the pinned
    /// preference still governs the numeric one.
    var spellsDateYearFirst: Bool {
        switch self {
        case .ko, .zhHans: true
        case .de, .en, .nl, .es, .ru: false
        }
    }

    /// Date template for a short day without a year ("24.11.", "Nov 24"):
    /// German writes day and month as numbers, the others name the month.
    /// Chinese is `11月24日`, which is the `MMMd` field order ICU renders for
    /// `zh`, not `dMMM` ("24 11月").
    var shortDayMonthTemplate: String {
        switch self {
        case .de: "dM"
        case .en, .nl, .ko, .es, .ru: "dMMM"
        case .zhHans: "MMMd"
        }
    }
}
