import Foundation
@testable import HealthLog
import Testing

/// **#196 (server 1.50): one relay Activity per dose, named by its start id.**
///
/// The relay writes the start id into the attributes (`s`), the device sends
/// it back as `startId`, and `push.device.liveActivityStarts` names the dose
/// of every start. The update path is the main case: a server without the
/// features key, an Activity of an older relay without `s`, and a label file
/// written by 1.7.0 (323) keep the rule of 1.49.
@Suite("Live Activity: relay start id (#196)")
struct RelayDoseStartIdTests {
    typealias Binding = RelayDoseStartBinding.Binding
    typealias Start = RelayCapability.Device.LiveActivityStart

    /// 24.11.2026 08:00Z, two doses of the same minute.
    let slot = Date(timeIntervalSince1970: 1_795_507_200)
    let idA = "las-AAAAAAAAAAAAAAAAAAAAAA"
    let idB = "las-BBBBBBBBBBBBBBBBBBBBBB"

    var starts: [Start] {
        [
            Start(startId: idA, medicationId: "lisinopril", slotInstant: slot),
            Start(startId: idB, medicationId: "metformin", slotInstant: slot)
        ]
    }

    var pending: HealthLogDoseContentState {
        HealthLogDoseContentState(status: .pending, countdownTarget: Int64(slot.timeIntervalSince1970))
    }

    func temporaryURL(_ name: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString).json")
    }

    // MARK: Attributes

    #if canImport(ActivityKit)
        @Test("{v} of an older relay still decodes, s is read when present, unknown keys are ignored")
        func attributesDecode() throws {
            let old = try JSONDecoder().decode(HealthLogDoseAttributes.self, from: Data(#"{"v":1}"#.utf8))
            #expect(old.v == 1)
            #expect(old.s == nil)
            let named = try JSONDecoder().decode(
                HealthLogDoseAttributes.self,
                from: Data(#"{"v":1,"s":"\#(idA)","later":true}"#.utf8)
            )
            #expect(named.s == idA)
            let encoded = try JSONEncoder().encode(HealthLogDoseAttributes())
            #expect(String(data: encoded, encoding: .utf8) == #"{"v":1}"#, "without s the attributes stay {v}")
        }
    #endif

    @Test("a start id is opaque ASCII up to 64 characters and compared byte for byte")
    func startIdShape() {
        #expect(RelayStartId.valid(idA) == idA)
        #expect(RelayStartId.valid(String(repeating: "x", count: 64)) != nil)
        #expect(RelayStartId.valid(String(repeating: "x", count: 65)) == nil)
        #expect(RelayStartId.valid("") == nil)
        #expect(RelayStartId.valid(nil) == nil)
        #expect(RelayStartId.valid("las-ä") == nil)
        #expect(RelayStartId.valid("las a") == nil)
        #expect(RelayStartId.same(idA, idA))
        #expect(!RelayStartId.same("las-a", "las-A"))
        #expect(!RelayStartId.same(idA, nil))
    }

    // MARK: liveActivityStarts

    @Test("liveActivityStarts is read from /me; bad entries are left out, a missing list says nothing")
    func parsesStartsFromMe() throws {
        let me: [String: Any] = ["push": ["device": [
            "relayState": "bound",
            "liveActivityStarted": ["medicationId": "metformin", "slotInstant": "2026-11-24T08:00:00.000Z", "startId": idB],
            "liveActivityStarts": [
                [
                    "startId": idA,
                    "medicationId": "lisinopril",
                    "slotInstant": "2026-11-24T08:00:00.000Z",
                    "startedAt": "2026-11-24T06:00:04.000Z"
                ],
                ["startId": idB, "medicationId": "metformin", "slotInstant": "2026-11-24T08:00:00.000Z"],
                ["startId": "", "medicationId": "x", "slotInstant": "2026-11-24T08:00:00.000Z"],
                ["startId": "las-C", "slotInstant": "2026-11-24T08:00:00.000Z"],
                ["startId": "las-D", "medicationId": "x", "slotInstant": "later"],
                "las-E"
            ]
        ]]]
        let device = try #require(RelayCapability.parse(me: me).device)
        let list = try #require(device.liveActivityStarts)
        #expect(list.map(\.startId) == [idA, idB])
        #expect(list.map(\.slotInstant) == [slot, slot])
        #expect(list.first?.startedAt == slot.addingTimeInterval(-2 * 3600 + 4))
        #expect(device.liveActivityStarted?.medicationId == "metformin", "liveActivityStarted stays an object")

        let older = RelayCapability.parse(me: ["push": ["device": ["relayState": "bound"]]])
        #expect(older.device?.liveActivityStarts == nil, "server 1.49: no list, nothing said")
        let empty = RelayCapability.parse(me: ["push": ["device": ["liveActivityStarts": [Any]()]]])
        #expect(empty.device?.liveActivityStarts == [], "an empty list: no start open")
    }

    @Test("the POST /api/devices answer carries the same list")
    func parsesStartsFromRegistrationAnswer() throws {
        let json = #"{"id":"d1","push":{"relayState":"bound","liveActivityStarts":[{"startId":"\#(idA)","medicationId":"lisinopril","slotInstant":"2026-11-24T08:00:00.000Z"}]}}"#
        let answer = try JSONDecoder().decode(DeviceRegistrationAnswer.self, from: Data(json.utf8))
        #expect(answer.device?.liveActivityStarts == [Start(startId: idA, medicationId: "lisinopril", slotInstant: slot)])
    }

    // MARK: Binding

    @Test("old server or Activity without s: the countdown rule of 1.49")
    func legacyWithoutStartId() {
        // A server without `push.live-activity-start-id`: even an `s` is not used.
        let closed = RelayDoseStartBinding.startId(attribute: idA, featureOpen: false)
        #expect(closed == nil)
        #expect(RelayDoseStartBinding.binding(startId: closed, starts: starts) == .legacy)
        // An Activity of an older relay on a 1.50 server.
        let noS = RelayDoseStartBinding.startId(attribute: nil, featureOpen: true)
        #expect(RelayDoseStartBinding.binding(startId: noS, starts: starts) == .legacy)
        // An odd value is no start id either.
        #expect(RelayDoseStartBinding.startId(attribute: "", featureOpen: true) == nil)
    }

    @Test("two doses of the same minute: each Activity is bound to the entry of its own start id")
    func twoDosesSameMinute() {
        let first = RelayDoseStartBinding.binding(startId: idA, starts: starts)
        let second = RelayDoseStartBinding.binding(startId: idB, starts: starts)
        #expect(first == .bound(.init(medicationId: "lisinopril", slotInstant: slot)))
        #expect(second == .bound(.init(medicationId: "metformin", slotInstant: slot)))
        // The countdown is the same for both; the binding does not read it.
        #expect(first != second)
    }

    @Test("an Activity whose id the list does not carry is neutral; no list yet keeps what it holds")
    func unlistedIsNeutral() {
        #expect(RelayDoseStartBinding.binding(startId: "las-gone", starts: starts) == .neutral)
        #expect(RelayDoseStartBinding.binding(startId: idA, starts: []) == .neutral, "answered: the list dropped it")
        #expect(RelayDoseStartBinding.binding(startId: idA, starts: nil) == .unchanged)
    }

    @Test("a dose named for another Activity's start id is never taken over the countdown")
    func claimedDoseBlocksLegacyMatch() {
        let claimed = RelayDoseStartBinding.claimed(by: [idA], in: starts)
        #expect(claimed == [.init(medicationId: "lisinopril", slotInstant: slot)])
        let rows = [RelayDoseActivityAudit.Dose(medicationId: "lisinopril", slot: slot, dueAt: slot)]
        let started = RelayCapability.Device.StartedDose(medicationId: "lisinopril", slotInstant: slot)
        // Without the claim the old Activity of the same countdown would take it.
        #expect(RelayDoseActivityAudit.mayAssign(started, state: pending, isOnlyActivity: false, doses: rows, held: []))
        #expect(!RelayDoseActivityAudit.mayAssign(started, state: pending, isOnlyActivity: false, doses: rows, held: claimed))
        #expect(RelayDoseStartBinding.claimed(by: [], in: starts).isEmpty)
        #expect(RelayDoseStartBinding.claimed(by: [idA], in: nil).isEmpty)
    }

    // MARK: Label and Take button

    @Test("a label named by start id fits only the Activity with that s, whatever the countdown")
    func labelByStartId() {
        let label = RelayLiveActivityLabel(
            medicationId: "lisinopril", slotInstant: slot, title: "Lisinopril", detail: "5 mg", startId: idA
        )
        // Overdue far past the slot: the countdown rule would refuse the name.
        let late = HealthLogDoseContentState(
            status: .overdue, countdownTarget: Int64(slot.addingTimeInterval(3 * 3600).timeIntervalSince1970), isOverdue: true
        )
        #expect(RelayLiveActivityLabel.shown(label, for: late, startId: idA, hideNames: false) == label)
        #expect(RelayLiveActivityLabel.shown(label, for: pending, startId: idB, hideNames: false) == nil)
        #expect(RelayLiveActivityLabel.shown(label, for: pending, startId: nil, hideNames: false) == nil)
        #expect(RelayLiveActivityLabel.shown(label, for: pending, startId: idA, hideNames: true) == nil)

        let take = RelayActivityLabels.take(label, for: late, startId: idA)
        #expect(take == RelayDoseTake(medicationId: "lisinopril", slot: slot), "the entry's medicationId and slotInstant")
        #expect(RelayActivityLabels.take(label, for: late, startId: idB) == nil)
        #expect(RelayActivityLabels.take(label.withoutName, for: late, startId: idA) != nil, "hide names keeps the button")
        var answered = pending
        answered.status = .taken
        #expect(RelayActivityLabels.take(label, for: answered, startId: idA) == nil)
    }

    @Test("a label without start id keeps the countdown rule (bound the old way)")
    func labelWithoutStartId() {
        let label = RelayLiveActivityLabel(medicationId: "lisinopril", slotInstant: slot, title: "Lisinopril", detail: nil)
        #expect(RelayActivityLabels.take(label, for: pending, startId: idA) != nil)
        let far = HealthLogDoseContentState(
            status: .pending, countdownTarget: Int64(slot.addingTimeInterval(3 * 3600).timeIntervalSince1970)
        )
        #expect(RelayActivityLabels.take(label, for: far) == nil)
    }

    @Test("update from 323: an entries file without startId decodes; two entries of one minute each take their own dose")
    func labelsFileUpdatePath() throws {
        let url = temporaryURL("labels")
        let legacy = temporaryURL("label")
        let written323 = #"{"act-1":{"medicationId":"lisinopril","slotInstant":"2026-11-24T08:00:00Z","title":"Lisinopril"}}"#
        try Data(written323.utf8).write(to: url)
        let old = try #require(RelayActivityLabels.read(url: url)?["act-1"])
        #expect(old.startId == nil)
        #expect(old.slotInstant == slot)

        RelayActivityLabels.write([
            "act-1": RelayLiveActivityLabel(medicationId: "lisinopril", slotInstant: slot, title: "Lisinopril", detail: nil, startId: idA),
            "act-2": RelayLiveActivityLabel(medicationId: "metformin", slotInstant: slot, title: "Metformin", detail: nil, startId: idB)
        ], url: url, legacyURL: legacy)
        let labels = try #require(RelayActivityLabels.read(url: url))
        #expect(labels["act-1"]?.startId == idA)
        #expect(RelayActivityLabels.take(labels["act-1"], for: pending, startId: idA)?.medicationId == "lisinopril")
        #expect(RelayActivityLabels.take(labels["act-2"], for: pending, startId: idB)?.medicationId == "metformin")
        #expect(RelayActivityLabels.activityID(medicationId: "lisinopril", slot: slot, in: labels) == "act-1")
        #expect(RelayActivityLabels.activityID(medicationId: "metformin", slot: slot, in: labels) == "act-2")
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: liveActivityTokens[]

    @Test("an entry with a start id sends startId with relayStart; without one the 1.49 entry and fingerprint")
    func tokenEntry() throws {
        let plain = RelayStartedActivityToken(token: "aa", proof: nil)
        let named = RelayStartedActivityToken(token: "aa", startId: idA, proof: nil)
        let plainJSON = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(plain)) as? [String: Any]
        )
        #expect(plainJSON["startId"] == nil)
        #expect(plainJSON["relayStart"] as? Bool == true)
        #expect(plain.fingerprintPart == "aa:-:-", "unchanged for an Activity without s")
        let namedJSON = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(named)) as? [String: Any]
        )
        #expect(namedJSON["startId"] as? String == idA)
        #expect(namedJSON["relayStart"] as? Bool == true)
        #expect(named.fingerprintPart != plain.fingerprintPart)
    }

    @Test("the features key is recorded with the relay's keys")
    func featureKeyRecorded() throws {
        let defaults = try #require(UserDefaults(suiteName: "test.startid.\(UUID().uuidString)"))
        RelayFeatures.record(["push.live-activity-relay"], defaults: defaults)
        #expect(!RelayFeatures.contains(RelayFeatures.liveActivityStartId, defaults: defaults), "old server")
        RelayFeatures.record(["push.live-activity-relay", "push.live-activity-start-id"], defaults: defaults)
        #expect(RelayFeatures.contains(RelayFeatures.liveActivityStartId, defaults: defaults))
    }
}

@MainActor
final class StartsBox {
    var list: [RelayCapability.Device.LiveActivityStart]?
    var calls = 0
}

extension PushRelayStoreTests {
    @Test("#196: the relay's Activities go with their startId; one without s goes as before")
    func relayStartedTokensWithStartId() async throws {
        let store = await turnedOnStore()
        await store.setLiveActivityUpdates(true)
        let named = Data(repeating: 0x4A, count: 32).relayHex
        let older = Data(repeating: 0x4B, count: 32).relayHex
        await store.noteRelayStartedActivityTokens([named, older], startIds: [named: "las-AAAAAAAAAAAAAAAAAAAAAA"])
        let body = fields(store)
        let json = try Self.encoded(fields: body)
        let entries = try #require(json["liveActivityTokens"] as? [[String: Any]])
        let byToken = Dictionary(uniqueKeysWithValues: entries.compactMap { entry in
            (entry["token"] as? String).map { ($0, entry) }
        })
        #expect(byToken[named]?["startId"] as? String == "las-AAAAAAAAAAAAAAAAAAAAAA")
        #expect(byToken[named]?["relayStart"] as? Bool == true)
        #expect(byToken[older]?["startId"] == nil)
        #expect(byToken[older]?["relayStart"] as? Bool == true)
        // The same set again: no new registration body is needed.
        await store.noteRelayStartedActivityTokens([named, older], startIds: [named: "las-AAAAAAAAAAAAAAAAAAAAAA"])
        #expect(store.relayStartedActivityStartIds == [named: "las-AAAAAAAAAAAAAAAAAAAAAA"])
        // An Activity that ended takes its start id along.
        await store.noteRelayStartedActivityTokens([older], startIds: [named: "las-AAAAAAAAAAAAAAAAAAAAAA"])
        #expect(store.relayStartedActivityStartIds.isEmpty)
    }

    @Test("#196: the list is held from /me and from the registration answer, where the observer reads it")
    func startsReachTheObserver() async {
        let store = makeStore()
        let slot = "2026-11-24T08:00:00.000Z"
        let me: [String: Any] = ["push": ["device": ["relayState": "bound", "liveActivityStarts": [
            ["startId": "las-AAAAAAAAAAAAAAAAAAAAAA", "medicationId": "lisinopril", "slotInstant": slot]
        ]]]]
        let box = StartsBox()
        // The started dose is named after the list is in place: the pass it
        // starts binds by the list of the same reading.
        store.onLiveActivityStarted = { [weak store] _ in
            box.list = store?.capability.device?.liveActivityStarts
            box.calls += 1
        }
        await store.apply(RelayCapability.parse(me: me))
        #expect(store.capability.device?.liveActivityStarts?.map(\.medicationId) == ["lisinopril"])
        let answer = try? JSONDecoder().decode(
            DeviceRegistrationAnswer.self,
            from: Data(
                #"{"push":{"relayState":"bound","liveActivityStarts":[{"startId":"las-B","medicationId":"metformin","slotInstant":"\#(slot)"}]}}"#
                    .utf8
            )
        )
        store.noteRegistrationAnswer(answer?.device)
        #expect(box.list?.map(\.medicationId) == ["metformin"])
        store.noteRegistrationAnswer(RelayCapability.Device(relayState: .bound, liveActivityStarts: []))
        #expect(box.list == [])
        // Server 1.49: the block has no list.
        store.noteRegistrationAnswer(RelayCapability.Device(relayState: .bound))
        #expect(box.list == nil)
        #expect(box.calls == 3)
    }
}
