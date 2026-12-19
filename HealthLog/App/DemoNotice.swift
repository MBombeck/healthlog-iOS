import SwiftUI
#if canImport(UIKit)
    import UIKit
#endif

/// **"Not available in the demo."**
///
/// Some actions need a real server or a third party: connecting an
/// integration, a sign-in at a provider, a test message, a Wallet pass, the
/// push relay, switching the server, the server's own web pages. In the
/// demonstration they would end in a browser error or a silent nothing,
/// which reads as a bug. Each such action asks ``intercept()`` first; in the
/// demo it shows one short alert and the action stops.
///
/// Two central doors cover most of it: the shell's `openURL` (every `Link`
/// and `openURL` into the server's web pages, ``blocks(_:)``) and the stores'
/// own entry points. The alert is presented on the top-most controller, so it
/// shows above sheets as well.
@MainActor
enum DemoNotice {
    static let alertIdentifier = "demo.unavailable"

    /// `true` when the demo is on: the notice is shown and the caller stops.
    @discardableResult
    static func intercept() -> Bool {
        guard DemoMode.isActive else { return false }
        present()
        return true
    }

    /// Whether `url` is one of the server's own pages while the demo runs.
    /// Pages elsewhere (sources, the privacy policy, system settings) open
    /// as always.
    static func blocks(_ url: URL) -> Bool {
        guard DemoMode.isActive, DemoMode.isDemoAddress(url) else { return false }
        present()
        return true
    }

    /// The shell's `openURL`: the server's pages stop at the notice.
    static var openURLAction: OpenURLAction {
        OpenURLAction { url in
            blocks(url) ? .handled : .systemAction
        }
    }

    private static func present() {
        #if canImport(UIKit)
            let alert = UIAlertController(
                title: String(localized: "demo.unavailable.title"),
                message: String(localized: "demo.unavailable.message"),
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .default))
            alert.view.accessibilityIdentifier = alertIdentifier
            topController()?.present(alert, animated: true)
        #endif
    }

    #if canImport(UIKit)
        private static func topController() -> UIViewController? {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            let window = scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? scenes.first?.windows.first
            var top = window?.rootViewController
            while let presented = top?.presentedViewController, !presented.isBeingDismissed {
                top = presented
            }
            return top
        }
    #endif
}
