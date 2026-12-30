import SwiftUI

/// What the app can say about a reading beyond its value and its time: where
/// it came from, how it was recorded and why it cannot be edited (#294).
///
/// The one wording for every list and every detail page. A page shows it
/// through ``ReadingBackgroundDisclosure``, on a tap and never by itself.
struct ReadingBackground: Equatable {
    /// "Samsung Health, Galaxy Watch6, automatisch aufgezeichnet"
    let origin: String?
    /// Why the reading is locked.
    let lock: String?

    /// - Parameters:
    ///   - namesSource: `false` where the surface already shows the source,
    ///     so it is not said twice.
    ///   - explainsLock: `true` where the reading could otherwise be edited.
    init?(_ reading: Measurement, namesSource: Bool, explainsLock: Bool) {
        origin = Self.originLine(reading, namesSource: namesSource)
        lock = explainsLock && reading.isServerDerivedReadOnly ? String(localized: reading.readOnlyReason) : nil
        if origin == nil, lock == nil { return nil }
    }

    /// Everything as one sentence run, for VoiceOver.
    var spoken: String {
        [origin, lock].compactMap(\.self).joined(separator: ". ")
    }

    /// What VoiceOver reads as the value of the row or card that opens the
    /// note: closed, or open and the note itself, so it is heard with the
    /// double tap that opened it.
    func spokenState(isOpen: Bool) -> String {
        isOpen ? "\(String(localized: "Expanded")). \(spoken)" : String(localized: "Collapsed")
    }

    /// Source, app, device and way of recording, comma separated.
    static func originLine(_ reading: Measurement, namesSource: Bool) -> String? {
        let names = [
            namesSource ? reading.source.measurementRowLabel : nil,
            reading.origin?.app,
            reading.origin?.device
        ].compactMap(\.self)
        guard let method = reading.origin?.method?.label else { return HLRowDetail.joined(names) }
        // Alone on its line the phrase starts it; product names keep their
        // own spelling ("iPhone").
        guard !names.isEmpty else { return method.prefix(1).localizedUppercase + method.dropFirst() }
        return HLRowDetail.joined(names + [method])
    }
}

extension HealthKitRecordingMethod {
    /// The phrase as it stands inside a line.
    var label: String {
        switch self {
        case .active: String(localized: "measurement.recording.active")
        case .automatic: String(localized: "measurement.recording.automatic")
        case .manual: String(localized: "measurement.recording.manual")
        }
    }
}

/// The lines themselves, small and quiet under the reading they belong to.
struct ReadingBackgroundNote: View {
    let background: ReadingBackground
    /// `true` inside a ``ReadingBackgroundDisclosure``, whose spoken value
    /// already carries the lines.
    var isSpokenByOpener = false

    var body: some View {
        VStack(alignment: .leading, spacing: HLSpace.xxs) {
            if let origin = background.origin {
                line(origin).accessibilityIdentifier("measurement.origin")
            }
            if let lock = background.lock {
                line(lock).accessibilityIdentifier("measurement.readOnly.explain")
            }
        }
        .accessibilityHidden(isSpokenByOpener)
    }

    private func line(_ text: String) -> some View {
        Text(verbatim: text)
            .hlText(.footnote)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A reading that says more about itself on a tap; a second tap closes it.
///
/// The row or card is one button, so touch, VoiceOver, Voice Control, a
/// keyboard and the pointer all reach it, and its spoken value says whether it
/// is open and what stands there. The content places the note itself: under
/// the row in a list, inside the card on a detail page. Without anything to
/// say the content stays as it is, and while a list is being selected from,
/// the tap belongs to the selection.
struct ReadingBackgroundDisclosure<Content: View>: View {
    let background: ReadingBackground?
    /// A whole card rises under the pointer, a row is highlighted in place.
    var isCard = false
    /// Gets the note while it is open.
    @ViewBuilder let content: (ReadingBackgroundNote?) -> Content

    @Environment(\.editMode) private var editMode
    @State private var isOpen = false

    var body: some View {
        if let background, editMode?.wrappedValue.isEditing != true {
            Button { isOpen.toggle() } label: {
                content(isOpen ? ReadingBackgroundNote(background: background, isSpokenByOpener: true) : nil)
                    .contentShape(Rectangle())
            }
            .hlPressable(hover: isCard ? .lift : .highlight)
            .accessibilityElement(children: .combine)
            .accessibilityValue(Text(verbatim: background.spokenState(isOpen: isOpen)))
            .accessibilityHint(isOpen ? Text(verbatim: "") : Text("measurement.background.hint"))
            .accessibilityIdentifier("measurement.background")
        } else {
            content(nil)
        }
    }
}
