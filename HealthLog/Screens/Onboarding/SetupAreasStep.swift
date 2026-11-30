import SwiftUI

/// What to keep an eye on: the areas decide which modules are switched on.
/// Any number; "Skip" keeps the defaults.
struct SetupAreasStep: View {
    /// One area of the server's list with its symbol and name.
    struct Area: Identifiable, Equatable {
        let id: String
        let symbol: String
        let title: LocalizedStringKey
    }

    /// The server's area keys, in its order.
    static let areas = [
        Area(id: "blood-pressure", symbol: "heart.text.square", title: "setup.areas.bloodPressure"),
        Area(id: "weight-body", symbol: "scalemass", title: "setup.areas.weightBody"),
        Area(id: "glucose", symbol: "drop", title: "setup.areas.glucose"),
        Area(id: "sleep", symbol: "moon", title: "setup.areas.sleep"),
        Area(id: "mood", symbol: "brain.head.profile", title: "setup.areas.mood"),
        Area(id: "cycle", symbol: "calendar", title: "setup.areas.cycle"),
        Area(id: "activity", symbol: "figure.walk", title: "setup.areas.activity"),
        Area(id: "labs", symbol: "flask", title: "setup.areas.labs"),
        Area(id: "illness", symbol: "thermometer.medium", title: "setup.areas.illness")
    ]

    let answered: [String]
    let isWorking: Bool
    let onContinue: ([String]) -> Void
    let onSkip: () -> Void

    @State private var selection: Set<String> = []
    @State private var seeded = false

    var body: some View {
        SetupStepScaffold(
            symbol: "square.grid.2x2",
            title: "setup.areas.title",
            message: "setup.areas.body",
            isWorking: isWorking,
            canContinue: !selection.isEmpty,
            onContinue: { onContinue(Self.ordered(selection)) },
            onSkip: onSkip,
            content: {
                HLCard(layout: .rows) {
                    ForEach(Self.areas) { area in
                        HLChoiceRow(
                            area.title,
                            isSelected: selection.contains(area.id),
                            mode: .multiple
                        ) { toggle(area.id) }
                            .accessibilityIdentifier("setup.areas.\(area.id)")
                    }
                }
            }
        )
        .onAppear {
            guard !seeded else { return }
            seeded = true
            selection = Set(answered)
        }
    }

    private func toggle(_ id: String) {
        if selection.contains(id) {
            selection.remove(id)
        } else {
            selection.insert(id)
        }
    }

    /// The chosen areas in the server's order, known keys only.
    static func ordered(_ selection: Set<String>) -> [String] {
        areas.map(\.id).filter(selection.contains)
    }
}
