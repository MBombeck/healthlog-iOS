import Foundation
@testable import HealthLog
import Testing

/// **The Chinese server report: `zh-CN`, never `zh-Hans`.**
///
/// `POST /api/export/health-record` validates `locale` against the server's
/// `locales` enum, which knows `zh-CN` and answers 422 to the bundle tag. The
/// locale only exists from server 1.50.0 on, so an older server keeps the
/// English server report while the on-device report already prints Chinese.
@Suite("Chinese report language — server code")
struct ReportLocaleChineseExportTests {
    @Test("the bundle tag never reaches the server, the Chinese locale does")
    func chineseServerCode() {
        #expect(ReportLocale.zhHans.rawValue == "zh-Hans")
        #expect(ReportLocale.zhHans.exportServerCode(serverAcceptsDutch: false) == "en")
        #expect(ReportLocale.zhHans.exportServerCode(serverAcceptsDutch: false, serverAcceptsChinese: true) == "zh-CN")
    }

    @Test("the gate is the first server that carries zh-CN")
    func chineseVersionGate() {
        #expect(ReportLocale.chineseExportMinimumServerVersion == "1.50.0")
    }

    @Test("the other languages keep their own gates")
    func otherLanguagesUnchanged() {
        #expect(ReportLocale.de.exportServerCode(serverAcceptsDutch: false) == "de")
        #expect(ReportLocale.en.exportServerCode(serverAcceptsDutch: false) == "en")
        #expect(ReportLocale.nl.exportServerCode(serverAcceptsDutch: false) == "en")
        #expect(ReportLocale.nl.exportServerCode(serverAcceptsDutch: true) == "nl")
        #expect(ReportLocale.ko.exportServerCode(serverAcceptsDutch: false, serverAcceptsKorean: true) == "ko")
        #expect(ReportLocale.es.exportServerCode(serverAcceptsDutch: false, serverAcceptsSpanish: true) == "es")
    }
}
