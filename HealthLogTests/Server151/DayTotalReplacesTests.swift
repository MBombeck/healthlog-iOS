#if canImport(HealthKit)
    import Foundation
    @testable import HealthLog
    import Testing

    /// A phone that knows only part of a day must not lower the day; the phone
    /// that sent the total may (server 1.51.0, contract "leere-tagessumme").
    @Suite("Day totals: only the phone that sent a total lowers it", .serialized, .isolatedSkipRegister)
    struct DayTotalReplacesTests {
        private static let today = DayTotalPhone.today
        private static let yesterday = DayTotalPhone.yesterday

        @Test("a new phone with half a day lowers nothing, the rest of its page lands", arguments: DayTotalRoute.allCases)
        func newPhoneHalfDay(route: DayTotalRoute) async throws {
            let server = DayTotalServer()
            try await DayTotalPhone(route, server: server).sweep([Self.yesterday: 9000])

            let fresh = try DayTotalPhone(route, server: server)
            await fresh.sweep([Self.yesterday: 300, Self.today: 40])
            #expect(server.total(Self.yesterday) == 9000)
            #expect(server.total(Self.today) == 40)
            #expect(server.received(Self.yesterday).last == "300 replaces null")

            // Settled: the same total is not offered again, nobody is told, and
            // it does not count as sent.
            await fresh.sweep([Self.yesterday: 300, Self.today: 50])
            #expect(server.received(Self.yesterday).count == 2)
            #expect(server.total(Self.today) == 50, "the sweep went on")
            #expect(await HealthKitSkippedRowRegister.current.rows(ownerID: "account-a").isEmpty)
            await fresh.sweep([Self.yesterday: 200, Self.today: 50])
            #expect(server.received(Self.yesterday).last == "200 replaces null")
            #expect(server.total(Self.yesterday) == 9000)
        }

        @Test("the phone that sent the total lowers it after a deletion, again and again", arguments: DayTotalRoute.allCases)
        func samePhoneLowers(route: DayTotalRoute) async throws {
            let server = DayTotalServer()
            let phone = try DayTotalPhone(route, server: server)
            await phone.sweep([Self.yesterday: 9000, Self.today: 10])
            await phone.sweep([Self.yesterday: 700, Self.today: 10])
            #expect(server.total(Self.yesterday) == 700)
            await phone.sweep([Self.yesterday: 500, Self.today: 10])
            #expect(server.total(Self.yesterday) == 500)
            #expect(server.received(Self.yesterday).suffix(2) == ["700 replaces 9000", "500 replaces 700"])
        }

        @Test("an emptied day goes out as 0 with the total it replaces", arguments: DayTotalRoute.allCases)
        func emptiedDay(route: DayTotalRoute) async throws {
            let server = DayTotalServer()
            let phone = try DayTotalPhone(route, server: server)
            await phone.sweep([Self.yesterday: 9000, Self.today: 10])
            await phone.sweep([Self.today: 10])
            #expect(server.total(Self.yesterday) == 0)
            #expect(server.received(Self.yesterday).last == "0 replaces 9000")
            await phone.sweep([Self.today: 10])
            #expect(server.received(Self.yesterday).count == 2, "once")
        }

        @Test("a lost answer: both totals are named, and the phone may lower from either", arguments: DayTotalRoute.allCases)
        func lostAnswer(route: DayTotalRoute) async throws {
            let server = DayTotalServer()
            let phone = try DayTotalPhone(route, server: server)
            await phone.sweep([Self.yesterday: 9000, Self.today: 10])
            server.set { $0.losesAnswer = true }
            await phone.sweep([Self.yesterday: 700, Self.today: 10])
            #expect(server.total(Self.yesterday) == 700, "stored, but the phone does not know")
            server.set { $0.losesAnswer = false }
            await phone.sweep([Self.yesterday: 500, Self.today: 10])
            #expect(server.received(Self.yesterday).last == "500 replaces [9000.0, 700.0]")
            #expect(server.total(Self.yesterday) == 500)
            await phone.sweep([Self.yesterday: 400, Self.today: 10])
            #expect(server.received(Self.yesterday).last == "400 replaces 500", "an answer leaves one")
        }

        @Test("the very first total without an answer is this phone's own as well", arguments: DayTotalRoute.allCases)
        func firstAnswerLost(route: DayTotalRoute) async throws {
            let server = DayTotalServer()
            let phone = try DayTotalPhone(route, server: server)
            server.set { $0.losesAnswer = true }
            await phone.sweep([Self.yesterday: 9000, Self.today: 10])
            server.set { $0.losesAnswer = false }
            await phone.sweep([Self.today: 10])
            #expect(server.received(Self.yesterday).last == "0 replaces 9000")
            #expect(server.total(Self.yesterday) == 0, "and an emptied day goes out for it")
        }

        @Test("a total is written down before it is sent, so a crash on the way loses nothing", arguments: DayTotalRoute.allCases)
        func crashOnTheWay(route: DayTotalRoute) async throws {
            let server = DayTotalServer()
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("day-totals-\(UUID().uuidString)")
            let crashed = FileManager.default.temporaryDirectory.appendingPathComponent("day-totals-\(UUID().uuidString)")
            // What is on disk at the moment the request leaves.
            server.set { $0.onTheWay = { try? FileManager.default.copyItem(at: folder, to: crashed) } }
            try await DayTotalPhone(route, server: server, ledger: .onDevice(directory: folder)).sweep([Self.yesterday: 9000])
            server.set { $0.onTheWay = nil }
            try await DayTotalPhone(route, server: server, ledger: .onDevice(directory: crashed)).sweep([Self.yesterday: 700])
            #expect(server.received(Self.yesterday).last == "700 replaces 9000")
            #expect(server.total(Self.yesterday) == 700)
        }

        @Test("a refused total is never named", arguments: DayTotalRoute.allCases)
        func refusedIsNotNamed(route: DayTotalRoute) async throws {
            let server = DayTotalServer()
            try await DayTotalPhone(route, server: server).sweep([Self.yesterday: 9000])
            let fresh = try DayTotalPhone(route, server: server)
            await fresh.sweep([Self.yesterday: 300, Self.today: 40])
            // Another phone's total happens to be the refused one.
            server.set { $0.stored["account-a|" + DayTotalPhone.yesterday]?.total = 300 }
            await fresh.sweep([Self.yesterday: 200, Self.today: 40])
            #expect(server.received(Self.yesterday).last == "200 replaces null")
            #expect(server.total(Self.yesterday) == 300)
        }

        @Test("a ledger that travelled to another phone is thrown away", arguments: DayTotalRoute.allCases)
        func copiedLedger(route: DayTotalRoute) async throws {
            let server = DayTotalServer()
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("day-totals-\(UUID().uuidString)")
            try await DayTotalPhone(route, server: server, ledger: .onDevice("phone-a", directory: folder)).sweep([Self.yesterday: 9000])

            // The same files, another device.
            let restored = try DayTotalPhone(route, server: server, ledger: .onDevice("phone-b", directory: folder))
            await restored.sweep([Self.yesterday: 300, Self.today: 10])
            #expect(server.received(Self.yesterday).last == "300 replaces null")
            #expect(server.total(Self.yesterday) == 9000)
        }

        @Test("a phone started again still knows what it sent", arguments: DayTotalRoute.allCases)
        func restart(route: DayTotalRoute) async throws {
            let server = DayTotalServer()
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("day-totals-\(UUID().uuidString)")
            // A fraction no decimal ends: it has to come back to the last bit.
            let total = 9000 + 2.0 / 3
            try await DayTotalPhone(route, server: server, ledger: .onDevice(directory: folder)).sweep([Self.yesterday: total])
            try await DayTotalPhone(route, server: server, ledger: .onDevice(directory: folder)).sweep([Self.yesterday: 700.25])
            #expect(server.total(Self.yesterday) == 700.25)
        }

        @Test("two accounts on one phone do not share what was sent", arguments: DayTotalRoute.allCases)
        func twoAccounts(route: DayTotalRoute) async throws {
            let server = DayTotalServer()
            let ledger = DayTotalLedger.onDevice()
            let first = try DayTotalPhone(route, server: server, account: "account-a", ledger: ledger)
            await first.sweep([Self.yesterday: 9000])
            // The other account's day was counted whole by another phone.
            try await DayTotalPhone(route, server: server, account: "account-b").sweep([Self.yesterday: 9000])
            try await DayTotalPhone(route, server: server, account: "account-b", ledger: ledger).sweep([Self.yesterday: 300])
            #expect(server.total(Self.yesterday, account: "account-b") == 9000)
            await first.sweep([Self.yesterday: 700])
            #expect(server.total(Self.yesterday) == 700)

            // Signed out: the leaving account's totals go, the other's stay.
            ledger.forget(ownerID: "account-a")
            await first.sweep([Self.yesterday: 600])
            #expect(server.total(Self.yesterday) == 700)
        }

        @Test(
            "an older server gets no field and works as before; once it knows the rule, the totals are there",
            arguments: DayTotalRoute.allCases
        )
        func serverWithoutTheKey(route: DayTotalRoute) async throws {
            let server = DayTotalServer()
            server.set { $0.knowsReplaces = false }
            let phone = try DayTotalPhone(route, server: server, keys: [])
            await phone.sweep([Self.yesterday: 9000, Self.today: 10])
            await phone.sweep([Self.yesterday: 800, Self.today: 10])
            #expect(server.total(Self.yesterday) == 800)
            #expect(server.received(Self.yesterday) == ["9000 replaces absent", "800 replaces absent"])
            #expect(server.computedAt(Self.yesterday) == [nil, nil])

            server.set { $0.knowsReplaces = true }
            phone.serverLists(DayTotalRoute.everyKey)
            await phone.sweep([Self.yesterday: 700, Self.today: 10])
            #expect(server.received(Self.yesterday).last == "700 replaces 800")
            #expect(server.total(Self.yesterday) == 700)
        }

        @Test("two phones side by side: each lowers its own total only", arguments: DayTotalRoute.allCases)
        func twoPhones(route: DayTotalRoute) async throws {
            let server = DayTotalServer()
            let first = try DayTotalPhone(route, server: server)
            let second = try DayTotalPhone(route, server: server)
            await first.sweep([Self.yesterday: 9000, Self.today: 10])
            second.clockBox.now = first.clockBox.now
            await second.sweep([Self.yesterday: 9500, Self.today: 10])
            first.clockBox.now = second.clockBox.now
            await first.sweep([Self.yesterday: 8000, Self.today: 10])
            #expect(server.total(Self.yesterday) == 9500, "8000 replaces 9000, and 9500 stands there")
            second.clockBox.now = first.clockBox.now
            await second.sweep([Self.yesterday: 8500, Self.today: 10])
            #expect(server.total(Self.yesterday) == 8500)
        }

        @Test("computedAt is taken before the read; an older sum is settled without a trace", arguments: DayTotalRoute.allCases)
        func computedAt(route: DayTotalRoute) async throws {
            let server = DayTotalServer()
            let late = try DayTotalPhone(route, server: server)
            let clock = late.clockBox
            // The read and the way to the server take ten minutes.
            late.whileReading { clock.now.addTimeInterval(600) }
            await late.sweep([Self.yesterday: 9000])
            #expect(server.computedAt(Self.yesterday) == ["2026-12-24T12:01:00Z"])

            let early = try DayTotalPhone(route, server: server)
            early.clockBox.now = DayTotalPhone.noon.addingTimeInterval(-3600)
            await early.sweep([Self.yesterday: 9900])
            #expect(server.total(Self.yesterday) == 9000, "summed an hour before")
            #expect(early.ledger.sums(route == .steps ? .measurements : .nutrients, ownerID: "account-a").isEmpty)
            #expect(await HealthKitSkippedRowRegister.current.rows(ownerID: "account-a").isEmpty)
        }

        @Test("a data reset forgets one route and keeps the other")
        func dataReset() async throws {
            let server = DayTotalServer()
            let phone = try DayTotalPhone(.nutrients, server: server)
            phone.ledger.remember(
                [.init(series: "s", day: Self.today, amount: 1, unit: "u")],
                family: .measurements, ownerID: "account-a", now: DayTotalPhone.noon
            )
            await phone.sweep([Self.yesterday: 1500])
            HealthDataResetResync.arm(ownerID: "account-a", defaults: phone.defaults)
            await phone.sweep([Self.yesterday: 700])
            #expect(server.received(Self.yesterday).last == "700 replaces null")
            #expect(!phone.ledger.sums(.measurements, ownerID: "account-a").isEmpty)
        }
    }

    /// The ledger itself, and the installation that comes from an older build.
    @Suite("Day totals: what this device sent stays on this device", .serialized)
    struct DayTotalLedgerTests {
        private static let sum = DayTotalLedger.Total(series: "water", day: DayTotalPhone.today, amount: 1500, unit: "ml")

        private static func folder() -> URL {
            FileManager.default.temporaryDirectory.appendingPathComponent("day-totals-\(UUID().uuidString)")
        }

        private static func remember(_ ledger: DayTotalLedger, _ sums: [DayTotalLedger.Total] = [sum]) {
            ledger.remember(sums, family: .nutrients, ownerID: "a", now: DayTotalPhone.noon)
        }

        @Test("the files lie outside every backup")
        func outsideBackups() throws {
            let folder = Self.folder()
            Self.remember(.onDevice(directory: folder))
            let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isExcludedFromBackupKey])
            #expect(files.count == 1)
            for item in files + [folder] {
                #expect(try item.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
            }
            #expect(!files[0].lastPathComponent.contains("account"), "no account name on disk")
        }

        @Test("before the first unlock nothing is known and nothing is written over")
        func sealedKeychain() {
            let folder = Self.folder()
            Self.remember(.onDevice(directory: folder))
            let sealed = DayTotalLedger.onDevice(nil, directory: folder)
            #expect(sealed.replaces(.nutrients, series: "water", day: DayTotalPhone.today, unit: "ml", ownerID: "a") == .unknown)
            Self.remember(sealed, [.init(series: "water", day: DayTotalPhone.today, amount: 1, unit: "ml")])
            let open = DayTotalLedger.onDevice(directory: folder)
            #expect(open.replaces(.nutrients, series: "water", day: DayTotalPhone.today, unit: "ml", ownerID: "a") == .known([1500]))
        }

        @Test("at most four are named: the answered one always, of the others the newest")
        func atMostFour() {
            let ledger = DayTotalLedger.onDevice()
            let named = { ledger.replaces(.nutrients, series: "water", day: DayTotalPhone.today, unit: "ml", ownerID: "a") }
            let open = { (amounts: [Double]) in
                for amount in amounts {
                    ledger.open(
                        [.init(series: "water", day: DayTotalPhone.today, amount: amount, unit: "ml")],
                        family: .nutrients, ownerID: "a", now: DayTotalPhone.noon
                    )
                }
            }
            open([1, 2, 3, 4, 5])
            #expect(named() == .known([2, 3, 4, 5]))
            Self.remember(ledger)
            #expect(named() == .known([1500]))
            open([1, 2, 3, 4, 2, 1500])
            #expect(named() == .known([1500, 3, 4, 2]), "sent again is newest, and none stands twice")
        }

        @Test("a total in another unit is no total to compare")
        func otherUnit() {
            let ledger = DayTotalLedger.onDevice()
            Self.remember(ledger)
            #expect(ledger.replaces(.nutrients, series: "water", day: DayTotalPhone.today, unit: "l", ownerID: "a") == .unknown)
            #expect(ledger.replaces(.nutrients, series: "water", day: DayTotalPhone.today, unit: "ml", ownerID: "b") == .unknown)
            #expect(ledger.replaces(.nutrients, series: "water", day: DayTotalPhone.today, unit: "ml", ownerID: nil) == .unknown)
        }

        @Test("days no sweep reaches fall out; every account goes with the server")
        func pruneAndForgetAll() {
            let folder = Self.folder()
            let ledger = DayTotalLedger.onDevice(directory: folder)
            Self.remember(ledger, [Self.sum, .init(series: "water", day: "2026-11-01", amount: 5, unit: "ml")])
            #expect(ledger.sums(.nutrients, ownerID: "a").keys.sorted() == ["water|" + DayTotalPhone.today])
            ledger.forgetAll()
            #expect(ledger.sums(.nutrients, ownerID: "a").isEmpty)
            #expect(!FileManager.default.fileExists(atPath: folder.path))
        }

        @Test("the marker is the one the anchors are bound to")
        func marker() throws {
            let keychain = InMemoryKeychain()
            #expect(DayTotalLedger.deviceMark(keychain: keychain) == nil)
            let defaults = try #require(UserDefaults(suiteName: "day-total-marker-\(UUID().uuidString)"))
            HealthKitAnchorDeviceBinding.reconcile(defaults: defaults, keychain: keychain, makeMarker: { "phone-a" })
            #expect(DayTotalLedger.deviceMark(keychain: keychain) == "phone-a")
        }

        /// Everything 1.7.3 or 1.8.0 can have left behind on iPhone A for its
        /// full day of 9000, whether a backup takes it or not.
        private struct PhoneA {
            let defaults: UserDefaults
            let cache: HealthKitDailyStatsCache
            let ledgerFolder: URL
            let server = DayTotalServer()

            init(_ route: DayTotalRoute, build: String) async throws {
                defaults = try #require(UserDefaults(suiteName: "day-total-phone-a-\(UUID().uuidString)"))
                cache = try HealthKitDailyStatsCache(modelContainer: HealthKitDailyStatsCache.makeInMemory())
                ledgerFolder = DayTotalLedgerTests.folder()
                HealthKitAnchorDeviceBinding.reconcile(defaults: defaults, keychain: InMemoryKeychain(), makeMarker: { "phone-a" })
                let phone = try DayTotalPhone(
                    route, server: server, ledger: .onDevice("phone-a", directory: ledgerFolder), cache: cache, defaults: defaults
                )
                await phone.sweep([DayTotalPhone.yesterday: 9000, DayTotalPhone.today: 5000])
                if build == "1.7.3" {
                    // That build had no ledger; it kept the days in the defaults.
                    try FileManager.default.removeItem(at: ledgerFolder)
                    let token = HealthKitBackfillWindowStore.partitionToken(for: "account-a")
                    defaults.set(
                        ["water|" + DayTotalPhone.yesterday, "water|" + DayTotalPhone.today],
                        forKey: NutrientDayTotals.oldListPrefix + token
                    )
                }
            }
        }

        /// iPhone B is set up from iPhone A. The settings always travel; `files`
        /// lets the files outside the backup travel too, as a transfer from phone
        /// to phone might. After B's first launch, by whichever build, nothing in
        /// the settings points to A any more.
        @Test(
            "a backup of iPhone A on iPhone B with half an Apple Health lowers nothing",
            arguments: DayTotalRoute.allCases,
            ["1.7.3 backup only", "1.7.3 with files", "1.8.0 backup only", "1.8.0 with files"]
        )
        func restoredOnAnotherPhone(route: DayTotalRoute, source: String) async throws {
            let phoneA = try await PhoneA(route, build: String(source.prefix(5)))
            let server = phoneA.server
            let withFiles = source.hasSuffix("files")

            // Launching B binds the settings to its own keychain, in every build
            // since 1.7.
            let keychainB = InMemoryKeychain()
            HealthKitAnchorDeviceBinding.reconcile(defaults: phoneA.defaults, keychain: keychainB, makeMarker: { "phone-b" })
            #expect(phoneA.defaults.string(forKey: HealthKitAnchorDeviceBinding.defaultsKey) == "phone-b")

            let phoneB = try DayTotalPhone(
                route,
                server: server,
                ledger: DayTotalLedger(
                    directory: withFiles ? phoneA.ledgerFolder : Self.folder(),
                    deviceMark: { DayTotalLedger.deviceMark(keychain: keychainB) }
                ),
                cache: withFiles ? phoneA.cache : nil,
                defaults: phoneA.defaults
            )
            phoneB.clockBox.now = DayTotalPhone.noon.addingTimeInterval(3600)

            // Yesterday not there yet, then half of it, then half of today.
            await phoneB.sweep([DayTotalPhone.today: 40])
            await phoneB.sweep([DayTotalPhone.yesterday: 300, DayTotalPhone.today: 40])
            await phoneB.sweep([DayTotalPhone.yesterday: 250, DayTotalPhone.today: 45])
            #expect(server.total(DayTotalPhone.yesterday) == 9000)
            #expect(server.total(DayTotalPhone.today) == 5000)
            let claims = (server.received(DayTotalPhone.yesterday) + server.received(DayTotalPhone.today)).filter { !$0.hasSuffix("null") }
            #expect(claims.isEmpty, "B names no total as its own")

            // Once Apple Health is full, B sends more, and that total is B's.
            await phoneB.sweep([DayTotalPhone.yesterday: 9100, DayTotalPhone.today: 5100])
            await phoneB.sweep([DayTotalPhone.yesterday: 9050, DayTotalPhone.today: 5100])
            #expect(server.total(DayTotalPhone.yesterday) == 9050)
        }

        /// The price: right after the update even the phone itself cannot prove
        /// an older total. A deletion then stays unsent; a total sent since counts.
        @Test("update on the same phone: nothing is taken over from the older build", arguments: DayTotalRoute.allCases)
        func updateInPlace(route: DayTotalRoute) async throws {
            let phoneA = try await PhoneA(route, build: "1.7.3")
            let server = phoneA.server
            let phone = try DayTotalPhone(
                route, server: server, ledger: .onDevice("phone-a"), cache: phoneA.cache, defaults: phoneA.defaults
            )
            phone.clockBox.now = DayTotalPhone.noon.addingTimeInterval(3600)
            await phone.sweep([DayTotalPhone.yesterday: 700, DayTotalPhone.today: 6000])
            #expect(server.total(DayTotalPhone.yesterday) == 9000)
            await phone.sweep([DayTotalPhone.yesterday: 700, DayTotalPhone.today: 4000])
            #expect(server.total(DayTotalPhone.today) == 4000)
        }

        /// The review of 24.12.: 30.000 wrong steps of two weeks ago, deleted
        /// after the update, were refused for good.
        @Test("a day the update found unchanged is confirmed once, and a deletion after that lowers it")
        func confirmedAfterTheUpdate() async throws {
            let phoneA = try await PhoneA(.steps, build: "1.7.3")
            let server = phoneA.server
            let ledger = DayTotalLedger.onDevice("phone-a")
            let phone = try DayTotalPhone(.steps, server: server, ledger: ledger, cache: phoneA.cache, defaults: phoneA.defaults)
            phone.clockBox.now = DayTotalPhone.noon.addingTimeInterval(3600)
            let before = server.received(DayTotalPhone.yesterday).count
            #expect(ledger.needsConfirming(.measurements, ownerID: "account-a"))

            await phone.sweep([DayTotalPhone.yesterday: 9000, DayTotalPhone.today: 5000])
            #expect(server.received(DayTotalPhone.yesterday).dropFirst(before) == ["9000 replaces null"])
            await phone.sweep([DayTotalPhone.yesterday: 9000, DayTotalPhone.today: 5000])
            #expect(server.received(DayTotalPhone.yesterday).count == before + 1, "once")

            await phone.sweep([DayTotalPhone.yesterday: 700, DayTotalPhone.today: 5000])
            #expect(server.total(DayTotalPhone.yesterday) == 700)
            #expect(server.received(DayTotalPhone.yesterday).last == "700 replaces 9000")
        }

        @Test("confirming never makes another phone's total this phone's own, and waits for a server that knows the rule")
        func confirmingProvesNothingForeign() async throws {
            let phoneA = try await PhoneA(.steps, build: "1.7.3")
            let server = phoneA.server
            let ledger = DayTotalLedger.onDevice("phone-b")
            let phoneB = try DayTotalPhone(
                .steps, server: server, ledger: ledger, keys: [], defaults: phoneA.defaults
            )
            phoneB.clockBox.now = DayTotalPhone.noon.addingTimeInterval(3600)
            // 1.50 takes the last word: nothing is confirmed there.
            server.set { $0.knowsReplaces = false }
            await phoneB.sweep([DayTotalPhone.today: 5000])
            #expect(ledger.needsConfirming(.measurements, ownerID: "account-a"))

            server.set { $0.knowsReplaces = true }
            phoneB.serverLists(DayTotalRoute.everyKey)
            await phoneB.sweep([DayTotalPhone.yesterday: 300, DayTotalPhone.today: 5000])
            #expect(!ledger.needsConfirming(.measurements, ownerID: "account-a"))
            #expect(ledger.sums(.measurements, ownerID: "account-a").keys.allSatisfy { !$0.hasSuffix(DayTotalPhone.yesterday) })
            await phoneB.sweep([DayTotalPhone.yesterday: 200, DayTotalPhone.today: 5000])
            #expect(server.total(DayTotalPhone.yesterday) == 9000)
        }

        @Test("a lost answer or a sealed ledger leaves the confirming due")
        func confirmingStaysDue() async throws {
            let phoneA = try await PhoneA(.steps, build: "1.7.3")
            let ledger = DayTotalLedger.onDevice("phone-a")
            let phone = try DayTotalPhone(.steps, server: phoneA.server, ledger: ledger, cache: phoneA.cache, defaults: phoneA.defaults)
            phone.clockBox.now = DayTotalPhone.noon.addingTimeInterval(3600)
            phoneA.server.set { $0.losesAnswer = true }
            await phone.sweep([DayTotalPhone.yesterday: 9000, DayTotalPhone.today: 5000])
            #expect(ledger.needsConfirming(.measurements, ownerID: "account-a"))
            #expect(!DayTotalLedger.onDevice(nil).needsConfirming(.measurements, ownerID: "account-a"), "sealed: asked again later")
        }

        @Test("the old list of nutrient days empties no day, on an old server either", arguments: [true, false])
        func oldNutrientList(knowsReplaces: Bool) async throws {
            let phoneA = try await PhoneA(.nutrients, build: "1.7.3")
            let server = phoneA.server
            server.set { $0.knowsReplaces = knowsReplaces }
            let phone = try DayTotalPhone(
                .nutrients, server: server, keys: knowsReplaces ? DayTotalRoute.everyKey : [], defaults: phoneA.defaults
            )
            phone.clockBox.now = DayTotalPhone.noon.addingTimeInterval(3600)
            await phone.sweep([DayTotalPhone.today: 6000])
            #expect(server.total(DayTotalPhone.yesterday) == 9000)
            #expect(server.received(DayTotalPhone.yesterday).count == 1, "only what iPhone A sent")
            #expect(phoneA.defaults.dictionaryRepresentation().keys.allSatisfy { !$0.hasPrefix(NutrientDayTotals.oldListPrefix) })
        }
    }
#endif
