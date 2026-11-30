#if DEBUG && canImport(UIKit)

    import Foundation
    import QuartzCore
    import UIKit

    /// **Frame times of the main thread, for the hitch measurement.**
    ///
    /// Only under `-uitest-hitch-probe <path>` (a UI test asks for it): a
    /// display link on the main run loop writes the wall time of every frame
    /// and the gap to the frame before it, one line each, into `<path>`. A
    /// gap well past one refresh interval is a frame the main thread did not
    /// deliver in time. The simulator reports no hitch numbers of its own
    /// (`XCTOSSignpostMetric`), so the UI test cuts this file at its own marks
    /// (``InsightsScrollPerformanceUITests``) and counts the late frames per
    /// gesture.
    @MainActor
    final class HitchProbe: NSObject {
        static let argument = "uitest-hitch-probe"

        private static var shared: HitchProbe?

        private let handle: FileHandle
        /// Wall clock minus media time, so the lines line up with the UI
        /// test's marks.
        private let wallOffset: TimeInterval
        private var link: CADisplayLink?
        private var lastTimestamp: CFTimeInterval = 0
        private var buffer = ""

        private init(handle: FileHandle) {
            self.handle = handle
            wallOffset = Date().timeIntervalSince1970 - CACurrentMediaTime()
        }

        /// Starts the probe when the launch asks for it; once per process.
        static func startIfRequested(defaults: UserDefaults = .standard) {
            guard shared == nil,
                  let path = defaults.string(forKey: argument), !path.isEmpty,
                  FileManager.default.createFile(atPath: path, contents: nil),
                  let handle = FileHandle(forWritingAtPath: path) else { return }
            let probe = HitchProbe(handle: handle)
            shared = probe
            let link = CADisplayLink(target: probe, selector: #selector(tick(_:)))
            link.add(to: .main, forMode: .common)
            probe.link = link
        }

        @objc private func tick(_ link: CADisplayLink) {
            let now = link.timestamp
            if lastTimestamp > 0 {
                let gap = (now - lastTimestamp) * 1000
                buffer += String(format: "%.4f %.2f\n", now + wallOffset, gap)
            }
            lastTimestamp = now
            // About a second of frames per write.
            if buffer.utf8.count > 1500 {
                handle.write(Data(buffer.utf8))
                buffer = ""
            }
        }
    }

#endif
