#if DEBUG
    import Foundation

    /// **The relay question, photographed.** Under `-uitest-relay-offer` the
    /// hermetic account's `/api/auth/me` carries a server 1.49 `push` block
    /// that offers the relay (Live Activity start and update included) and
    /// `/api/version` names `push.live-activity-relay`, so the shell asks its
    /// one question. Invented key and instance. `nil` for every other route,
    /// and without the argument nothing changes: the plain hermetic boot
    /// reports no `push` block and is never asked.
    enum RelayOfferFixtures {
        static let argument = "-uitest-relay-offer"

        static var isActive: Bool {
            ProcessInfo.processInfo.arguments.contains(argument)
        }

        static func response(forPath path: String) -> (status: Int, body: Data)? {
            guard isActive else { return nil }
            if path.hasPrefix("/api/auth/me/") { return nil }
            if path.hasPrefix("/api/auth/me") { return ok(meJSON) }
            if path.hasPrefix("/api/version") { return ok(versionJSON) }
            return nil
        }

        private static func ok(_ json: String) -> (Int, Data) {
            (200, Data(json.utf8))
        }

        static let versionJSON = """
        { "data": { "version": "1.49.0", "features": ["push.live-activity-relay"] }, "error": null }
        """

        static let meJSON = """
        {
          "id": "hermetic-user",
          "email": "hermetic@uitest.local",
          "username": "hermetic",
          "displayName": "Hermetic Tester",
          "createdAt": "2024-01-01T00:00:00.000Z",
          "disclaimerAcknowledgedAt": "2024-01-01T00:00:00.000Z",
          "onboardingTourCompleted": true,
          "moodReminderEnabled": false,
          "unitPreference": "metric",
          "modules": {},
          "moduleAccess": {},
          "push": {
            "relay": {
              "available": true,
              "offered": true,
              "state": "ok",
              "host": "\(HLPushRelayKeys.host)",
              "instanceId": "6f1c2a4e-1b9d-4c3e-8a7f-0d2b5e9c1a37",
              "senderKeys": [{ "publicKey": "AQIDBAUGBwgJCgsMDQ4PEBESExQVFhcYGRobHB0eHyA", "status": "current" }],
              "envelopeVersions": [1],
              "liveActivity": ["end", "start", "update"],
              "liveActivityConsentTextVersion": "2026-11-21",
              "privacyUrl": "https://healthlog.dev/privacy",
              "consentTextVersion": "2026-11-20"
            },
            "device": null
          }
        }
        """
    }
#endif
