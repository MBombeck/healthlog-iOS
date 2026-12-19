import SwiftUI

/// Thin wrapper over the shared ``HistoryLineChart``: maps screener scores
/// onto chart points (score → value) and supplies the band-annotated
/// wording. The chart chrome lives in the shared primitive, so the history
/// page, the result and the Vorsorge detail render from ONE source. The
/// newest point is the last, drawn larger and labelled with its score and
/// band; on the result page that is the check-in just taken.
struct MentalHealthHistoryChart: View {
    let instrument: MentalHealthInstrument
    let points: [MentalHealthStore.ScorePoint]

    init(instrument: MentalHealthInstrument, points: [MentalHealthStore.ScorePoint]) {
        self.instrument = instrument
        self.points = points
    }

    /// The history page's rows as points.
    init(instrument: MentalHealthInstrument, rows: [MentalHealthAssessmentDTO]) {
        self.instrument = instrument
        points = rows.compactMap { row in
            guard let date = MentalHealthDateFormat.date(row.takenAt) else { return nil }
            return MentalHealthStore.ScorePoint(id: row.id, date: date, score: row.totalScore, band: row.severityBand)
        }
    }

    private var chartPoints: [HistoryLineChart.Point] {
        points.map { HistoryLineChart.Point(id: $0.id, date: $0.date, value: Double($0.score)) }
    }

    private var bandByID: [String: String] {
        Dictionary(points.map { ($0.id, bandLabel($0.band)) }, uniquingKeysWith: { first, _ in first })
    }

    var body: some View {
        HistoryLineChart(
            title: "mentalHealth.history.chartTitle",
            points: chartPoints,
            yDomain: 0 ... Double(instrument.maxScore),
            xValueLabel: String(localized: "mentalHealth.lastResult"),
            yValueLabel: String(localized: "mentalHealth.history.totalLabel"),
            annotation: { point in
                bandByID[point.id].map { "\(Int(point.value)) (\($0))" } ?? "\(Int(point.value))"
            },
            accessibilityDescription: { point in
                "\(MentalHealthDateFormat.short(point.date)): \(Int(point.value)), \(bandByID[point.id] ?? "")"
            }
        )
    }

    private func bandLabel(_ band: String) -> String {
        MentalWellbeingResult.bandLabel(instrument: instrument, band: band)
    }
}

private struct MentalHealthDetailHistoryRow: View {
    let row: MentalHealthAssessmentDTO
    let store: MentalHealthStore

    @State private var showCrisis = false

    var body: some View {
        let content = MentalHealthHistoryRowContent(row: row)
        Group {
            if row.item9Flagged {
                // The row that showed support opens it again; the detail line
                // says so, no extra link under the row.
                HLRowButton { showCrisis = true } label: { historyRow(content) }
                    .accessibilityIdentifier("mentalHealth.history.resources")
            } else {
                historyRow(content)
            }
        }
        .sheet(isPresented: $showCrisis) {
            HLPage {
                MentalHealthCrisisCard(crisis: store.crisisSet(forHistoryRow: row))
            }
            .hlSheetPresentation(.standard)
        }
    }

    private func historyRow(_ content: MentalHealthHistoryRowContent) -> some View {
        HLHistoryRow(
            date: Text(verbatim: content.date),
            detail: content.detail.map { Text(verbatim: $0) },
            value: Text(content.score, format: .number),
            status: HLRowStatus(content.band)
        )
    }
}

/// What one check-in of the history says: when, the score, its band as
/// status, and on the side line whether support was shown, whether the
/// answers were given in an unvalidated translation and whether Apple Health
/// sent the score without its answers.
struct MentalHealthHistoryRowContent: Equatable {
    let date: String
    let score: Int
    let band: String
    let detail: String?

    init(row: MentalHealthAssessmentDTO) {
        date = MentalHealthDateFormat.short(row.takenAt)
        score = row.totalScore
        band = MentalWellbeingResult.bandLabel(instrument: row.instrument, band: row.severityBand)
        detail = HLRowDetail.joined([
            row.item9Flagged ? String(localized: "mentalHealth.history.flaggedBadge") : nil,
            row.wording == .unvalidatedTranslation ? String(localized: "mentalHealth.wording.historyUnvalidated") : nil,
            // Server 1.49.0: a score from Apple Health came without answers.
            row.isAppleHealthScoreOnly ? String(localized: "mentalHealth.history.appleHealthScoreOnly") : nil
        ])
    }
}

enum MentalHealthDateFormat {
    static func date(_ raw: String) -> Date? {
        ISO8601DateFormatter.fractional.date(from: raw)
            ?? ISO8601DateFormatter.plain.date(from: raw)
    }

    static func short(_ raw: String) -> String {
        guard let date = date(raw) else { return raw }
        return short(date)
    }

    static func short(_ date: Date) -> String {
        HLDateFormat.date(date, style: .abbreviated)
    }
}

/// **"Verlauf" of one instrument**, pushed from its card or the result: the score
/// trend and every past check-in with its score and band. This is the one
/// place before a new run where past results stand, and it is reached only
/// on purpose (#211, web 1.50). The result screen after a check-in is a
/// separate surface and shows the new result as before.
struct MentalHealthInstrumentHistoryPage: View {
    let instrument: MentalHealthInstrument
    @Bindable var store: MentalHealthStore

    /// Newest first, by the moment the check-in was taken.
    nonisolated static func newestFirst(_ rows: [MentalHealthAssessmentDTO]) -> [MentalHealthAssessmentDTO] {
        rows.sorted { lhs, rhs in
            (MentalHealthDateFormat.date(lhs.takenAt) ?? .distantPast)
                > (MentalHealthDateFormat.date(rhs.takenAt) ?? .distantPast)
        }
    }

    private var rows: [MentalHealthAssessmentDTO] {
        Self.newestFirst(store.detailHistory)
    }

    var body: some View {
        HLPage {
            content
        }
        .navigationTitle(Text("mentalHealth.card.history"))
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("mentalHealth.history.page")
        .task(id: instrument) {
            await store.loadDetail(instrument)
        }
    }

    @ViewBuilder private var content: some View {
        if store.isDetailLoading, rows.isEmpty {
            ProgressView()
                .frame(maxWidth: .infinity, minHeight: 180)
                .accessibilityLabel(Text("mentalHealth.history.chartTitle"))
        } else if store.detailError != nil, rows.isEmpty {
            errorState
        } else {
            if store.isDetailLoading {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel(Text("mentalHealth.history.chartTitle"))
            } else if store.detailError != nil {
                errorState
            }
            MentalHealthHistoryChart(instrument: instrument, rows: rows)
            HLCard(layout: .rows) {
                ForEach(rows) { row in
                    MentalHealthDetailHistoryRow(row: row, store: store)
                }
            }
        }
    }

    private var errorState: some View {
        HLErrorState("mentalHealth.historyLoadErrorHint") {
            await store.loadDetail(instrument)
        }
    }
}
