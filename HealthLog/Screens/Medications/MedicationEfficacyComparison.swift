import Foundation

/// **What the before/after block of an effect card says.**
///
/// Server 1.50.0 words the comparison itself (`targets[].result`, feature key
/// `medication.efficacy-result`, #205). While the key is listed the block
/// shows the server's sentence as it comes, the two means as plain figures
/// and the reading counts; the app's own before/after sentence and its
/// "not enough readings" sentences stay out, also when the server sent no
/// sentence. Without the key (1.49 and older) the block reads exactly as it
/// did before.
///
/// `direction` only picks a quiet sign beside the sentence. It carries no
/// colour and no judgement: the server says on purpose nothing about whether
/// the medication works.
struct MedicationEfficacyComparison: Equatable {
    /// The direction the server's sentence describes.
    enum Direction: String, Equatable {
        case lower
        case higher
        case unchanged

        /// A plain arrow or an equals sign, drawn in the secondary text colour.
        var symbolName: String {
            switch self {
            case .lower: "arrow.down"
            case .higher: "arrow.up"
            case .unchanged: "equal"
            }
        }
    }

    /// The two means, formatted with the unit, for the figure rows.
    struct Means: Equatable {
        let before: String
        let after: String
    }

    /// The one sentence of the block: the server's with the key, the app's
    /// without it. `nil` when the key is listed and the server sent none.
    let sentence: String?
    /// Whether `sentence` is the server's (`result.text`).
    let isServerWorded: Bool
    /// The sign beside the server's sentence; `nil` without the key, for
    /// `direction: null` and for a literal the app does not know.
    let direction: Direction?
    /// `before.mean` and `after.mean` as figure rows. Only with the key;
    /// without it the app's sentence carries both.
    let means: Means?
    /// "Based on n readings before and m since", when both sides are there.
    let counts: String?
    /// Whether both sides are there (the sentence then reads as prose).
    let isComparison: Bool

    init(
        target: MedicationEfficacyDTO.Target,
        minWeeksPerSide: Int,
        resultOffered: Bool = ServerFeatureKeys.isOpen(.efficacyResult)
    ) {
        let beforeAfter = target.beforeAfter
        // Both sides and their difference, or nothing to compare.
        let before = beforeAfter.isRenderable ? beforeAfter.before : nil
        let after = beforeAfter.isRenderable ? beforeAfter.after : nil
        let delta = beforeAfter.isRenderable ? beforeAfter.delta : nil
        isServerWorded = resultOffered

        guard let before, let after, let delta else {
            isComparison = false
            counts = nil
            means = nil
            direction = nil
            sentence = resultOffered
                ? target.resultText
                : Self.insufficientText(reason: beforeAfter.reason, minWeeksPerSide: minWeeksPerSide)
            return
        }

        isComparison = true
        counts = String(format: String(localized: "med.wirkung.beforeAfter.counts"), before.count, after.count)
        let beforeMean = Self.format(before.mean, unit: target.unit)
        let afterMean = Self.format(after.mean, unit: target.unit)
        if resultOffered {
            sentence = target.resultText
            direction = target.result?.direction.flatMap(Direction.init(rawValue:))
            means = Means(before: beforeMean, after: afterMean)
        } else {
            direction = nil
            means = nil
            let sign = delta.mean > 0 ? "+" : ""
            sentence = String(
                format: String(localized: "med.wirkung.beforeAfter.summary"),
                beforeMean,
                afterMean,
                "\(sign)\(Self.format(delta.mean, unit: target.unit))"
            )
        }
    }

    /// The app's own wording for a comparison the server could not make.
    /// Used only for a server without `medication.efficacy-result`.
    static func insufficientText(reason: String?, minWeeksPerSide: Int) -> String {
        switch reason {
        case "insufficient_before":
            String(format: String(localized: "med.wirkung.beforeAfter.needBefore"), minWeeksPerSide)
        case "insufficient_after":
            String(format: String(localized: "med.wirkung.beforeAfter.needAfter"), minWeeksPerSide)
        case "no_start":
            String(localized: "med.wirkung.beforeAfter.needStart")
        default:
            String(format: String(localized: "med.wirkung.beforeAfter.needData"), minWeeksPerSide)
        }
    }

    static func format(_ value: Double, unit: String?) -> String {
        let number = RecordedNumber.statisticText(value, fractionDigits: 1)
        if let unit, !unit.isEmpty { return "\(number) \(unit)" }
        return number
    }
}
