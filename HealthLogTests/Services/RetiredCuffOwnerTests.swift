#if !SWIFT_PACKAGE
    import Foundation
    @testable import HealthLog
    import Testing

    /// The readings of the removed pairing name no account. Only the one they
    /// can be traced to is asked; anyone else sees no value of them.
    @Suite("Whose monitor readings wait on this phone (#316)")
    struct RetiredCuffOwnerTests {
        private struct Phone {
            let folder: URL
            let defaults: UserDefaults
            let keychain = InMemoryKeychain()

            init(readings: Bool = true) throws {
                folder = FileManager.default.temporaryDirectory.appending(path: "cuff-owner-\(UUID().uuidString)")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                if readings { try Data("x".utf8).write(to: folder.appending(path: RetiredCuffStore.readingsFile)) }
                defaults = try #require(UserDefaults(suiteName: "cuff-owner-\(UUID().uuidString)"))
            }

            func launch(_ store: (any KeychainStoring)? = nil) {
                RetiredCuffOwner.bindAtLaunch(directory: folder, defaults: defaults, keychain: store ?? keychain)
            }

            func signIn(_ user: String?) throws {
                if let old = keychain.getString(forKey: KeychainKey.userID) {
                    try keychain.setString(old, forKey: KeychainKey.lastSessionUserID)
                    try keychain.remove(forKey: KeychainKey.userID)
                }
                if let user { try keychain.setString(user, forKey: KeychainKey.userID) }
            }

            func standing(_ user: String) -> RetiredCuffOwner.Standing {
                RetiredCuffOwner.standing(of: user, defaults: defaults)
            }
        }

        @Test("signed in at the first launch: theirs, also after somebody else has signed in")
        func signedIn() throws {
            let phone = try Phone()
            try phone.signIn("anna")
            phone.launch()
            try phone.signIn("bernd")
            phone.launch()
            #expect(phone.standing("bernd") == .someoneElses)
            #expect(phone.standing("anna") == .own)
        }

        @Test("nobody signed in: the next account does not get them when another one was here")
        func signedOut() throws {
            let phone = try Phone()
            try phone.signIn("anna")
            try phone.signIn(nil)
            phone.launch()
            try phone.signIn("bernd")
            #expect(phone.standing("bernd") == .someoneElses)
            #expect(phone.standing("anna") == .own)
        }

        @Test("no trace of anyone, or of two: whoever signs in is asked whose they are, and may say no")
        func noTrace() throws {
            let empty = try Phone()
            empty.launch()
            #expect(empty.standing("bernd") == .unclear)
            RetiredCuffOwner.decline(by: "bernd", defaults: empty.defaults)
            #expect(empty.standing("bernd") == .declined)
            #expect(empty.standing("anna") == .unclear)
            RetiredCuffOwner.claim(by: "anna", defaults: empty.defaults)
            #expect(empty.standing("anna") == .own)
            #expect(empty.standing("bernd") == .someoneElses)

            let two = try Phone()
            try two.signIn("anna")
            try two.signIn("bernd")
            two.launch()
            #expect(two.standing("bernd") == .unclear)
        }

        @Test("a locked phone decides nothing; a sign-in before anything was written down makes nobody the owner")
        func locked() throws {
            struct Locked: KeychainStoring {
                func setString(_: String, forKey _: String) throws {}
                func getString(forKey _: String) -> String? {
                    nil
                }

                func setData(_: Data, forKey _: String) throws {}
                func getData(forKey _: String) -> Data? {
                    nil
                }

                func remove(forKey _: String) throws {}
                func removeAll() throws {}
                func readData(forKey _: String) -> KeychainRead {
                    .unavailable(-25308)
                }
            }
            let phone = try Phone()
            try phone.signIn("anna")
            phone.launch(Locked())
            #expect(phone.defaults.string(forKey: RetiredCuffOwner.boundKey) == nil)
            #expect(phone.standing("bernd") == .unclear)
            try phone.signIn("bernd")
            phone.launch()
            #expect(phone.standing("bernd") == .unclear)
        }

        @Test("another server asks anew; without readings nothing is kept")
        func serverAndFiles() throws {
            let phone = try Phone()
            try phone.signIn("anna")
            phone.launch()
            RetiredCuffOwner.forget(defaults: phone.defaults)
            #expect(phone.standing("anna-on-b") == .unclear)
            RetiredCuffStore.removeFiles(in: phone.folder)
            phone.launch()
            #expect(phone.defaults.string(forKey: RetiredCuffOwner.boundKey) == nil)
            RetiredCuffOwner.forget(defaults: phone.defaults)
            #expect(phone.defaults.string(forKey: RetiredCuffOwner.boundKey) == nil)
        }

        @Test("the id itself is not written down")
        func noPlainID() throws {
            let phone = try Phone()
            try phone.signIn("anna")
            phone.launch()
            #expect(phone.defaults.string(forKey: RetiredCuffOwner.boundKey)?.contains("anna") == false)
        }

        @Test("after a no the readings are somebody else's, now and at the next look, until the sign-out")
        @MainActor
        func declined() throws {
            let phone = try Phone()
            phone.launch()
            let store = RetiredCuffQuestionStore()
            #expect(store.asks(phone.standing("bernd")))
            store.askWhose(owner: "bernd")
            store.decline(defaults: phone.defaults)
            #expect(store.isForAnotherAccount && !store.asksWhose, "deleting this account leaves the files")
            #expect(phone.standing("bernd") == .declined)

            let next = RetiredCuffQuestionStore()
            #expect(!next.asks(phone.standing("bernd")))
            #expect(next.isForAnotherAccount)
        }

        @Test("the question about the monitor holds no value, and a sign-out ends it")
        @MainActor
        func question() {
            let store = RetiredCuffQuestionStore()
            let reading = RetiredCuffReading(id: UUID(), systolic: 120, diastolic: 80, pulse: nil, recordedAt: .now)
            store.ask(about: [reading], owner: "anna")
            store.askWhose(owner: "bernd")
            #expect(store.readings.isEmpty && store.asksWhose && store.owner == "bernd")
            store.leaveToAnotherAccount()
            #expect(store.isForAnotherAccount && !store.asksWhose && store.owner == nil)
            store.clearOnLogout()
            #expect(!store.isForAnotherAccount && !store.asksWhose)
        }
    }
#endif
