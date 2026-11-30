import Foundation
import ModelsR4

/// Imaging exams as FHIR R4, as the server builds them
/// (`src/lib/fhir/resources/imaging.ts`, server 1.50): one `DiagnosticReport`
/// per exam, category `RAD` (HL7 v2-0074 Radiology), code LOINC 18748-4
/// "Diagnostic imaging study" with modality, body part and side as text,
/// `effectiveDateTime` the exam day, the facility as a display-only
/// performer and the person's own summary as `conclusion`. No
/// `ImagingStudy`: there are no DICOM series, only the filed report and
/// pictures, which stay in the vault. The section "Imaging" makes every
/// report reachable from the Composition.
extension DoctorReportToFHIRBundle {
    static let imagingLOINC = "18748-4"
    static let radiologyCategorySystem = "http://terminology.hl7.org/CodeSystem/v2-0074"
    static let imagingSectionTitle = "Imaging"

    /// The server's English code text: "MRI, knee, left".
    static func imagingCodeText(_ exam: ImagingExam) -> String {
        let modality = switch exam.modality {
        case .mri: "MRI"
        case .ct: "CT"
        case .xRay: "X-ray"
        case .ultrasound: "Ultrasound"
        case .mammography: "Mammography"
        case .other, .unrecognized: "Imaging"
        }
        let side: String? = switch exam.side {
        case .left: "left"
        case .right: "right"
        case .both: "both sides"
        case nil: nil
        }
        return [modality, exam.bodyPart, side].compactMap { $0 }.joined(separator: ", ")
    }

    static func makeImagingReport(_ exam: ImagingExam, reportID: String, patientID: String) -> DiagnosticReport {
        let coding = Coding()
        coding.system = FHIRPrimitiveFactory.uri(loincSystemURI).asPrimitive()
        coding.code = FHIRString(imagingLOINC).asPrimitive()
        coding.display = FHIRString("Diagnostic imaging study").asPrimitive()
        let code = CodeableConcept()
        code.coding = [coding]
        code.text = FHIRString(imagingCodeText(exam)).asPrimitive()

        let report = DiagnosticReport(code: code, status: DiagnosticReportStatus.final.asPrimitive())
        report.id = FHIRString(reportID).asPrimitive()
        report.subject = entryReference(patientID)

        let categoryCoding = Coding()
        categoryCoding.system = FHIRPrimitiveFactory.uri(radiologyCategorySystem).asPrimitive()
        categoryCoding.code = FHIRString("RAD").asPrimitive()
        categoryCoding.display = FHIRString("Radiology").asPrimitive()
        let category = CodeableConcept()
        category.coding = [categoryCoding]
        report.category = [category]

        // The exam day as a FHIR date-only dateTime ("2026-05-12"): its
        // calendar date, never read in the device zone.
        if let day = CalendarDate.components(exam.performedAt) {
            report.effective = .dateTime(FHIRDateConverter.date(day).asPrimitive())
        }
        if let facility = exam.facility {
            let performer = Reference()
            performer.display = FHIRString(facility).asPrimitive()
            report.performer = [performer]
        }
        if let conclusion = exam.conclusion {
            report.conclusion = FHIRString(conclusion).asPrimitive()
        }
        return report
    }

    /// Appends one report per exam and the "Imaging" section. Nothing without
    /// exams.
    static func appendImaging(
        _ block: DoctorReportSpec.ImagingBlock?,
        to bundle: ModelsR4.Bundle,
        composition: Composition,
        patientID: String
    ) {
        guard let block, !block.exams.isEmpty else { return }
        var refs: [Reference] = []
        var entries = bundle.entry ?? []
        for exam in block.exams {
            let id = UUID().uuidString.lowercased()
            let report = makeImagingReport(exam, reportID: id, patientID: patientID)
            entries.append(makeEntry(fullURL: "urn:uuid:\(id)", resource: .diagnosticReport(report)))
            refs.append(entryReference(id))
        }
        bundle.entry = entries
        let section = CompositionSection()
        section.title = FHIRString(imagingSectionTitle).asPrimitive()
        section.text = makeNarrative(
            html: "<p>Imaging exams as recorded by the patient. The conclusion is the patient's own summary, "
                + "not the radiologist's report.</p>"
        )
        section.entry = refs
        composition.section = (composition.section ?? []) + [section]
    }
}
