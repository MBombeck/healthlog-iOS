#if DEBUG
    import SwiftUI

    /// The small parts shared since ticket round 2, each once, on a page of
    /// their own for the screenshot sweep. The block page
    /// shows it instead of itself when the app also gets ``launchArgument``.
    /// Its texts are specimens, not product copy.
    struct HLPartsGallery: View {
        static let launchArgument = "-uitest-building-blocks-parts"

        @State private var address = ""
        @State private var note = "Kontrolle beim Hausarzt"

        @ViewBuilder
        private var accessCards: some View {
            HLSectionHeader(verbatim: "Zugriffe: laufend, wird beendet, beendet, geladen, leer")
            HLCard(layout: .rows) {
                HLAccessRow(
                    title: Text(verbatim: "Claude"),
                    detail: Text(verbatim: "health:read, erstellt 12.11.2026, zuletzt benutzt 20.12.2026"),
                    status: HLRowStatus("Darf auch schreiben", icon: "square.and.pencil", tone: .warning),
                    identifier: "blocks.access.revoke",
                    revoke: .confirmed(verbatim: "Zugriff beenden?") {}
                )
                HLAccessRow(
                    title: Text(verbatim: "Safari auf dem Mac"),
                    detail: Text(verbatim: "Berlin, vor 2 Stunden"),
                    isRevoking: true,
                    identifier: "blocks.access.revoking",
                    revoke: .confirmed(verbatim: "Zugriff beenden?") {}
                )
                HLAccessRow(
                    title: Text(verbatim: "Alter Schlüssel"),
                    detail: Text(verbatim: "erstellt 03.02.2026"),
                    status: HLRowStatus("Widerrufen"),
                    identifier: "blocks.access.ended",
                    revoke: nil
                )
            }
            ForEach([true, false], id: \.self) { isLoading in
                HLCard(layout: .rows) {
                    HLAccessList(
                        items: [HLStatCell](),
                        isLoading: isLoading,
                        empty: "No active API tokens.",
                        emptyIdentifier: "blocks.access.empty"
                    ) { _ in EmptyView() }
                }
            }
        }

        var body: some View {
            NavigationStack {
                HLPage {
                    HLSectionHeader(verbatim: "Kalender in Punkten: 5, 12, 26, 53 Wochen")
                        .accessibilityIdentifier(HLBuildingBlockGallery.readyIdentifier)
                    ForEach([5, 12, 26, 53], id: \.self) { weeks in
                        HLCard {
                            HLHeatmapGrid(weeks: weeks, firstWeekday: 2) { row, column in
                                if (row + column).isMultiple(of: 3) {
                                    HLHeatmapEmptyMark()
                                } else {
                                    Circle().fill(MoodHeatmapPalette.fill(forBucket: (row * column) % 5 + 1))
                                }
                            }
                        }
                    }
                    HLSectionHeader(verbatim: "Feld auf Platte, Fläche in der Karte")
                    HLCard {
                        VStack(alignment: .leading, spacing: HLSpace.md) {
                            TextField(text: $address) { Text(verbatim: "myserver.example.com") }
                                .hlFieldPlate()
                            TextField(text: $note) { Text(verbatim: "Notiz") }
                                .hlFieldPlate()
                            HLFactRow(label: Text(verbatim: "Punkte"), value: Text(verbatim: "120"))
                                .hlInsetPanel()
                        }
                    }
                    HLSectionHeader(verbatim: "Kennzahlen mit Wort und Dauer")
                    HLStatGrid(
                        cells: [
                            HLStatCell(label: "Zeit im Bett", value: "7 Std. 48 Min."),
                            HLStatCell(label: "Schlafenszeit", value: "23:12"),
                            HLStatCell(label: "Wach", value: "24 Min."),
                            HLStatCell(label: "Üblich", value: "4.200", unit: "Schritte", note: "3.100 bis 5.200")
                        ],
                        minimumCellWidth: HLLayout.statCellWideMinWidth
                    )
                    HLSectionHeader(verbatim: "Beschriftung eines Menüs")
                    HLCard {
                        VStack(alignment: .leading, spacing: HLSpace.md) {
                            Menu {} label: { HLMenuLabel(Text(verbatim: "Weihnachten"), keepsOneLine: true) }
                            Menu {} label: { HLMenuLabel(Text(verbatim: "Wirkung: noch nicht beurteilt")) }
                            Menu {} label: {
                                HLMenuLabel(Text(verbatim: "Anthropic"))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .hlFieldPlate()
                            }
                        }
                    }
                    accessCards
                    HLSectionHeader(verbatim: "Sprechblasen des Coachs")
                    CoachBubble(text: "Wie war mein Schlaf diese Woche?", isUser: true)
                    CoachBubble(
                        text: "Du hast im Schnitt 7 Stunden und 12 Minuten geschlafen, eine halbe Stunde länger als in der Woche davor.",
                        isUser: false
                    )
                    Text(verbatim: "Ende der Bausteinseite")
                        .hlText(.rowSubtitle)
                        .accessibilityIdentifier(HLBuildingBlockGallery.endIdentifier)
                }
                .navigationTitle(Text(verbatim: "Kleinteile"))
                .navigationBarTitleDisplayMode(.inline)
            }
        }
    }
#endif
