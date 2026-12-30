import SwiftUI

/// Says a line that turns up on its own.
///
/// SwiftUI does not read a view that appears while VoiceOver rests elsewhere,
/// so a banner, a failed save or an undo hint that shows for a few seconds
/// was never heard. Everything that turns up without the person having moved
/// to it goes through here.
@MainActor
public enum HLAnnouncement {
    /// Whether a screen reader is running right now.
    public static var isVoiceOverRunning: Bool {
        #if canImport(UIKit)
            UIAccessibility.isVoiceOverRunning
        #else
            false
        #endif
    }

    /// - Parameter urgent: for a line with a deadline or a failure. It is
    ///   said even when VoiceOver is about to read something else, such as
    ///   the row a closing menu puts the focus back on.
    public static func post(_ text: String, urgent: Bool = false) {
        guard !text.isEmpty else { return }
        var line = AttributedString(text)
        if urgent { line.accessibilitySpeechAnnouncementPriority = .high }
        AccessibilityNotification.Announcement(line).post()
    }
}

public extension View {
    /// Says `text` when the view turns up and again when the words change.
    /// `nil` says nothing.
    func hlAnnounces(_ text: String?, urgent: Bool = false) -> some View {
        onChange(of: text, initial: true) { _, text in
            if let text { HLAnnouncement.post(text, urgent: urgent) }
        }
    }
}
