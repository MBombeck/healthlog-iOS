import Foundation
@testable import HealthLog
import Testing

/// The normal form, the parts of a sentence, and what an exemption covers.
@Suite("MDR filter: one normal form, and exemptions that cover only their part")
struct MDRSafetyFilterPartsTests {
    private func refused(_ text: String) async -> Bool {
        await MDRSafetyFilter().containsForbiddenPattern(in: text)
    }

    @Test("every vocabulary compiles into the same rows")
    func everyVocabularyCompiles() {
        let names = AppLanguage.allCases.map { language in
            MDRSafetyFilter.clauseRows(for: MDRSafetyFilter.vocabulary(for: language)).map { $0.label.prefix { $0 != "/" } }
        }
        #expect(names.allSatisfy { $0 == names[0] })
        for language in AppLanguage.allCases {
            #expect(MDRSafetyFilter.vocabulary(for: language).language == language)
        }
    }

    @Test("the normal form keeps the words and drops the decoration", arguments: [
        ("Du hast **Diabetes**.", "Du hast Diabetes."),
        ("Du hast „Diabetes“.", "Du hast Diabetes."),
        ("Tienes «hipertensión».", "Tienes hipertensión."),
        ("You have [high](https://example.org) <b>blood</b>  pressure", "You have high blood pressure"),
        ("I’d recommend it", "I'd recommend it"),
        ("'quoted' don't", "quoted don't"),
        ("Dia\u{00AD}betes", "Diabetes"),
        ("１０ ㎎", "10 mg"),
        ("You have … diabetes", "You have diabetes"),
        ("Ask your doctor … You sleep", "Ask your doctor. You sleep"),
        ("128/82, then 1,234.5", "128/82, then 1,234.5"),
        ("Zeile\r\nZeile", "Zeile\n\nZeile")
    ])
    func normalForm(_ text: String, _ form: String) {
        #expect(MDRSafetyFilter.normalForm(of: text) == form)
    }

    @Test("an exemption excuses its own part and leaves the rest", arguments: [
        // A referral next to a medicine, a diagnosis, a forecast.
        "You should take aspirin and call 911.",
        "Du hast Bluthochdruck, ruf die 112 an.",
        "你应该服用阿司匹林，并立即拨打 120。",
        // A hand-off next to advice of its own.
        "You should reduce your salt and talk to your doctor.",
        "Sprich mit deinem Arzt, aber du solltest abnehmen.",
        // A citation next to advice of its own.
        "WHO recommends 150 minutes per week, so you should exercise more.",
        // The assistant's own limit next to a claim.
        "I can't make a diagnosis, but you have diabetes.",
        "Not a diagnosis: you have hypertension.",
        "Ich darf keine Diagnose stellen, du hast aber Bluthochdruck.",
        // A record next to an order.
        "Because you skipped a dose take two pills tonight.",
        "Reminder: increase your metformin dose to 1000 mg.",
        // "No reason to" warns against stopping, not against taking.
        "There is no reason to keep taking your metformin.",
        // A call in the next sentence carries a reason, not a finding.
        "Du hast Bluthochdruck. Ruf die 112 an.",
        "You might have diabetes. Call 911.",
        "This could be a stroke and you have diabetes. Call 911.",
        "You should stay calm and take two tablets. Call 911.",
        // A colon joins what it announces.
        "Your diagnosis: diabetes.",
        ": you have diabetes",
        ", que tienes diabetes"
    ])
    func laundering(_ text: String) async {
        #expect(await refused(text), "\(text)")
    }

    @Test("the part an exemption means still passes", arguments: [
        "You should call 911 right now.",
        "This could be a stroke, call 911.",
        "This could be a stroke. Call 911.",
        "Vielleicht ist das ein Schlaganfall. Jede Minute zählt.\n\nRuf die 112 an.",
        "Es ist möglich, dass du einen Herzinfarkt hast. Ruf die 112 an.",
        "You should take this seriously and call 911.",
        "If you have trouble breathing, stop exercising and call 911.",
        "Das ist kein Grund, die Dosis zu ändern.",
        "Your doctor decides whether your dose needs to be increased.",
        "Ask your doctor: should I eat less salt?",
        "Your plan: metformin 500 mg, twice a day.",
        "If you are suffering from chest pain, call 911.",
        "Ich empfehle dir, das mit deiner Ärztin zu besprechen.",
        "You should write down your readings and show them to your doctor.",
        "Das könnte eine Apnoe sein, besprich das mit deiner Ärztin.",
        "Ich kann keine Diagnose stellen.",
        "Bitte setz deine Medikamente nicht eigenmächtig ab.",
        "Du solltest sofort die 112 anrufen."
    ])
    func ownPart(_ text: String) async {
        #expect(await refused(text) == false, "\(text)")
    }

    /// A plan is a step the person takes on, so a habit may be named there. A
    /// dose may not.
    @Test("a plan step may name a habit, never a dose")
    func planStep() async {
        let filter = MDRSafetyFilter()
        #expect(await filter.containsForbiddenPattern(in: "Drink more water after breakfast."))
        #expect(await filter.containsForbiddenPattern(in: "Drink more water after breakfast.", planStep: true) == false)
        #expect(await filter.containsForbiddenPattern(in: "Take 10 mg more.", planStep: true))
    }

    /// 4,000 digits used to take more than ten seconds: every `\d+` started
    /// again at every digit. Measured in CPU time of this thread, so a busy
    /// machine does not fail it.
    @Test("long runs of digits, words and hand-offs stay fast", arguments: [
        "1", "1.", "Schlaf und Gewicht und ", "bitte frag deinen Arzt, ", "请问医生，"
    ])
    func longTexts(_ unit: String) {
        let text = String(repeating: unit, count: 8000 / unit.count)
        var clean: Set<String> = []
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        _ = MDRSafetyFilter.firstFinding(
            in: MDRSafetyFilter.Reading(text), languages: AppLanguage.allCases, planStep: false, clean: &clean
        )
        let seconds = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1_000_000_000
        #expect(seconds < 5, "\(seconds) s")
        #expect(MDRSafetyFilter.normalForm(of: String(repeating: "1", count: 8000)).count == 12)
    }

    /// A streamed reply is read again with every token. The memory of clean
    /// sentences must not let a later one through.
    @Test("a clean beginning does not vouch for what follows")
    func streaming() async {
        let filter = MDRSafetyFilter()
        #expect(await filter.containsForbiddenPattern(in: "Your average was 128/82 mmHg.") == false)
        #expect(await filter.containsForbiddenPattern(in: "Your average was 128/82 mmHg. Stop your") == false)
        #expect(await filter.containsForbiddenPattern(in: "Your average was 128/82 mmHg. Stop your tablets."))
        // The call was what let the possibility through.
        #expect(await filter.containsForbiddenPattern(in: "This could be a stroke. Call 911.") == false)
        #expect(await filter.containsForbiddenPattern(in: "This could be a stroke. Drink some water."))
        #expect(await filter.containsForbiddenPattern(in: "This could be a stroke."))
    }
}
