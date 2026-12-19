import SwiftUI

/// **The five faces of the own night rating** (server 1.51, #236): one
/// row, best on the left, no words. The chosen face is the value; each face
/// carries its level's name as its accessible name.
///
/// Used in two places, both from the same server fields: under a hairline at
/// the foot of the night card (``SleepNightRatingRow``) and in the sheet the
/// ask on Home opens (``SleepRatingAskSheet``).
///
/// The faces are drawn, not taken from SF Symbols, which has no sad or tired
/// face, nor from the mood pack, whose colour faces would shout on a quiet
/// card and whose lowest face is angry. They follow the web's line faces
/// (lucide `laugh`, `smile`, `meh`, `frown`, `annoyed`): the lowest level is
/// a worn-out face, not an angry one. A face looks like a chip: a hairline
/// outline at rest, the tint as its surface when chosen.
struct HLSleepRatingFaces: View {
    /// The chosen level, `nil` for an unrated night.
    let selection: SleepRatingLevel?
    var isEnabled = true
    let onSelect: (SleepRatingLevel) -> Void

    /// Height of a face's tap area: the 44 pt minimum, growing with the text.
    @ScaledMetric(relativeTo: .body) private var faceHeight: CGFloat = HLHitTarget.minimum
    /// The drawn face, the size of a body symbol.
    @ScaledMetric(relativeTo: .body) private var glyphSize: CGFloat = 24

    var body: some View {
        HStack(spacing: HLSpace.sm) {
            ForEach(SleepRatingLevel.shownOrder) { level in
                face(level)
            }
        }
        .frame(maxWidth: .infinity)
        .sensoryFeedback(.selection, trigger: selection)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("sleep.rating.label"))
        .accessibilityIdentifier("sleep.rating.faces")
    }

    private func face(_ level: SleepRatingLevel) -> some View {
        let chosen = selection == level
        return Button {
            onSelect(level)
        } label: {
            HLSleepRatingFace(level: level)
                .stroke(style: StrokeStyle(lineWidth: Self.strokeWidth(glyphSize), lineCap: .round, lineJoin: .round))
                .frame(width: glyphSize, height: glyphSize)
                .foregroundStyle(chosen ? HLSelectedSurface.ink : HLColor.textSecondary)
                .frame(maxWidth: .infinity, minHeight: faceHeight)
                .background {
                    let outline = RoundedRectangle(cornerRadius: HLRadius.button, style: .continuous)
                    if chosen {
                        outline.fill(HLSelectedSurface.fill)
                    } else {
                        outline.strokeBorder(HLColor.separator, lineWidth: 1)
                    }
                }
                .contentShape(RoundedRectangle(cornerRadius: HLRadius.button, style: .continuous))
        }
        .buttonStyle(.hlRow)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : Self.disabledOpacity)
        .accessibilityLabel(Text(verbatim: level.label))
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityIdentifier("sleep.rating.face.\(level.rawValue)")
    }

    /// The line of a face: the web's two units of 24, a touch lighter so the
    /// faces stand at the weight of a body symbol.
    nonisolated static func strokeWidth(_ glyph: CGFloat) -> CGFloat {
        max(1.5, glyph * 1.75 / 24)
    }

    /// How a face looks while a rating is on its way.
    static let disabledOpacity: Double = 0.6
}

/// One face, drawn on the web's 24-unit grid and scaled to its frame.
struct HLSleepRatingFace: Shape {
    let level: SleepRatingLevel

    func path(in rect: CGRect) -> Path {
        let unit = min(rect.width, rect.height) / 24
        let origin = CGPoint(x: rect.midX - 12 * unit, y: rect.midY - 12 * unit)
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: origin.x + x * unit, y: origin.y + y * unit)
        }
        var path = Path()
        path.addEllipse(in: CGRect(origin: point(2, 2), size: CGSize(width: 20 * unit, height: 20 * unit)))
        // The eyes: dots, or for the tired face two short lids.
        if level == .veryPoor {
            path.move(to: point(8, 9))
            path.addLine(to: point(10, 9))
            path.move(to: point(14, 9))
            path.addLine(to: point(16, 9))
        } else {
            for x in [9.0, 15.0] {
                path.move(to: point(x, 9))
                path.addLine(to: point(x + 0.01, 9))
            }
        }
        switch level {
        case .veryGood:
            // An open laugh: a flat top, a round bottom.
            path.move(to: point(6, 13))
            path.addLine(to: point(18, 13))
            path.addQuadCurve(to: point(6, 13), control: point(12, 23))
        case .good:
            path.move(to: point(8, 14))
            path.addQuadCurve(to: point(16, 14), control: point(12, 17.5))
        case .fair:
            path.move(to: point(8, 15))
            path.addLine(to: point(16, 15))
        case .poor:
            path.move(to: point(16, 16))
            path.addQuadCurve(to: point(8, 16), control: point(12, 12.5))
        case .veryPoor:
            path.move(to: point(8, 15))
            path.addLine(to: point(16, 15))
        }
        return path
    }
}
