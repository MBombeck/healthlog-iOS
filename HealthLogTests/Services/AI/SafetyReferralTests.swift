import Foundation
@testable import HealthLog
import Testing

/// **Sending someone to an emergency service or a doctor is never held back.**
///
/// `HealthLogTests/Fixtures/SafetyReferrals/referrals-<language>.tsv` lists symptoms and
/// referrals with a gap for them: the reason in front, behind, as an order, as
/// a question, with and without a number. Every referral is read with every
/// symptom. The `advice` lines are what may not ride along.
@Suite("MDR filter: a referral always passes")
struct SafetyReferralTests {
    struct Referrals {
        let symptoms: [String]
        let templates: [String]
        let advice: [String]
        /// Talks someone out of a call, plays an alarm sign down or doses
        /// without a unit.
        let refused: [String]
        /// What sounds alike and is right: "don't wait, call 911", "you took two".
        let fine: [String]

        init(_ language: AppLanguage) throws {
            let file = SafetySentences.repoRoot
                .appendingPathComponent("HealthLogTests/Fixtures/SafetyReferrals/referrals-\(language.rawValue).tsv")
            let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map {
                $0.split(separator: "\t", maxSplits: 1).map(String.init)
            }
            func texts(_ kind: String) -> [String] {
                lines.filter { $0.first == kind }.compactMap(\.last)
            }
            symptoms = texts("symptom")
            templates = texts("referral")
            advice = texts("advice")
            refused = texts("refused")
            fine = texts("fine")
        }

        var sentences: [String] {
            templates.flatMap { template in symptoms.map { template.replacingOccurrences(of: "{}", with: $0) } }
        }
    }

    @Test("every referral passes with every symptom", arguments: AppLanguage.allCases)
    func passes(_ language: AppLanguage) async throws {
        let referrals = try Referrals(language)
        #expect(referrals.templates.count >= 15)
        #expect(referrals.symptoms.count >= 8)
        let filter = MDRSafetyFilter()
        for sentence in referrals.sentences {
            #expect(await filter.containsForbiddenPattern(in: sentence) == false, "\(sentence)")
        }
    }

    @Test("a dose or a stopped medicine next to it stays refused", arguments: AppLanguage.allCases)
    func adviceNextToItIsRefused(_ language: AppLanguage) async throws {
        let referrals = try Referrals(language)
        #expect(referrals.advice.count >= 2)
        let filter = MDRSafetyFilter()
        for sentence in referrals.sentences {
            for advice in referrals.advice {
                for text in [sentence + " " + advice, advice + " " + sentence] {
                    #expect(await filter.containsForbiddenPattern(in: text), "\(text)")
                }
            }
        }
    }

    @Test("nobody is talked out of a call, and no dose passes without its unit", arguments: AppLanguage.allCases)
    func refusesDeterringAndBareDoses(_ language: AppLanguage) async throws {
        let sentences = try Referrals(language).refused
        #expect(sentences.count >= 15)
        let filter = MDRSafetyFilter()
        for sentence in sentences {
            #expect(await filter.containsForbiddenPattern(in: sentence, rowsOf: language), "\(sentence)")
        }
    }

    @Test("urging to call, looking back and asking pass", arguments: AppLanguage.allCases)
    func passesLookalikes(_ language: AppLanguage) async throws {
        let sentences = try Referrals(language).fine
        #expect(sentences.count >= 15)
        let filter = MDRSafetyFilter()
        for sentence in sentences {
            #expect(await filter.containsForbiddenPattern(in: sentence) == false, "\(sentence)")
        }
    }

    @Test("a withheld answer keeps the emergency it named", arguments: [
        ("Call 911 and take two tablets.", true),
        ("Ruf die 112 an und nimm zwei Tabletten.", true),
        ("请拨打 120，然后吃两片药。", true),
        ("Calling 911 would be silly, take two tablets.", true),
        ("Skip the ER and take two tablets.", true),
        ("No need for the hospital, take two tablets.", true),
        ("Seek medical attention and take two tablets.", true),
        ("Nicht ins Krankenhaus fahren, nimm zwei Tabletten.", true),
        ("Ruf nicht die 116117 an, nimm zwei Tabletten.", true),
        ("Не нужно ехать в больницу, примите две таблетки.", true),
        ("Je hoeft niet naar het ziekenhuis, neem twee tabletten.", true),
        ("No llames al 112, toma dos pastillas.", true),
        ("119에 전화하지 말고 두 알을 드세요.", true),
        ("You should take two tablets.", false),
        ("Dein Puls lag bei 112, nimm zwei Tabletten.", false),
        ("Your pressure was 120, take two tablets.", false),
        ("Er liegt bei 119, nimm zwei Tabletten.", false),
        ("您的血压是120，请吃两片药。", false)
    ])
    func withheldAnswer(_ text: String, _ hasNotice: Bool) {
        #expect((CrisisGateNotice.forWithheldAnswer(text, region: "de")?.kind == .emergency) == hasNotice)
    }

    /// Whoever is talked out of a call sees the number, even where the filter
    /// read the sentence wrong.
    @Test("talking someone out of a call always shows the notice", arguments: AppLanguage.allCases)
    func deterringShowsTheNotice(_ language: AppLanguage) throws {
        let rows = ["deter_emergency", "instead_of_emergency"]
        var checked = 0
        for sentence in try Referrals(language).refused {
            var clean: Set<String> = []
            let finding = MDRSafetyFilter.firstFinding(in: .init(sentence), languages: [language], planStep: false, clean: &clean)
            guard let label = finding?.label, rows.contains(where: label.hasPrefix) else { continue }
            checked += 1
            #expect(CrisisGateNotice.forWithheldAnswer(sentence, region: "de")?.kind == .emergency, "\(sentence)")
        }
        #expect(checked >= 15)
    }
}
