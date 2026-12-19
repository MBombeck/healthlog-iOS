import SwiftUI

/// The start page in front of every check-in (Alex, 13 Dec 2026): what the
/// questionnaire asks, the notes that used to stand over every question, in
/// reading size, then "Weiter". Shown on every run, not only the first: the
/// period is the one instruction that matters each time, and the screening
/// note then stands before question 1 without a remembered state that a new
/// device or a logout could lose (1.0.3, App Review 1.4.1).
///
/// Nothing here is new wording. The notes are the catalogue's, the stem is
/// the instrument's own text, the licence line is verbatim.
struct MentalWellbeingIntro: View {
    @Bindable var store: MentalHealthStore

    private var instrument: MentalHealthInstrument {
        store.activeInstrument
    }

    /// What stands in the note card, in reading order, as catalogue keys.
    /// PHQ-9 and GAD-7 leave out their period line: their stem below says
    /// the same period in the instrument's own words, and twice was the
    /// clutter this page removes.
    nonisolated static func noteKeys(
        instrument: MentalHealthInstrument,
        translationIsUnvalidated: Bool
    ) -> [String] {
        var keys: [String] = []
        if MentalWellbeingForm.stemPlacement(instrument) != .introOnly {
            keys.append("mentalHealth.instrumentDescription.\(instrument.keySegment)")
        }
        keys.append(translationIsUnvalidated ? "mentalHealth.wording.unvalidatedNote" : "mentalHealth.wording.originalNote")
        keys.append("mentalHealth.disclaimer")
        keys.append("mentalHealth.optInNote")
        return keys
    }

    /// The stem printed in full in front of "Weiter", for the instruments
    /// whose questions then stand without it.
    private var introStem: String? {
        guard MentalWellbeingForm.stemPlacement(instrument) == .introOnly,
              let id = instrument.stemIDs.first else { return nil }
        return store.activeWording?.stem(id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: HLLayout.sectionGapBefore) {
            Text(LocalizedStringKey(Self.purposeKey(instrument)))
                .hlText(.pageSubtitle)
                .fixedSize(horizontal: false, vertical: true)

            HLCard {
                VStack(alignment: .leading, spacing: HLSpace.md) {
                    ForEach(Self.noteKeys(
                        instrument: instrument,
                        translationIsUnvalidated: store.translationIsUnvalidated
                    ), id: \.self) { key in
                        Text(LocalizedStringKey(key))
                            .hlText(.prose)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityIdentifier(Self.identifier(forNoteKey: key))
                    }
                    if store.translationIsUnvalidated {
                        MentalWellbeingWordingToggle(store: store)
                    }
                }
            }

            if let introStem {
                Text(MentalHealthOptionPicker.spoken(introStem, language: store.activeWordingLanguage))
                    .hlText(.prose)
                    .fontWeight(.semibold)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("mentalHealth.intro.stem")
            }

            HLButton("mentalHealth.next", variant: .primary) {
                withAnimation(.easeInOut(duration: 0.25)) { store.startQuestions() }
            }
            .accessibilityIdentifier("mentalHealth.intro.continue")

            MentalWellbeingAttribution(instrument: instrument)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("mentalHealth.intro")
    }

    /// The catalogue key of "Depressions-Screening, 9 Fragen", built as a
    /// whole string first so it is not looked up as a format.
    nonisolated static func purposeKey(_ instrument: MentalHealthInstrument) -> String {
        "mentalHealth.instrumentSub.\(instrument.keySegment)"
    }

    /// The identifiers the sweeps and the review path look for. The screening
    /// note keeps the one it had over the questions.
    nonisolated static func identifier(forNoteKey key: String) -> String {
        switch key {
        case "mentalHealth.disclaimer": "mentalHealth.form.disclaimer"
        case "mentalHealth.wording.originalNote": "mentalHealth.wording.originalNote"
        case "mentalHealth.wording.unvalidatedNote": "mentalHealth.wording.unvalidatedNote"
        case "mentalHealth.optInNote": "mentalHealth.intro.optInNote"
        default: "mentalHealth.intro.period"
        }
    }
}

/// The switch between the reader's translation and the English original, a
/// quiet centred text link (the "Erweitert" pattern). Offered only where the
/// reader's text is not a validated translation.
struct MentalWellbeingWordingToggle: View {
    @Bindable var store: MentalHealthStore

    var body: some View {
        HLLinkButton(Text(store.showsEnglishOriginal ? "mentalHealth.wording.showTranslation" : "mentalHealth.wording.showOriginal")) {
            withAnimation(.easeInOut(duration: 0.2)) { store.toggleEnglishOriginal() }
        }
        .disabled(store.isSubmitting)
        .accessibilityIdentifier("mentalHealth.wording.toggle")
    }
}

/// The instrument's licence and source line, verbatim and untranslated, with
/// a line in the reader's language saying what it is, and the way to the
/// validation paper (1.0.3, App Review 1.4.1). A licence condition of the
/// WHO-5 (CC BY-NC-SA 3.0 IGO) and the SCI (CC BY-NC), not decoration: it
/// stands on the start page and under the result.
struct MentalWellbeingAttribution: View {
    let instrument: MentalHealthInstrument

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("\(Text("mentalHealth.attribution.preface").fontWeight(.semibold)) \(Text(instrument.attribution))")
                .hlText(.footnote)
                .fixedSize(horizontal: false, vertical: true)
            HLSourcesLink(topic: .mentalHealth(instrument))
        }
    }
}
