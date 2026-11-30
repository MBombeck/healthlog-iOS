import SwiftUI
import UIKit

/// **Kurvenblatt**: the timeline's board alone on the whole screen, like the
/// chart on the clipboard at the foot of a hospital bed. Values as lines,
/// medications as bars, events as marks, one time axis for all of it, and
/// nothing else: no bars, no summary, no period control in the way.
///
/// Every lane and every value line stands on the one screen; the rows share
/// its height (``TimelineFullChartLayout``) and the chart only scrolls when
/// they cannot get any lower. The board is the page's own
/// (``TimelineBoardView``) with other row measures, so a tap picks a period,
/// two fingers zoom and a sideways swipe moves the axis exactly as there.
///
/// The controls float: the X, the period and the menu of lines and lanes.
/// They fade after a rest and any touch brings them back
/// (``TimelineChromeState``); with VoiceOver, Switch Control or an
/// accessibility text size they stay. The X, Esc, VoiceOver's escape and a
/// swipe down close the chart.
struct TimelineFullChart: View {
    let session: TimelineSession
    let store: TimelineStore?

    @Environment(\.unitPreferences) private var units
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    @State private var chrome = TimelineChromeState()
    /// The room inside the safe area.
    @State private var size: CGSize = .zero
    /// The floating controls in window coordinates.
    @State private var frames: [Control: CGRect] = [:]
    /// How far a swipe down has pulled the chart.
    @State private var pull: CGFloat = 0

    private enum Control: Hashable {
        case close
        case period
        case choices
    }

    /// The key that opens the chart from the page and closes it again.
    static let shortcut = KeyboardShortcut("f", modifiers: [.command, .shift])

    var body: some View {
        ZStack(alignment: .top) {
            Color.clear
            if size.height > 0 { chart }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .offset(y: Self.pullOffset(pull))
        .overlay(alignment: .top) { topControls.accessibilitySortPriority(2) }
        .overlay(alignment: .bottom) { bottomControls.accessibilitySortPriority(1) }
        .background { HLSurface.primary.ignoresSafeArea() }
        .background { keyCommands }
        .statusBarHidden()
        .timelineChrome($chrome, autoHides: autoHides, store: store, floatingControls: floatingControls)
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape) { close() }
        .accessibilityIdentifier("timeline.fullChart")
    }

    // MARK: - Chart

    @ViewBuilder
    private var chart: some View {
        if let store, let read = store.read {
            let wording = TimelineWording(read: read, units: units)
            let content = TimelineBoardContent.make(
                read: read,
                window: store.window,
                today: store.today,
                chosenValues: store.values,
                hiddenLanes: store.hiddenLanes,
                wording: wording
            )
            if content.isEmpty, TimelineStore.isEmpty(read) {
                HLEmptyState(icon: "calendar.day.timeline.left", title: "timeline.empty.title", message: "timeline.empty.message")
                    .frame(maxHeight: .infinity)
            } else {
                board(content, store: store, wording: wording)
            }
        } else if let store, store.phase == .idle || store.phase == .loading {
            TimelineSkeleton()
                .padding(.horizontal, HLLayout.pageMargin)
                .padding(.top, Self.controlsClearance)
        } else {
            HLEmptyState(icon: "exclamationmark.triangle", title: "timeline.failed.title")
                .frame(maxHeight: .infinity)
        }
    }

    private func board(_ content: TimelineBoardContent, store: TimelineStore, wording: TimelineWording) -> some View {
        let layout = layout(for: content)
        return ScrollView(.vertical) {
            TimelineBoardView(content: content, store: store, wording: wording, density: layout.density)
                // The rows rebuild only when what they draw changes.
                .equatable()
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("timeline.fullChart.board")
                .opacity(store.isRefreshing ? 0.7 : 1)
                .animation(.easeOut(duration: 0.2), value: store.isRefreshing)
                .padding(.horizontal, HLLayout.pageMargin)
                .padding(.top, Self.topReserve)
        }
        // A chart that fits stands still; it only moves when it has to scroll.
        .scrollBounceBehavior(.basedOnSize)
        // A swipe down puts the chart away. Where it scrolls, the swipe is
        // the scroll and the X closes.
        .gesture(
            TimelineDownwardPan(isEnabled: !layout.scrolls) { distance in
                pull = reduceMotion ? 0 : max(0, distance)
            } onEnd: { distance, velocity in
                if TimelineDownwardPan.closes(distance: distance, velocity: velocity) {
                    close()
                } else {
                    withAnimation(reduceMotion ? nil : .snappy) { pull = 0 }
                }
            }
        )
    }

    /// The rows for the room there is. The board lays itself out from the
    /// width it is given, so the same width decides here whether the names
    /// stand in a column or above their tracks.
    private func layout(for content: TimelineBoardContent) -> TimelineFullChartLayout {
        TimelineFullChartLayout.fit(
            height: size.height - Self.topReserve,
            style: TimelineLayoutStyle.style(width: size.width - 2 * HLLayout.pageMargin, typeSize: typeSize),
            lanes: content.lanes.map(\.rows.count),
            values: content.values.count,
            typeSize: typeSize,
            lines: .at(typeSize),
            labelColumn: TimelineDensity.forHeight(size.height).labelColumn
        )
    }

    // MARK: - Controls

    private var showsBoard: Bool {
        store?.read != nil
    }

    private var autoHides: Bool {
        TimelineChromeState.autoHidesFullChart(
            showsBoard: showsBoard,
            assistiveTechnology: voiceOver || switchControl,
            accessibilityTextSize: typeSize.isAccessibilitySize
        )
    }

    /// The period stands between the X and the menu where the three fit in
    /// one row, else at the foot, where the page has it.
    private var periodOnTop: Bool {
        Self.periodOnTop(width: size.width)
    }

    /// Whether the chosen period is named at the foot of the chart.
    nonisolated static func namesChosenPeriod(picked: Bool, controlsHidden: Bool, voiceOver: Bool) -> Bool {
        voiceOver || (picked && !controlsHidden)
    }

    /// The room kept free above the chart: the controls' row, whether they
    /// stay (an assistive technology, large text) or step aside after a
    /// rest. Shown again, the X stood on "Medikamente" (beta-day, build 328);
    /// with its own row it never covers a name, and the board does not move
    /// when the controls come and go.
    nonisolated static var topReserve: CGFloat {
        controlsClearance
    }

    nonisolated static func periodOnTop(width: CGFloat) -> Bool {
        width >= TimelineLayoutStyle.boardMinimumWidth
    }

    /// The room the X and the menu take at the top.
    nonisolated static let controlsClearance: CGFloat = HLLayout.iconButton + 2 * HLSpace.sm

    /// The controls a touch can land on: none while they are away.
    private var floatingControls: [CGRect] {
        chrome.isHidden ? [] : Array(frames.values)
    }

    @ViewBuilder
    private var topControls: some View {
        if !chrome.isHidden {
            HStack(alignment: .center, spacing: HLSpace.sm) {
                HLIconButton(systemImage: HLDismissButton.systemImage, label: HLControlWord.close.key, style: .bar) {
                    close()
                }
                .accessibilityIdentifier("timeline.fullChart.close")
                .modifier(frame(of: .close))
                Spacer(minLength: 0)
                if periodOnTop, let store, showsBoard {
                    periodControl(store)
                        // The capsule brings room under it for the foot of
                        // a page; the same above keeps it level with the X.
                        .padding(.top, HLSpace.sm)
                    Spacer(minLength: 0)
                }
                if let store, let read = store.read {
                    HLIconButton(systemImage: "slider.horizontal.3", label: "timeline.choices.title", style: .bar, menu: {
                        TimelineChoicesMenu(store: store, wording: TimelineWording(read: read, units: units))
                    })
                    .accessibilityIdentifier("timeline.fullChart.choices")
                    .modifier(frame(of: .choices))
                }
            }
            .padding(.horizontal, HLLayout.pageMargin)
            .padding(.top, HLSpace.sm)
            .transition(.opacity)
        }
    }

    private var bottomControls: some View {
        VStack(spacing: HLSpace.sm) {
            // With the controls, and gone with them: at rest the chart is
            // the chart alone, the band marks the period. VoiceOver keeps it.
            if let store, let read = store.read, let day = store.summaryDay,
               Self.namesChosenPeriod(picked: store.selectedDay != nil, controlsHidden: chrome.isHidden, voiceOver: voiceOver)
            {
                chosenPeriod(day, read: read, store: store)
            }
            if !chrome.isHidden, !periodOnTop, let store, showsBoard {
                periodControl(store)
                    .transition(.opacity)
            }
        }
    }

    private func periodControl(_ store: TimelineStore) -> some View {
        HLFloatingPeriodControl(
            selection: Binding(
                get: { store.period },
                set: { choice in withAnimation(reduceMotion ? nil : .snappy) { store.choose(choice) } }
            ),
            accessibilityLabelText: "timeline.period.label"
        )
        .modifier(frame(of: .period))
    }

    /// The chosen period by name, where the page has its summary: the one
    /// line of it the chart keeps. VoiceOver steps from period to period on
    /// it, as on the summary's heading.
    private func chosenPeriod(_ day: Int, read: TimelineRead, store: TimelineStore) -> some View {
        let start = TimelineDay.bucketStart(day, read.bucket)
        return Text(TimelineSummaryCard.title(from: start, bucket: read.bucket))
            .hlText(.rowTitle)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .contentTransition(.numericText())
            .padding(.horizontal, HLSpace.md)
            .padding(.vertical, HLSpace.sm)
            // A label, not a control: opaque like a card, never glass.
            .background(HLSurface.secondary, in: Capsule())
            .padding(.horizontal, HLLayout.pageMargin)
            .padding(.bottom, periodOnTop || chrome.isHidden ? HLSpace.sm : 0)
            .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: start)
            .allowsHitTesting(false)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("timeline.fullChart.period")
            .accessibilityHint(Text("timeline.selection.accessibilityHint"))
            .accessibilityAdjustableAction { direction in
                store.selectedDay = TimelineSummaryCard.step(
                    direction, from: start, bucket: read.bucket, window: store.window, today: store.today
                )
            }
    }

    private func frame(of control: Control) -> TimelineFrameReader<Control> {
        TimelineFrameReader(key: control) { frames[control] = $0 }
    }

    // MARK: - Leaving

    private func close() {
        session.closeFullChart()
    }

    /// Esc, and the key that opened the chart, close it. In the key-command
    /// responder chain and the shortcut overlay, not on screen.
    private var keyCommands: some View {
        Group {
            Button(HLControlWord.close.key, systemImage: HLDismissButton.systemImage) { close() }
                .keyboardShortcut(.cancelAction)
            Button(HLControlWord.close.key, systemImage: HLDismissButton.systemImage) { close() }
                .keyboardShortcut(Self.shortcut)
        }
        .labelStyle(.titleAndIcon)
        .opacity(0)
        .frame(width: 0, height: 0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// The chart follows a swipe down by half the finger's way: enough to
    /// say "this goes away", without tearing the sheet off its paper.
    nonisolated static func pullOffset(_ pull: CGFloat) -> CGFloat {
        max(0, pull) / 2
    }
}

/// Reports a view's frame in window coordinates.
private struct TimelineFrameReader<Key: Hashable>: ViewModifier {
    let key: Key
    let report: (CGRect) -> Void

    func body(content: Content) -> some View {
        content.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { report($0) }
    }
}

extension View {
    /// Presents the full chart from this view while the session shows it
    /// and this view is the one to present it
    /// (``TimelineSession/presentsFullChart(shown:acrossIsUp:fromAcross:)``).
    func timelineFullChartCover(session: TimelineSession, store: TimelineStore?, fromAcross: Bool) -> some View {
        fullScreenCover(
            isPresented: Binding(
                get: {
                    TimelineSession.presentsFullChart(
                        shown: session.showsFullChart, acrossIsUp: session.showsAcross, fromAcross: fromAcross
                    )
                },
                // Only the chart's own ways out close it; a cover SwiftUI
                // takes down to rebuild it comes back with the session's state.
                set: { _ in }
            ),
            content: { TimelineFullChart(session: session, store: store) }
        )
    }
}

/// A pan that begins only when the finger moves down, so a tap, a hold and
/// a sideways swipe over the board stay what they are.
struct TimelineDownwardPan: UIGestureRecognizerRepresentable {
    /// Off where the chart scrolls: there a swipe down is the scroll.
    var isEnabled = true
    /// The distance moved down since the pan began, in points.
    let onChange: (CGFloat) -> Void
    /// The distance and the speed downwards when the finger lifted.
    let onEnd: (_ distance: CGFloat, _ velocity: CGFloat) -> Void

    /// From this far down the chart closes, however slowly.
    nonisolated static let closingDistance: CGFloat = 120
    /// A flick closes from a shorter way: at least this far and this fast.
    nonisolated static let flickDistance: CGFloat = 24
    nonisolated static let flickVelocity: CGFloat = 800

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.maximumNumberOfTouches = 1
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context _: Context) {
        recognizer.isEnabled = isEnabled
    }

    func makeCoordinator(converter _: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context _: Context) {
        switch recognizer.state {
        case .changed:
            onChange(recognizer.translation(in: recognizer.view).y)
        case .ended:
            onEnd(recognizer.translation(in: recognizer.view).y, recognizer.velocity(in: recognizer.view).y)
        case .cancelled, .failed:
            onEnd(0, 0)
        default:
            break
        }
    }

    /// Whether a movement of `velocity` reads as a swipe down.
    nonisolated static func isDownward(_ velocity: CGPoint) -> Bool {
        velocity.y > 0 && velocity.y > abs(velocity.x) * 1.5
    }

    /// Whether a swipe that ended `distance` points down at `velocity`
    /// points a second closes the chart.
    nonisolated static func closes(distance: CGFloat, velocity: CGFloat) -> Bool {
        distance >= closingDistance || (distance >= flickDistance && velocity >= flickVelocity)
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
            return TimelineDownwardPan.isDownward(pan.velocity(in: pan.view))
        }
    }
}
