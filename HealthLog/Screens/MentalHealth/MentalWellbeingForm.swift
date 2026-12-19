import SwiftUI

/// One-question-at-a-time check-in driven entirely by the instrument registry.
/// Answering advances between scored items, while submission always requires a
/// deliberate button tap. PHQ-9 alone has an optional, unscored final question.
///
/// A question page holds the progress ("Frage 3 von 9" over a thin line), the
/// question large and its answers; nothing else (Alex, 13 Dec 2026). What
/// stood over every question before (the period, the note on the original
/// wording, the screening paragraph) stands once on the start page in front
/// of question 1 (``MentalWellbeingIntro``), and so does the PHQ-9 and GAD-7
/// stem, which their paper forms print once above the table too.
///
/// Two instruments keep a stem at the question, because their items are the
/// second half of a sentence the stem begins (in German, Russian and
/// others an item opens with "…"):
/// - WHO-5: its one short stem, the two-week period, is the small
///   line under the counter, where Alex allowed a period hint.
/// - SCI: three section stems that change within the run
///   (a typical night, the past month, finally); the
///   section's stem is one caption line right above the question.
/// No licence asks for the stem at every item (Pfizer: "No permission
/// required to reproduce, translate, display or distribute"; WHO-5 CC
/// BY-NC-SA 3.0 IGO and SCI CC BY-NC ask for attribution and the unchanged
/// text); the two exceptions keep the text whole, not a licence term.
///
/// Stems, items and answer labels are the server's wording in the interface
/// language (``MentalHealthStore/activeWording``), never catalogue strings.
/// Where that text is not a validated translation a centred text link at the
/// foot of the question switches to the English original and back; the note
/// that says why stands on the start page.
struct MentalWellbeingForm: View {
    @Bindable var store: MentalHealthStore

    @State private var step = 0

    private var instrument: MentalHealthInstrument {
        store.activeInstrument
    }

    private var scoredCount: Int {
        instrument.itemCount
    }

    private var hasFunctionalFollowUp: Bool {
        instrument.showsFunctionalFollowUp
    }

    private var totalSteps: Int {
        scoredCount + (hasFunctionalFollowUp ? 1 : 0)
    }

    private var isFunctionalStep: Bool {
        hasFunctionalFollowUp && step == scoredCount
    }

    /// Where the stem of a question stands.
    enum StemPlacement: Equatable {
        /// Once, on the start page (PHQ-9, GAD-7).
        case introOnly
        /// Under the counter, as the period hint (WHO-5).
        case progressHint
        /// One caption line right above the question (SCI's section stems).
        case aboveQuestion
    }

    nonisolated static func stemPlacement(_ instrument: MentalHealthInstrument) -> StemPlacement {
        switch instrument {
        case .phq9, .gad7: .introOnly
        case .who5: .progressHint
        case .sci: .aboveQuestion
        }
    }

    /// "Frage 3 von 9" for a scored question, `nil` for the unscored follow-up.
    nonisolated static func progress(step: Int, scoredCount: Int) -> (current: Int, total: Int)? {
        guard step < scoredCount else { return nil }
        return (step + 1, scoredCount)
    }

    /// How far the line under the counter is filled: the questions reached so
    /// far, the follow-up counting as the last stretch.
    nonisolated static func progressFraction(step: Int, totalSteps: Int) -> Double {
        guard totalSteps > 0 else { return 0 }
        return Double(min(max(step, 0) + 1, totalSteps)) / Double(totalSteps)
    }

    private var isLastStep: Bool {
        step == totalSteps - 1
    }

    var body: some View {
        VStack(alignment: .leading, spacing: HLLayout.sectionGapBefore) {
            VStack(spacing: HLSpace.sm) {
                progressHeader
                ProgressView(value: Self.progressFraction(step: step, totalSteps: totalSteps))
                    .progressViewStyle(.linear)
                    .accessibilityHidden(true)
                    .accessibilityIdentifier("mentalHealth.progressLine")
            }

            Group {
                if isFunctionalStep {
                    functionalStep
                } else {
                    questionStep(step)
                }
            }
            .id(step)
            .transition(.asymmetric(
                insertion: .move(edge: .trailing).combined(with: .opacity),
                removal: .move(edge: .leading).combined(with: .opacity)
            ))

            if store.translationIsUnvalidated {
                wordingToggle
            }
        }
    }

    /// The switch between the reader's translation and the English original,
    /// a quiet centred text link at the foot of the question (the "Erweitert"
    /// pattern). It changes the question's own text, so it stays with it.
    private var wordingToggle: some View {
        MentalWellbeingWordingToggle(store: store)
    }

    /// Back and forth between the questions, around the counter. Back from
    /// the first question returns to the start page; forward only over an
    /// answered question; answering moves on by itself.
    private var progressHeader: some View {
        HLStepperHeader(
            title: progressTitle,
            subtitle: progressHint,
            canGoPrevious: true,
            canGoNext: Self.canAdvance(step: step, answers: store.answers, totalSteps: totalSteps),
            identifier: "mentalHealth.step",
            previous: goBack,
            next: goForward
        )
    }

    /// The counter runs over the scored questions; PHQ-9's optional
    /// follow-up is not one of the nine and carries no number.
    private var progressTitle: Text {
        if let progress = Self.progress(step: step, scoredCount: scoredCount) {
            return Text("mentalHealth.progress.question \(progress.current) \(progress.total)")
        }
        return Text("questionnaire.step.followUp")
    }

    /// WHO-5 only: its stem, the period its items complete.
    private var progressHint: Text? {
        guard Self.stemPlacement(instrument) == .progressHint, !isFunctionalStep,
              let stem = wording?.stem(instrument.stemIDs[step]) else { return nil }
        return Text(spoken(stem))
    }

    /// Forward is open while a later step exists and this one is answered.
    nonisolated static func canAdvance(step: Int, answers: [Int], totalSteps: Int) -> Bool {
        guard step < totalSteps - 1 else { return false }
        return answers.indices.contains(step) && answers[step] >= 0
    }

    private func questionStep(_ index: Int) -> some View {
        VStack(alignment: .leading, spacing: HLSpace.md) {
            VStack(alignment: .leading, spacing: HLSpace.xs) {
                if Self.stemPlacement(instrument) == .aboveQuestion,
                   let stem = wording?.stem(instrument.stemIDs[index])
                {
                    Text(spoken(stem))
                        .hlText(.note)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("mentalHealth.item.\(index).stem")
                }
                questionText(index)
            }

            MentalHealthOptionPicker(
                labels: anchorLabels(forItem: index),
                language: store.activeWordingLanguage,
                values: instrument.optionOrder,
                selected: store.answers.indices.contains(index) ? store.answers[index] : -1,
                accessibilityPrefix: "mentalHealth.item.\(index)",
                onSelect: { answer(index, $0) }
            )
            .disabled(store.isSubmitting)

            if isLastStep {
                submitSection
            }
        }
    }

    private var functionalStep: some View {
        VStack(alignment: .leading, spacing: HLSpace.md) {
            // "(optional)" rides on the question instead of a
            // sentence under it.
            Text(
                "\(Text(spoken(wording?.functional?.title ?? ""))) \(Text("mentalHealth.functionalOptional").foregroundStyle(HLText.secondary))"
            )
            .modifier(QuestionType())

            MentalHealthOptionPicker(
                labels: Dictionary(uniqueKeysWithValues: (0 ... 3).map { ($0, wording?.functional?.anchor($0) ?? "") }),
                language: store.activeWordingLanguage,
                values: [0, 1, 2, 3],
                selected: store.functionalDifficulty ?? -1,
                accessibilityPrefix: "mentalHealth.functional",
                onSelect: { toggleFunctional($0) }
            )
            .disabled(store.isSubmitting)

            submitSection
        }
    }

    private var submitSection: some View {
        VStack(alignment: .leading, spacing: HLSpace.sm) {
            if store.lastError != nil {
                Text("mentalHealth.error")
                    .hlText(.emptyMessage, status: HLColor.statusBad)
                    .accessibilityIdentifier("mentalHealth.error")
            }
            HLButton(
                "mentalHealth.submit",
                variant: .primary,
                isLoading: store.isSubmitting
            ) {
                Task { await store.submit() }
            }
            .disabled(!store.isComplete || store.isSubmitting)
            .accessibilityIdentifier("mentalHealth.submit")
        }
    }

    private func answer(_ index: Int, _ value: Int) {
        store.setAnswer(value, at: index)
        guard !isLastStep else { return }
        withAnimation(.easeInOut(duration: 0.25)) {
            step = min(step + 1, totalSteps - 1)
        }
    }

    private func toggleFunctional(_ value: Int) {
        store.setFunctionalDifficulty(store.functionalDifficulty == value ? nil : value)
    }

    private func goBack() {
        guard step > 0 else {
            store.returnToIntro()
            return
        }
        withAnimation(.easeInOut(duration: 0.25)) {
            step = max(step - 1, 0)
        }
    }

    /// The question in the largest type of the page.
    private func questionText(_ index: Int) -> some View {
        Text(spoken(wording?.item(index) ?? ""))
            .modifier(QuestionType())
            .accessibilityIdentifier("mentalHealth.item.\(index).text")
    }

    private func goForward() {
        guard Self.canAdvance(step: step, answers: store.answers, totalSteps: totalSteps) else { return }
        withAnimation(.easeInOut(duration: 0.25)) {
            step = min(step + 1, totalSteps - 1)
        }
    }

    private var wording: QuestionnaireWording? {
        store.activeWording
    }

    private func anchorLabels(forItem index: Int) -> [Int: String] {
        let group = instrument.anchorGroup(forItem: index)
        return Dictionary(uniqueKeysWithValues: instrument.optionOrder.map {
            ($0, wording?.anchor(group: group, value: $0) ?? "")
        })
    }

    /// Questionnaire text tagged with its language, so VoiceOver reads the
    /// English original in English under a German or Dutch interface.
    private func spoken(_ text: String) -> AttributedString {
        MentalHealthOptionPicker.spoken(text, language: store.activeWordingLanguage)
    }

    private func localizedKey(_ key: String) -> LocalizedStringKey {
        LocalizedStringKey(key)
    }
}

/// The question is the largest text of its page, so it reads first and the
/// answers under it read as its answers.
private struct QuestionType: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.hlTitle2.weight(.semibold))
            .foregroundStyle(HLText.primary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Single-select rows used by both scored and optional questions, the
/// check mark at the trailing edge like every single choice in the app.
/// The labels are questionnaire text (server wording), not catalogue keys.
struct MentalHealthOptionPicker: View {
    let labels: [Int: String]
    let language: AppLanguage
    let values: [Int]
    let selected: Int
    let accessibilityPrefix: String
    let onSelect: (Int) -> Void

    var body: some View {
        HLCard(layout: .rows) {
            ForEach(values, id: \.self) { value in
                HLChoiceRow(
                    title: Text(Self.spoken(labels[value] ?? "", language: language)),
                    isSelected: selected == value
                ) {
                    onSelect(value)
                }
                .accessibilityIdentifier("\(accessibilityPrefix).option.\(value)")
            }
        }
    }

    /// `text` with its language attached for speech.
    static func spoken(_ text: String, language: AppLanguage) -> AttributedString {
        var attributed = AttributedString(text)
        attributed.languageIdentifier = language.rawValue
        return attributed
    }
}
