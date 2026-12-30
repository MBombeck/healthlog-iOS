import CoreGraphics
import Foundation
import Vision

/// Finds the tables on a photographed or scanned lab report with Vision's
/// document request (#322). On the device like the text recognition beside
/// it; the picture is not stored and not sent.
///
/// A page without a table, and any failure of the request, is an empty list:
/// the line parser then reads the page as before.
enum LabReportTableReader {
    static func tables(
        in image: CGImage,
        orientation: CGImagePropertyOrientation = .up,
        languages: [String] = MedicationOCRService.defaultRecognitionLanguages(for: AppLanguage.current)
    ) async -> [LabReportTable] {
        var request = RecognizeDocumentsRequest()
        let supported = Set(request.supportedRecognitionLanguages.map(\.maximalIdentifier))
        let wanted = languages.map { Locale.Language(identifier: $0) }.filter { supported.contains($0.maximalIdentifier) }
        if !wanted.isEmpty { request.textRecognitionOptions.recognitionLanguages = wanted }
        do {
            let documents = try await request.perform(on: image, orientation: orientation)
            return documents.flatMap { document in
                document.document.tables.map { table in
                    LabReportTable(rows: table.rows.map { row in row.map(\.content.text.transcript) })
                }
            }
        } catch {
            HLLog.ui.error("LabReportTableReader: document request failed")
            return []
        }
    }
}
