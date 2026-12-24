import Foundation

/// **The report language is an interface language.**
///
/// `ReportLocale` has one case per `AppLanguage` (the initialiser is an
/// exhaustive switch), and everything a report language needs besides its
/// table comes from `AppLanguage`: the home locale for dates and numbers, and
/// what the server's `/api/export/health-record` accepts.
public extension ReportLocale {
    /// The interface language this report language belongs to.
    var appLanguage: AppLanguage {
        switch self {
        case .de: .de
        case .en: .en
        case .nl: .nl
        case .ko: .ko
        case .es: .es
        case .ru: .ru
        case .zhHans: .zhHans
        }
    }

    /// Dates and numbers in the report. The language's home locale, never the
    /// device region: a report printed on an English iPhone in Germany for a
    /// doctor in London reads "4 Nov", not "4. Nov", and a German report reads
    /// "72,4" on any phone.
    var formattingLocale: Locale {
        Locale(identifier: foundationIdentifier)
    }

    /// The first server that takes `nl` on `POST /api/export/health-record`
    /// (`exportSelectionSchema.locale` is `z.enum(locales)` and `nl` joined
    /// `locales` in 1.43.7; an older server answers 422 to it).
    static let dutchExportMinimumServerVersion = "1.43.7"

    /// The first server that takes `ko` there: Korean joined `locales` in
    /// 1.37.32 ("add Korean as a seventh end-to-end locale").
    static let koreanExportMinimumServerVersion = "1.37.32"

    /// The first server known to take `es` there. Spanish sat in `locales`
    /// before Korean joined it, so every server that takes `ko` takes `es`;
    /// the app asks no older server for it.
    static let spanishExportMinimumServerVersion = koreanExportMinimumServerVersion

    /// The first server that takes `ru` there. Russian joined the server's
    /// `locales` in 1.47.0 (server #1322); an older server answers 422 to it,
    /// so the app asks for English instead.
    static let russianExportMinimumServerVersion = "1.47.0"

    /// The first server that takes `zh-CN` there: Chinese joined `locales` in
    /// server 1.50.0 (#47). The tag is `zh-CN`, not the bundle's `zh-Hans`,
    /// because the export schema is a strict enum.
    static let chineseExportMinimumServerVersion = "1.50.0"

    /// The `locale` for the server-rendered report. German and English always;
    /// Dutch only from ``dutchExportMinimumServerVersion``, Korean only from
    /// ``koreanExportMinimumServerVersion`` and Spanish only from
    /// ``spanishExportMinimumServerVersion``, else English, the language an
    /// unknown reader gets everywhere else.
    ///
    /// Chinese is `zh-CN` on the server, never the bundle tag `zh-Hans`: the
    /// export schema is a strict enum and answers 422 to the tag. An older
    /// server keeps the English server report while the on-device report
    /// already prints Chinese; the picker offers the language only once its
    /// table is in the bundle (``offered``).
    func exportServerCode(
        serverAcceptsDutch: Bool,
        serverAcceptsKorean: Bool = false,
        serverAcceptsSpanish: Bool = false,
        serverAcceptsRussian: Bool = false,
        serverAcceptsChinese: Bool = false
    ) -> String {
        switch self {
        case .de, .en: rawValue
        case .nl: serverAcceptsDutch ? rawValue : ReportLocale.en.rawValue
        case .ko: serverAcceptsKorean ? rawValue : ReportLocale.en.rawValue
        case .es: serverAcceptsSpanish ? rawValue : ReportLocale.en.rawValue
        case .ru: serverAcceptsRussian ? rawValue : ReportLocale.en.rawValue
        case .zhHans: serverAcceptsChinese ? "zh-CN" : ReportLocale.en.rawValue
        }
    }

    func exportServerCode(defaults: UserDefaults = .standard) -> String {
        exportServerCode(
            serverAcceptsDutch: KnownServerVersion.isAtLeast(Self.dutchExportMinimumServerVersion, defaults: defaults),
            serverAcceptsKorean: KnownServerVersion.isAtLeast(Self.koreanExportMinimumServerVersion, defaults: defaults),
            serverAcceptsSpanish: KnownServerVersion.isAtLeast(Self.spanishExportMinimumServerVersion, defaults: defaults),
            serverAcceptsRussian: KnownServerVersion.isAtLeast(Self.russianExportMinimumServerVersion, defaults: defaults),
            serverAcceptsChinese: KnownServerVersion.isAtLeast(Self.chineseExportMinimumServerVersion, defaults: defaults)
        )
    }

    /// The report languages the picker offers: those whose table is in the
    /// bundle. A language the code knows before its catalog pass (one not yet
    /// in `scripts/l10n/languages.json`) has no `<language>.lproj`, and
    /// offering it would print an English report under its own name.
    static var offered: [ReportLocale] {
        allCases.filter { DoctorReportStrings.bundle(for: $0) != nil }
    }

    /// The language's own name for the picker ("Deutsch", "English",
    /// "Nederlands", "한국어", "Español", "简体中文"): a reader choosing a
    /// language for someone else looks for that language's name. Chinese names
    /// itself rather than going through `localizedString(forLanguageCode:)`,
    /// which knows neither `zh-Hans` nor which script the reader asked for.
    var endonym: String {
        if self == .zhHans { return "简体中文" }
        let locale = Locale(identifier: rawValue)
        return locale.localizedString(forLanguageCode: rawValue)?.capitalized(with: locale) ?? rawValue
    }
}
