#if DEBUG
    import SwiftUI

    /// **Where the fold lies, as the system says it** (#351).
    ///
    /// Under `-uitest-record <folder>` the open iPhone Duo's division regions
    /// are written to `<folder>/_fold.json` each time the window or the hinge
    /// changes. The screenshot matrix copies the file beside each picture and
    /// `scripts/award-matrix.py` holds the frames of the tiles against it, so
    /// the check measures the fold instead of assuming points 455 to 495, and
    /// knows the book pose (an active region) from the flat one. A device
    /// without a fold writes no region.
    ///
    /// A probe for pictures, not a layout tool: no screen reads it, and a
    /// Release build does not contain it.
    struct FoldProbe: View {
        /// `HealthLogUITests/Support/FoldFile.swift` reads the same name.
        static let fileName = "_fold.json"

        struct Record: Codable, Equatable {
            struct Region: Codable, Equatable {
                var x: Double
                var y: Double
                var width: Double
                var height: Double
                /// Divides the window right now: the book pose.
                var active: Bool
            }

            var width: Double
            var height: Double
            var regions: [Region]
        }

        @State private var hingeChanges = 0

        var body: some View {
            if let folder = HermeticRecorder.folder, #available(iOS 27.1, *) {
                GeometryReader { proxy in
                    Color.clear
                        // The angle can change while the window keeps its size.
                        .onChange(of: hingeChanges, initial: true) { Self.write(Self.record(proxy), to: folder) }
                        .onChange(of: Self.record(proxy)) { _, record in Self.write(record, to: folder) }
                }
                .ignoresSafeArea()
                .onHingeChange { _, _ in hingeChanges += 1 }
                .accessibilityHidden(true)
            }
        }

        @available(iOS 27.1, *)
        private static func record(_ proxy: GeometryProxy) -> Record {
            // Not mirrored: the frames of the element tree are not either.
            let regions = proxy.reservedRegions(kind: .division, options: .includeInactive, layoutDirectionBehavior: .fixed)
            return Record(
                width: proxy.size.width, height: proxy.size.height,
                regions: regions.map { region in
                    let frame = region.frame
                    return .init(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height, active: region.isActive)
                }
            )
        }

        static func write(_ record: Record, to folder: URL) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? JSONEncoder().encode(record).write(to: folder.appendingPathComponent(fileName), options: .atomic)
        }
    }
#endif
