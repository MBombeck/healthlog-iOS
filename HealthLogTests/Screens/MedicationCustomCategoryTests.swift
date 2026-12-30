import Foundation
@testable import HealthLog
import Testing

/// #283: the person's own categories in the medication forms. Opening a
/// form changes no category, a hidden one stays on its medication, and only a
/// category the server gave a key for is ever sent.
@Suite("Own medication categories in the forms")
struct MedicationCustomCategoryTests {
    private static let travel = MedicationCustomCategory(key: "custom:11111111-1111-4111-8111-111111111111", label: "Reiseapotheke")
    private static let hidden = MedicationCustomCategory(
        key: "custom:22222222-2222-4222-8222-222222222222", label: "Alt", isActive: false
    )

    private static func medication(category: String?, label: String? = nil) -> Medication {
        var medication = Medication(
            id: "m", name: "Test", dose: "5 mg", category: category,
            schedule: MedicationSchedule(times: [TimeOfDay(hour: 8, minute: 0)])
        )
        medication.categoryLabel = label
        return medication
    }

    private static func pick(_ medication: Medication) -> MedicationCategoryPick {
        MedicationCategoryPick(EditMedicationFormState(from: medication), stored: medication.category)
    }

    private static func patch(_ medication: Medication, choosing pick: MedicationCategoryPick) -> String? {
        var draft = MedicationEditDraft(prefill: EditMedicationFormState(from: medication))
        draft.category = pick.builtIn
        draft.unlistedCategory = pick.wire
        return draft.patch(for: medication).category
    }

    @Test("the list as the server sends it, hidden ones included; a row without the flag counts as shown")
    func decodes() throws {
        let json = #"[{"key":"custom:a","label":"A","sortOrder":0,"isActive":false,"medicationCount":2},{"key":"custom:b","label":"B"}]"#
        let list = try JSONDecoder().decode([MedicationCustomCategory].self, from: Data(json.utf8))
        #expect(list.map(\.isActive) == [false, true])
    }

    @Test("without an answer only the built-in ones stand there, and no way to add")
    func withoutOwn() {
        let options = MedicationCategoryPick.options(own: nil, current: .other)
        #expect(options.count == MedicationCategoryOption.allCases.count)
        #expect(!options.contains(.new))
    }

    @Test("own ones follow the built-in ones, hidden ones are left out, a new one comes last")
    func withOwn() {
        let options = MedicationCategoryPick.options(own: [Self.travel, Self.hidden], current: .other)
        #expect(options.contains(MedicationCategoryPick(Self.travel)))
        #expect(!options.contains(MedicationCategoryPick(Self.hidden)))
        #expect(options.last == .new)
        #expect(Set(options).count == options.count)
    }

    @Test("a hidden or unknown category stays in the choice of the medication that has it")
    func currentAlwaysOffered() {
        let filed = Self.pick(Self.medication(category: Self.hidden.key, label: Self.hidden.label))
        #expect(MedicationCategoryPick.options(own: [Self.travel, Self.hidden], current: filed).contains(filed))
        #expect(filed.displayName == "Alt")
        let unknown = Self.pick(Self.medication(category: "OPHTHALMIC"))
        #expect(MedicationCategoryPick.options(own: nil, current: unknown).contains(unknown))
    }

    @Test("an untouched form sends no category, whatever is stored", arguments: ["OTHER", "DIABETES", "OPHTHALMIC", "custom:x"])
    func untouched(stored: String) {
        let medication = Self.medication(category: stored)
        #expect(Self.patch(medication, choosing: Self.pick(medication)) == nil)
    }

    @Test("a choice is sent as its key, in every direction")
    func changes() {
        let own = MedicationCategoryPick(Self.travel)
        #expect(Self.patch(Self.medication(category: "DIABETES"), choosing: own) == Self.travel.key)
        #expect(Self.patch(Self.medication(category: Self.hidden.key), choosing: own) == Self.travel.key)
        #expect(Self.patch(Self.medication(category: Self.travel.key), choosing: MedicationCategoryPick(.vitamin)) == "VITAMIN")
        #expect(Self.patch(Self.medication(category: Self.travel.key), choosing: .other) == "OTHER")
    }

    @Test("a name is trimmed, never empty and never longer than the server takes")
    func names() {
        #expect(MedicationCategoryPick.name("  Reise ") == "Reise")
        #expect(MedicationCategoryPick.name("   ") == nil)
        #expect(MedicationCategoryPick.name(String(repeating: "a", count: 41)) == nil)
    }

    @Test("without a name the form cannot be saved; without a connection nothing is made up")
    @MainActor
    func newNeedsAName() async throws {
        let model = MedicationCategoriesModel()
        #expect(model.isValid(.other))
        #expect(!model.isValid(.new))
        model.newName = "Reise"
        #expect(model.isValid(.new))
        #expect(try await model.resolve(.other, repo: nil) == .other)
        await #expect(throws: HLError.self) { _ = try await model.resolve(.new, repo: nil) }
    }
}
