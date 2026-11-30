import Foundation
@testable import HealthLog
import SwiftUI
import Testing

/// **Device finding on build 333: the dimmed lock screen broke the card.**
///
/// Lit, the dose Activity read "1:35"; with the display off (Always-On,
/// `isLuminanceReduced`) the system spelled the same `Text(_, style: .timer)`
/// out as "1 Stunde und 35 Minuten", which pushed the name aside and changed
/// the card. The clock now picks a text that keeps its digits when dimmed
/// (``DoseActivityClock/Face``), so the system only dims.
@Suite("Live Activity: the dimmed lock screen keeps the clock's format and the card's measures")
@MainActor
struct LiveActivityAlwaysOnTests {
    private let due = Date(timeIntervalSince1970: 1_795_723_200)

    /// Distances as the finding had them, clear of a change in digit count
    /// while the test runs.
    private static let distances: [TimeInterval] = [95 * 60 + 20, 12 * 60 + 30, -(7 * 60 + 30), -(67 * 60 + 30)]

    private static let fonts: [Font] = [
        .title3.weight(.semibold).monospacedDigit(),
        .title2.weight(.semibold).monospacedDigit(),
        .caption.monospacedDigit(),
        .body.monospacedDigit()
    ]

    private func clock(in distance: TimeInterval) -> DoseActivityClock {
        DoseActivityClock(target: Date.now.addingTimeInterval(distance), caption: distance < 0 ? .overdue : .aroundDue)
    }

    // MARK: The choice of the text

    @Test("lit, the clock is the one timer text, whenever it is rendered")
    func litFaceReadsNoRenderTime() {
        let clock = DoseActivityClock(target: due, caption: .aroundDue)
        for offset: TimeInterval in [-7200, -1, 0, 1, 7200] {
            #expect(clock.face(dimmed: false, renderedAt: due.addingTimeInterval(offset)) == .running)
        }
    }

    @Test("dimmed, it counts down to the due time before it and on from it after it")
    func dimmedFaceKeepsTheDigits() {
        let clock = DoseActivityClock(target: due, caption: .aroundDue)
        let before = due.addingTimeInterval(-5700)
        #expect(clock.face(dimmed: true, renderedAt: before) == .countdown(before ... due))
        #expect(clock.face(dimmed: true, renderedAt: due) == .countUp(due ... .distantFuture))
        #expect(clock.face(dimmed: true, renderedAt: due.addingTimeInterval(1380)) == .countUp(due ... .distantFuture))
    }

    // MARK: The measures

    @Test("the finding itself: dimmed, a plain timer text is spelled out and far wider")
    func plainTimerTextGrowsWhenDimmed() throws {
        let target = Date.now.addingTimeInterval(95 * 60 + 20)
        let text = Text(target, style: .timer).font(Self.fonts[0])
        let lit = try DesignContractMeasure.size(of: text.environment(\.isLuminanceReduced, false), width: nil, language: "de")
        let dimmed = try DesignContractMeasure.size(of: text.environment(\.isLuminanceReduced, true), width: nil, language: "de")
        // Without this the equal sizes below would prove nothing.
        #expect(dimmed.width > lit.width * 1.5, "lit \(lit), dimmed \(dimmed)")
    }

    @Test("the clock takes the same size lit and dimmed, before and after the due time, in every font the Activities use")
    func clockSizeDoesNotDependOnTheMode() throws {
        for distance in Self.distances {
            for (index, font) in Self.fonts.enumerated() {
                let view = LADoseClock(clock: clock(in: distance)).font(font)
                let lit = try DesignContractMeasure.size(of: view.environment(\.isLuminanceReduced, false), width: nil, language: "de")
                let dimmed = try DesignContractMeasure.size(of: view.environment(\.isLuminanceReduced, true), width: nil, language: "de")
                #expect(lit == dimmed, "distance \(distance), font \(index): lit \(lit), dimmed \(dimmed)")
            }
        }
    }

    @Test("both lock screen cards keep their size and the place of the name when dimmed")
    func cardsDoNotReflow() throws {
        for distance in Self.distances {
            let clock = clock(in: distance)
            for card in LockScreenCardKind.allCases {
                func size(dimmed: Bool) throws -> CGSize {
                    try DesignContractMeasure.size(
                        of: LockScreenCardRebuild(kind: card, clock: clock) { LADoseClock(clock: clock) }
                            .environment(\.isLuminanceReduced, dimmed),
                        width: 360,
                        language: "de"
                    )
                }
                let lit = try size(dimmed: false)
                let dimmed = try size(dimmed: true)
                #expect(lit == dimmed, "\(card), distance \(distance): lit \(lit), dimmed \(dimmed)")
            }
        }
    }

    // MARK: The sheets

    /// Lit, dimmed and dimmed with the old clock, one under the other. Written
    /// only where `HL_LA_AOD_OUT` (`TEST_RUNNER_HL_LA_AOD_OUT` for xcodebuild) names a directory; never into
    /// the source tree.
    @Test("the comparison sheets render for both cards, light and dark")
    func sheets() throws {
        let clock = clock(in: 95 * 60 + 20)
        let out = ProcessInfo.processInfo.environment["HL_LA_AOD_OUT"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let out {
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        }
        for card in LockScreenCardKind.allCases {
            for scheme in [ColorScheme.light, .dark] {
                let sheet = VStack(alignment: .leading, spacing: 10) {
                    Self.row("Display an") {
                        LockScreenCardRebuild(kind: card, clock: clock) { LADoseClock(clock: clock) }
                            .environment(\.isLuminanceReduced, false)
                    }
                    Self.row("Display aus, neu") {
                        LockScreenCardRebuild(kind: card, clock: clock) { LADoseClock(clock: clock) }
                            .environment(\.isLuminanceReduced, true)
                            .overlay(Color.black.opacity(0.45).clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous)))
                    }
                    Self.row("Display aus, Build 333") {
                        LockScreenCardRebuild(kind: card, clock: clock) { Text(clock.target, style: .timer) }
                            .environment(\.isLuminanceReduced, true)
                            .overlay(Color.black.opacity(0.45).clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous)))
                    }
                }
                .padding(16)
                .frame(width: 392)
                .background(Color.black)
                .environment(\.colorScheme, scheme)
                .environment(\.locale, Locale(identifier: "de"))
                let renderer = ImageRenderer(content: sheet)
                renderer.scale = 3
                let image = try #require(renderer.uiImage, "\(card) \(scheme) did not render")
                #expect(image.size.width == 392 && image.size.height > 300)
                if let out {
                    let name = "\(card.rawValue)-\(scheme == .dark ? "dunkel" : "hell").png"
                    try #require(image.pngData()).write(to: out.appendingPathComponent(name))
                }
            }
        }
    }

    private static func row(_ title: String, @ViewBuilder card: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: title).font(.caption).foregroundStyle(.white.opacity(0.7))
            card()
        }
    }
}

private enum LockScreenCardKind: String, CaseIterable {
    case eigene
    case relay
}

/// The two lock screen cards, rebuilt with the measures of
/// `MedicationLockScreenView` and `RelayDoseLockScreenView` (the extension's
/// views cannot be built in the test host: they take an `ActivityViewContext`).
/// The clock is the view handed in, so the Activities' own `LADoseClock` is
/// what gets laid out.
private struct LockScreenCardRebuild<Clock: View>: View {
    let kind: LockScreenCardKind
    let clock: DoseActivityClock
    @ViewBuilder let clockView: () -> Clock

    private var isOverdue: Bool {
        clock.caption == .overdue
    }

    private var caption: String {
        isOverdue ? "überfällig" : "zur Fälligkeit"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch kind {
            case .eigene: ownHeader
            case .relay: relayHeader
            }
            Label { Text(verbatim: "Einnehmen") } icon: { Image(systemName: "checkmark") }
                .font(.headline)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .laMedTakenPill(pendingConfirm: false)
        }
        .padding(16)
        .background(LAColor.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private var ownHeader: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "pills.fill")
                .font(.title2)
                .foregroundStyle(LAColor.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: "Lisinopril")
                    .font(.headline)
                    .foregroundStyle(LAColor.text)
                    .lineLimit(2)
                Text(verbatim: "5 mg, fällig um 21:00")
                    .font(.subheadline)
                    .foregroundStyle(LAColor.textSecondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 1) {
                clockView()
                    .font(.title3.weight(.semibold).monospacedDigit())
                    .foregroundStyle(isOverdue ? LAColor.warn : LAColor.text)
                    .multilineTextAlignment(.trailing)
                Text(verbatim: caption)
                    .font(.caption2)
                    .foregroundStyle(isOverdue ? LAColor.warn : LAColor.textSecondary)
            }
            .frame(minWidth: 52, alignment: .trailing)
        }
    }

    private var relayHeader: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "pills.fill")
                .font(.title2)
                .foregroundStyle(LAColor.accent)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: "Lisinopril")
                    .font(.headline)
                    .foregroundStyle(LAColor.text)
                    .lineLimit(2)
                Text(verbatim: caption)
                    .font(.subheadline)
                    .foregroundStyle(isOverdue ? LAColor.danger : LAColor.textSecondary)
            }
            Spacer(minLength: 0)
            clockView()
                .font(.title2.weight(.semibold).monospacedDigit())
                .foregroundStyle(isOverdue ? LAColor.danger : LAColor.text)
                .multilineTextAlignment(.trailing)
                .frame(minWidth: 72, alignment: .trailing)
        }
    }
}
