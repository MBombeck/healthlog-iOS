import SwiftUI

/// #275 — the shared adherence glyphs. The heatmap painted green, yellow
/// and red dots alone, and the history legend showed a filled dot for all
/// three states while the track drew three shapes; for red-green colour
/// blindness taken and missed looked the same.
extension ComplianceStatusPalette {
    /// #275 — the one shape source for every adherence surface (heatmap
    /// cells, its legend, the history track and its legend): taken filled,
    /// partly dashed, missed a cross, so taken and missed differ without
    /// colour. `showsShape == false` is the heatmap's quiet default, a plain
    /// dot in the state's hue; the history track always shows the shape.
    nonisolated static func symbol(for status: Status, showsShape: Bool = true) -> String {
        switch status {
        case .none: "minus"
        case .taken: "circle.fill"
        case .partial: showsShape ? "circle.dashed" : "circle.fill"
        case .missed: showsShape ? "xmark.circle.fill" : "circle.fill"
        }
    }

    /// The history track's day glyph in the same three states: on time is
    /// taken, late is partly, missed stays missed.
    nonisolated static func status(for glyph: MedicationDetailStore.VerlaufGlyph) -> Status {
        switch glyph {
        case .onTime: .taken
        case .late: .partial
        case .missed: .missed
        case .noSchedule: .none
        }
    }

    /// The states the heatmap legend names, in reading order.
    nonisolated static let legendStatuses: [Status] = [.taken, .partial, .missed]

    static func legendLabel(for status: Status) -> LocalizedStringResource {
        switch status {
        case .none: "med.heatmap.status.none"
        case .taken: "med.heatmap.legend.taken"
        case .partial: "med.heatmap.legend.partial"
        case .missed: "med.verlauf.legend.missed"
        }
    }
}

/// One adherence mark: the state's hue as a plain dot, or with the state's
/// shape (``ComplianceStatusPalette/symbol(for:showsShape:)``) when the shape
/// is asked for. A day without a schedule stays the quiet neutral dot.
struct ComplianceStatusMark: View {
    let status: ComplianceStatusPalette.Status
    let showsShape: Bool
    /// `nil` fills the room it is given, as in a cell of ``HLHeatmapGrid``.
    var side: CGFloat?

    var body: some View {
        let symbol = ComplianceStatusPalette.symbol(for: status, showsShape: showsShape)
        Group {
            if status == .none || symbol == "circle.fill" {
                Circle().fill(ComplianceStatusPalette.color(for: status))
            } else {
                Image(systemName: symbol)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(ComplianceStatusPalette.color(for: status))
            }
        }
        .frame(width: side, height: side)
    }
}
