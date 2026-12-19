import Foundation
@testable import HealthLog
import Testing

/// **"Dosis ändern" under the courses** (web 1.50, PR 1750).
///
/// The row shows to whoever may change the medication, stays hidden for a
/// read-only delegate and for a grant that does not reach medications, and
/// a tap opens the medication editor at its packaging rows, not at the top.
@MainActor
@Suite("MED-PLUS — change dose under the courses")
struct MedicationChangeDoseTests {
    nonisolated static func access(_ json: String) throws -> AccountAccess {
        let entry = try JSONDecoder.hlDefault.decode(AccountAccessEntry.self, from: Data(json.utf8))
        return AccountAccess(accounts: [entry], active: entry, recordKind: .shared, canSwitch: true)
    }

    static let reader = #"{"accountId":"a-1","username":"reader","level":"read","recordKind":"shared","sections":["medications"],"canWrite":false}"#
    static let carer = #"{"accountId":"a-2","username":"carer","level":"write","recordKind":"shared","sections":["medications"],"canWrite":true}"#
    static let labsOnly = #"{"accountId":"a-3","username":"labs","level":"write","recordKind":"shared","sections":["labs"],"canWrite":true}"#

    @Test("The row shows with the right to change the medication")
    func visibleWithRight() throws {
        #expect(MedicationChangeDose.isOffered(access: .ownerOnly), "own record")
        #expect(MedicationChangeDose.isOffered(access: nil), "signed out or unknown reads as the own record")
        #expect(try MedicationChangeDose.isOffered(access: Self.access(Self.carer)), "write grant on medications")
        #expect(MedicationChangeDose.action(access: .ownerOnly, open: {}) != nil)
    }

    @Test("The row stays hidden without that right")
    func hiddenWithoutRight() throws {
        let reader = try Self.access(Self.reader)
        let labsOnly = try Self.access(Self.labsOnly)
        #expect(!MedicationChangeDose.isOffered(access: reader), "read-only delegate")
        #expect(!MedicationChangeDose.isOffered(access: labsOnly), "grant does not reach medications")
        #expect(MedicationChangeDose.action(access: reader, open: {}) == nil)
        #expect(MedicationChangeDose.action(access: labsOnly, open: {}) == nil)
        // A host that cannot open the editor shows no row either.
        #expect(MedicationChangeDose.action(access: .ownerOnly, open: nil) == nil)
    }

    @Test("A tap opens the medication editor at the packaging rows")
    func tapOpensPackagingEditor() throws {
        let medication = try MedicationAutoMarkTakenTests.row()
        var opened: MedicationEditRequest?
        let tap = try #require(MedicationChangeDose.action(access: .ownerOnly) {
            opened = .changeDose(medication)
        })
        tap()
        let request = try #require(opened)
        #expect(request.medication == medication)
        #expect(request.id == medication.id)
        #expect(request.landing == .dose)
        #expect(request.landing.scrollAnchor == EditMedicationSheet.Landing.packagingAnchor)
    }

    @Test("The bar's Edit still opens the editor at the top")
    func plainEditKeepsTop() throws {
        let medication = try MedicationAutoMarkTakenTests.row()
        let request = MedicationEditRequest(medication: medication)
        #expect(request.landing == .top)
        #expect(request.landing.scrollAnchor == nil)
    }

    @Test("The label is the web's key in every language")
    func labelIsLocalized() {
        let catalog = Bundle.main
        for (locale, expected) in [
            ("de", "Dosis ändern"),
            ("en", "Change dose"),
            ("nl", "Dosis wijzigen"),
            ("es", "Cambiar dosis"),
            ("ko", "용량 변경")
        ] {
            let path = catalog.path(forResource: locale, ofType: "lproj").flatMap(Bundle.init(path:))
            let value = path?.localizedString(forKey: "medications.course.changeDose", value: nil, table: nil)
            #expect(value == expected, "\(locale)")
        }
    }
}
