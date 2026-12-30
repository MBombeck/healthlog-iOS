import SwiftUI

/// "Stand 14:32": the one line that says the values under it are the last ones
/// this device holds, not what the server answered just now (#204).
///
/// It stands over the values, so the eye and VoiceOver meet the age before the
/// first figure. When the answer lands the line keeps its place and fades to
/// the time of it (``ChartDetailStore/pageAgeLine(now:)``); a page that opened
/// with current values has no such line.
struct StoredStateLine: View {
    let text: String?

    var body: some View {
        if let text {
            Text(verbatim: text)
                .hlText(.note)
                .contentTransition(.opacity)
                .hlAnimation(.default, value: text)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("metric.storedState")
        }
    }
}
