import Foundation

// An edit made without a connection stands on the screen at once. These apply
// the fields a patch carries onto the row the store shows; the next load brings
// the server's own answer.

extension RecordPatchField {
    /// The field after the edit, `current` being what it held.
    func applied(to current: Value?) -> Value? {
        switch self {
        case .unchanged: current
        case .clear: nil
        case let .set(value): value
        }
    }
}

extension LabResultDTO {
    func applying(_ patch: LabResultPatch) -> LabResultDTO {
        // A new number or range has no verdict yet; the app never works one out.
        let judged = patch.value == nil && patch.valueText == nil
            && patch.referenceLow == .unchanged && patch.referenceHigh == .unchanged && patch.unit == nil
        let hasNote = switch patch.note {
        case .unchanged: hasNote
        case .clear: false
        case let .set(text): !text.isEmpty
        }
        return LabResultDTO(
            id: id,
            biomarkerId: biomarkerId,
            panel: patch.panel.applied(to: panel),
            analyte: patch.analyte ?? analyte,
            value: patch.value ?? value,
            valueText: patch.valueText ?? valueText,
            unit: patch.unit ?? unit,
            referenceLow: patch.referenceLow.applied(to: referenceLow),
            referenceHigh: patch.referenceHigh.applied(to: referenceHigh),
            takenAt: patch.takenAt ?? takenAt,
            source: source,
            hasNote: hasNote,
            rangeStatus: judged ? rangeStatus : .unknown,
            createdAt: createdAt,
            updatedAt: updatedAt,
            converted: judged ? converted : nil,
            sourceValue: judged ? sourceValue : nil,
            sourceUnit: judged ? sourceUnit : nil,
            printedReferenceText: printedReferenceText
        )
    }
}

extension BiomarkerDTO {
    func applying(_ patch: BiomarkerPatch) -> BiomarkerDTO {
        let context = patch.context.applied(to: context)
        return BiomarkerDTO(
            id: id,
            name: patch.name ?? name,
            unit: patch.unit ?? unit,
            lowerBound: patch.lowerBound.applied(to: lowerBound),
            upperBound: patch.upperBound.applied(to: upperBound),
            panel: patch.panel.applied(to: panel),
            hasContext: patch.context == .unchanged ? hasContext : !(context ?? "").isEmpty,
            context: context,
            hidden: patch.hidden ?? hidden,
            createdAt: createdAt,
            updatedAt: updatedAt,
            aliases: patch.aliases ?? aliases,
            units: patch.units ?? units
        )
    }
}

extension CustomMetricDTO {
    func applying(_ patch: CustomMetricPatch) -> CustomMetricDTO {
        CustomMetricDTO(
            id: id,
            name: patch.name ?? name,
            unit: patch.unit ?? unit,
            targetLow: patch.targetLow.applied(to: targetLow),
            targetHigh: patch.targetHigh.applied(to: targetHigh),
            decimals: patch.decimals.applied(to: decimals),
            description: patch.description.applied(to: description),
            correlationEnabled: patch.correlationEnabled ?? correlationEnabled,
            createdAt: createdAt,
            updatedAt: updatedAt,
            latest: latest,
            entryCount: entryCount
        )
    }
}

extension CustomMetricEntryDTO {
    func applying(_ patch: CustomMetricEntryPatch) -> CustomMetricEntryDTO {
        CustomMetricEntryDTO(
            id: id,
            customMetricId: customMetricId,
            value: patch.value ?? value,
            unit: unit,
            measuredAt: patch.measuredAt ?? measuredAt,
            note: patch.note.applied(to: note),
            createdAt: createdAt
        )
    }
}

extension IllnessEpisodeDTO {
    /// The placeholder of an episode created without a connection.
    init(queued body: IllnessEpisodeCreate, id: String, now: Date = .now) {
        let stamp = now.ISO8601Format()
        self.init(
            id: id,
            label: body.label,
            type: body.type,
            lifecycle: body.lifecycle ?? .acute,
            onsetAt: body.onsetAt ?? stamp,
            resolvedAt: body.resolvedAt,
            parentConditionId: body.parentConditionId,
            note: body.note,
            createdAt: stamp,
            updatedAt: stamp
        )
    }

    /// `resolvedAt`, `parentConditionId` and `note` always travel (`null`
    /// clears), so the patch holds their full state.
    func applying(_ patch: IllnessEpisodePatch) -> IllnessEpisodeDTO {
        var edited = IllnessEpisodeDTO(
            id: id,
            label: patch.label ?? label,
            type: patch.type ?? type,
            lifecycle: patch.lifecycle ?? lifecycle,
            onsetAt: patch.onsetAt ?? onsetAt,
            resolvedAt: patch.resolvedAt,
            parentConditionId: patch.parentConditionId,
            note: patch.note,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
        edited.related = related
        return edited
    }

    func resolved(at instant: String) -> IllnessEpisodeDTO {
        applying(IllnessEpisodePatch(resolvedAt: instant, parentConditionId: parentConditionId, note: note))
    }
}

extension IllnessDayLogDTO {
    init(queued body: IllnessDayLogUpsert, episodeId: String, replacing stored: IllnessDayLogDTO?, now: Date = .now) {
        self.init(
            id: stored?.id ?? OutboxQueue.makeProvisionalEntityID(),
            episodeId: episodeId,
            date: body.date,
            functionalImpact: body.functionalImpact,
            feverC: body.feverC,
            symptoms: body.symptoms,
            note: body.note,
            updatedAt: now.ISO8601Format()
        )
    }
}
