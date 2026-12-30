import SwiftUI

/// The way around typing the server address: one centred text link that
/// unfolds the paste button and the QR scanner, like "Advanced" beside it.
///
/// Paste is the system's `PasteButton`, so iOS asks no permission question for
/// the clipboard. The scan stays on the device. Both hand over the raw text;
/// ``ServerLink`` decides what it is.
struct ServerLinkIntake: View {
    let onText: @MainActor @Sendable (String) -> Void

    static let toggleIdentifier = "onboarding.serverurl.link"
    static let pasteIdentifier = "onboarding.serverurl.link.paste"
    static let scanIdentifier = "onboarding.serverurl.link.scan"

    @State private var isExpanded = false
    @State private var showsScanner = false

    var body: some View {
        VStack(spacing: HLSpace.sm) {
            HLLinkButton("onboarding.serverurl.link.toggle", isExpanded: isExpanded) {
                withAnimation(.easeInOut(duration: 0.25)) { isExpanded.toggle() }
            }
            .accessibilityIdentifier(Self.toggleIdentifier)

            if isExpanded {
                HLButtonRow {
                    PasteButton(payloadType: String.self, onPaste: Self.pasteAction(onText))
                        .buttonBorderShape(.capsule)
                        .frame(maxWidth: .infinity, minHeight: HLHitTarget.minimum)
                        .accessibilityIdentifier(Self.pasteIdentifier)
                    #if canImport(UIKit) && canImport(VisionKit)
                        if QRCodeScannerView.isSupported {
                            HLButton(
                                "onboarding.serverurl.link.scan",
                                systemImage: "qrcode.viewfinder",
                                variant: .secondary
                            ) {
                                showsScanner = true
                            }
                            .accessibilityIdentifier(Self.scanIdentifier)
                        }
                    #endif
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        #if canImport(UIKit) && canImport(VisionKit)
        .sheet(isPresented: $showsScanner) {
            ServerQRScanSheet { text in
                showsScanner = false
                onText(text)
            }
        }
        #endif
    }

    /// Built outside the main actor: the SDK does not say where it calls the
    /// paste handler, and a main-actor closure would trap elsewhere.
    private nonisolated static func pasteAction(
        _ onText: @escaping @MainActor @Sendable (String) -> Void
    ) -> ([String]) -> Void {
        { texts in
            guard let text = texts.first else { return }
            Task { @MainActor in onText(text) }
        }
    }
}

#if canImport(UIKit) && canImport(VisionKit)
    import AVFoundation
    import UIKit
    import VisionKit

    /// The scanner in the app's sheet frame. Asks for the camera first; a
    /// refusal shows the way to Settings instead of a black picture.
    private struct ServerQRScanSheet: View {
        let onCode: (String) -> Void

        @Environment(\.openURL) private var openURL
        /// `nil` while iOS asks.
        @State private var cameraAllowed: Bool?

        var body: some View {
            HLSheetScaffold("onboarding.serverurl.link.scan") {
                Group {
                    switch cameraAllowed {
                    case true?:
                        QRCodeScannerView(onCode: onCode, onError: { cameraAllowed = false })
                            .ignoresSafeArea(edges: .bottom)
                    case false?:
                        HLEmptyState(
                            icon: "camera",
                            title: "onboarding.serverurl.link.camera.title",
                            message: "onboarding.serverurl.link.camera.body"
                        ) {
                            HLButton("onboarding.permission.openSettings", variant: .secondary) {
                                guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                                openURL(url)
                            }
                        }
                    case nil:
                        ProgressView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .task { cameraAllowed = await AVCaptureDevice.requestAccess(for: .video) }
            }
        }
    }

    /// VisionKit's live scanner, limited to QR codes. Reports the first code
    /// and stops. Nothing is recorded and nothing leaves the device.
    struct QRCodeScannerView: UIViewControllerRepresentable {
        let onCode: (String) -> Void
        /// The camera is restricted or was taken away.
        let onError: () -> Void

        /// Whether this device can scan at all; the button hides when not.
        static var isSupported: Bool {
            DataScannerViewController.isSupported
        }

        func makeUIViewController(context: Context) -> DataScannerViewController {
            let controller = DataScannerViewController(
                recognizedDataTypes: [.barcode(symbologies: [.qr])],
                isHighlightingEnabled: true
            )
            controller.delegate = context.coordinator
            return controller
        }

        func updateUIViewController(_ controller: DataScannerViewController, context: Context) {
            guard !controller.isScanning, !context.coordinator.isFinished else { return }
            do {
                try controller.startScanning()
            } catch {
                context.coordinator.fail()
            }
        }

        static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator _: Coordinator) {
            controller.stopScanning()
        }

        func makeCoordinator() -> Coordinator {
            Coordinator(onCode: onCode, onError: onError)
        }

        @MainActor
        final class Coordinator: NSObject, DataScannerViewControllerDelegate {
            private let onCode: (String) -> Void
            private let onError: () -> Void
            private(set) var isFinished = false

            init(onCode: @escaping (String) -> Void, onError: @escaping () -> Void) {
                self.onCode = onCode
                self.onError = onError
            }

            func dataScanner(
                _ dataScanner: DataScannerViewController,
                didAdd addedItems: [RecognizedItem],
                allItems _: [RecognizedItem]
            ) {
                guard !isFinished else { return }
                for case let .barcode(code) in addedItems {
                    guard let text = code.payloadStringValue, !text.isEmpty else { continue }
                    isFinished = true
                    dataScanner.stopScanning()
                    onCode(text)
                    return
                }
            }

            func dataScanner(
                _: DataScannerViewController,
                becameUnavailableWithError _: DataScannerViewController.ScanningUnavailable
            ) {
                fail()
            }

            /// After the running view update: the callback changes the state
            /// the sheet is drawn from.
            func fail() {
                guard !isFinished else { return }
                isFinished = true
                Task { onError() }
            }
        }
    }
#endif

#Preview("ServerLinkIntake") {
    ServerLinkIntake { _ in }
        .padding()
}
