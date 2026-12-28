import XCTest
import FamilyControls
import DeviceActivity
@testable import LockIn

final class SharedStoreTests: XCTestCase {
    func testSeparateStoreInstancesSeeUpdatesAndFailedTransactionDoesNotWrite() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = SharedStore(directory: directory, legacyDefaults: nil)
        let second = SharedStore(directory: directory, legacyDefaults: nil)
        try first.transaction { $0.waitSeconds = 30 }
        XCTAssertEqual(try second.load().waitSeconds, 30)
        enum Failure: Error { case expected }
        XCTAssertThrowsError(try second.transaction { $0.waitSeconds = 60; throw Failure.expected })
        XCTAssertEqual(try first.load().waitSeconds, 30)
    }
    func testLegacyMigrationKeepsStoreIdentitiesWithoutImportingChallenges() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = "test.lockin." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let id = UUID()
        let legacy: [String: Any] = ["schedules": [["id": id.uuidString, "enabled": true]], "challengesCompleted": 5]
        defaults.set(try JSONSerialization.data(withJSONObject: legacy), forKey: "sharedSnapshot.v1")
        let store = SharedStore(directory: directory, legacyDefaults: defaults)
        let migrated = try store.transaction { _ in }
        XCTAssertEqual(migrated.legacyStoreNames, ["focus.session", "focus." + id.uuidString])
        XCTAssertNil(migrated.grant)
        try store.transaction { $0.legacyStoreNames = [] }
        XCTAssertTrue(try store.load().legacyStoreNames.isEmpty)
        XCTAssertNotNil(defaults.data(forKey: "sharedSnapshot.v1")) // rollback copy remains
    }
    func testMissingAppGroupDoesNotSilentlyUseStandardDefaults() {
        XCTAssertThrowsError(try SharedStore(directory: nil, legacyDefaults: nil).load())
    }
    func testCorruptStateDoesNotBecomeEmptySelection() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("blocking-state.v2.json")
        let data = Data("corrupt".utf8)
        try data.write(to: url)
        XCTAssertThrowsError(try SharedStore(directory: directory, legacyDefaults: nil).transaction { $0.waitSeconds = 60 })
        XCTAssertEqual(try Data(contentsOf: url), data)
    }
    func testStateWrittenBeforeUnlockHistoryStillDecodes() throws {
        var state = BlockingState()
        state.waitSeconds = 45
        let encoded = try JSONEncoder().encode(state)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object.removeValue(forKey: "unlockRecords")
        let restored = try JSONDecoder().decode(
            BlockingState.self,
            from: JSONSerialization.data(withJSONObject: object)
        )
        XCTAssertEqual(restored.waitSeconds, 45)
        XCTAssertTrue(restored.unlockRecords.isEmpty)
    }
    func testUnlockActivityCountsStartsAndActualElapsedTime() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let day = calendar.date(from: DateComponents(year: 2026, month: 9, day: 15))!
        let firstGrant = UnlockGrant(
            id: UUID(),
            selection: .init(),
            deadline: UnlockDeadline(seconds: 300, now: day.addingTimeInterval(60), uptime: 100)
        )
        let secondGrant = UnlockGrant(
            id: UUID(),
            selection: .init(),
            deadline: UnlockDeadline(seconds: 7200, now: day.addingTimeInterval(3600), uptime: 200)
        )
        var first = UnlockRecord(grant: firstGrant)
        first.endedAt = day.addingTimeInterval(180)
        let second = UnlockRecord(grant: secondGrant)
        var state = BlockingState()
        state.unlockRecords = [first, second]

        let activity = state.unlockActivity(on: day.addingTimeInterval(5400), calendar: calendar)
        XCTAssertEqual(activity.count, 2)
        XCTAssertEqual(activity.duration, 120 + 1800, accuracy: 0.001)
    }
    func testUnlockActivitySplitsMidnightAndDoesNotCountFutureStarts() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let midnight = calendar.date(from: DateComponents(year: 2026, month: 9, day: 15))!
        func record(start: Date, seconds: Int) -> UnlockRecord {
            UnlockRecord(grant: UnlockGrant(id: UUID(), selection: .init(), deadline: UnlockDeadline(seconds: seconds, now: start, uptime: 100)))
        }
        var state = BlockingState()
        state.unlockRecords = [
            record(start: midnight.addingTimeInterval(-60), seconds: 120),
            record(start: midnight, seconds: 30),
            record(start: midnight.addingTimeInterval(86400), seconds: 60)
        ]
        let today = state.unlockActivity(on: midnight.addingTimeInterval(120), calendar: calendar)
        XCTAssertEqual(today.count, 1)
        XCTAssertEqual(today.duration, 90)
        let yesterday = state.unlockActivity(on: midnight.addingTimeInterval(-1), calendar: calendar)
        XCTAssertEqual(yesterday.count, 1)
        XCTAssertEqual(yesterday.duration, 59)
    }
    func testRecordedFinishCannotAddTimeBeyondCurrentDateAfterClockRollback() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        var record = UnlockRecord(grant: UnlockGrant(id: UUID(), selection: .init(), deadline: UnlockDeadline(seconds: 300, now: start, uptime: 100)))
        record.endedAt = start.addingTimeInterval(200)
        XCTAssertEqual(record.duration(during: DateInterval(start: start, duration: 86400), now: start.addingTimeInterval(30)), 30)
    }

    func testLateRelockUsesObservedEndInsteadOfPlannedDuration() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let grant = UnlockGrant(id: UUID(), selection: .init(), deadline: UnlockDeadline(seconds: 30, now: start, uptime: 100))
        var state = BlockingState()
        state.grant = grant
        state.unlockRecords = [UnlockRecord(grant: grant)]
        state.finishGrant(at: start.addingTimeInterval(45))
        XCTAssertEqual(state.unlockRecords[0].duration(during: DateInterval(start: start, duration: 86400), now: start.addingTimeInterval(60)), 45)
        XCTAssertNil(state.grant)
    }

    @MainActor
    func testReopeningPreservesGrantAndRepairsOnlyMissingMonitors() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SharedStore(directory: directory, legacyDefaults: nil)
        // Use an empty token payload in the unsigned host. Real Screen Time
        // tokens are opaque. ShieldSelection tests cover the actual set math.
        let grant = UnlockGrant(id: UUID(), selection: .init(), deadline: UnlockDeadline(seconds: 300))
        try store.transaction {
            $0.grant = grant
            $0.unlockRecords = [UnlockRecord(grant: grant)]
        }
        let file = directory.appendingPathComponent("blocking-state.v2.json")
        let saved = try Data(contentsOf: file)
        let center = RecordingCenter()
        let name = DeviceActivityName(AppConstants.relockPrefix + grant.id.uuidString)
        let recovery = DeviceActivityName(AppConstants.recoveryActivity)
        for _ in 0..<4 {
            let reopened = SharedStore(directory: directory, legacyDefaults: nil)
            let controller = BlockingController(center: center, shared: reopened, authorized: { true })
            for _ in 0..<3 {
                let state = try controller.reconcile()
                XCTAssertEqual(state.grant?.id, grant.id)
                XCTAssertEqual(state.grant?.deadline, grant.deadline)
                XCTAssertEqual(state.unlockRecords.count, 1)
                XCTAssertNil(state.unlockRecords.first?.endedAt)
                XCTAssertEqual(try Data(contentsOf: file), saved)
            }
        }
        XCTAssertEqual(Set(center.activities), [name, recovery])
        XCTAssertEqual(center.starts.count, 2)
        XCTAssertTrue(center.stops.isEmpty)
        let schedule = try XCTUnwrap(center.schedule(for: name))
        XCTAssertFalse(schedule.repeats)
        let start = try XCTUnwrap(schedule.intervalStart.date)
        XCTAssertEqual(start.timeIntervalSince1970, ceil(grant.deadline.endsAt.timeIntervalSince1970), accuracy: 0.001)
        let end = try XCTUnwrap(schedule.intervalEnd.date)
        let warning = try XCTUnwrap(schedule.warningTime)
        XCTAssertGreaterThanOrEqual(end.timeIntervalSince(start), 15 * 60)
        XCTAssertEqual(warning.hour! * 3600 + warning.minute! * 60 + warning.second!, Int(end.timeIntervalSince(start)) - 15)

        let obsolete = DeviceActivityName(AppConstants.relockPrefix + UUID().uuidString)
        center.schedules[obsolete] = schedule
        center.schedules[name] = nil
        let foreground = BlockingController(center: center, shared: store, authorized: { true })
        center.failRegistration = true
        XCTAssertEqual(try foreground.reconcile().grant?.deadline, grant.deadline)
        XCTAssertNotNil(foreground.retryMonitoringAt)
        XCTAssertEqual(center.stops, [[obsolete]])
        XCTAssertEqual(try Data(contentsOf: file), saved)
        center.failRegistration = false
        XCTAssertEqual(try foreground.reconcile().grant?.id, grant.id)
        XCTAssertNil(foreground.retryMonitoringAt)
        XCTAssertEqual(center.schedule(for: name)?.intervalStart.date, start)
        XCTAssertEqual(Set(center.activities), [name, recovery])
    }

    func testExtensionSkipsActiveGrantAndRestoresShieldsAtExpirationEvenOnRefreshFailure() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let app = SharedStore(directory: directory, legacyDefaults: nil)
        let monitor = SharedStore(directory: directory, legacyDefaults: nil)
        let grant = UnlockGrant(id: UUID(), selection: .init(), deadline: UnlockDeadline(seconds: 30))
        try app.transaction { $0.grant = grant; $0.unlockRecords = [UnlockRecord(grant: grant)] }
        var refreshes = 0
        var applied = 0
        func callback() throws {
            _ = try ShieldPolicy.reconcile(in: monitor, refresh: { _ in
                refreshes += 1
                throw ShieldError.expiredTokens
            }, enforce: { state in
                XCTAssertNil(state.grant)
                XCTAssertNotNil(state.unlockRecords.first?.endedAt)
                applied += 1
            })
        }
        try callback()
        XCTAssertEqual(refreshes, 0)
        XCTAssertEqual(applied, 0)
        XCTAssertEqual(try app.load().grant?.deadline, grant.deadline)
        let expired = UnlockGrant(id: grant.id, selection: grant.selection,
                                  deadline: UnlockDeadline(seconds: 30, now: Date.now.addingTimeInterval(-31)))
        try app.transaction { $0.grant = expired; $0.unlockRecords = [UnlockRecord(grant: expired)] }
        XCTAssertThrowsError(try callback())
        XCTAssertEqual(refreshes, 1)
        XCTAssertEqual(applied, 1)
        let result = try app.load()
        XCTAssertNil(result.grant)
        let endedAt = try XCTUnwrap(result.unlockRecords.first?.endedAt)
        XCTAssertThrowsError(try callback())
        XCTAssertEqual(try app.load().unlockRecords.first?.endedAt, endedAt)
        XCTAssertEqual(applied, 2)
    }
}

private final class RecordingCenter: ActivityMonitoring {
    var schedules = [DeviceActivityName: DeviceActivitySchedule]()
    var starts = [DeviceActivityName]()
    var stops = [[DeviceActivityName]]()
    var failRegistration = false
    var activities: [DeviceActivityName] { Array(schedules.keys) }
    func schedule(for activity: DeviceActivityName) -> DeviceActivitySchedule? { schedules[activity] }
    func startMonitoring(_ activity: DeviceActivityName, during schedule: DeviceActivitySchedule,
                         events: [DeviceActivityEvent.Name: DeviceActivityEvent]) throws {
        if failRegistration { throw DeviceActivityCenter.MonitoringError.excessiveActivities }
        starts.append(activity)
        schedules[activity] = schedule
    }
    func stopMonitoring(_ activities: [DeviceActivityName]) {
        stops.append(activities)
        if activities.isEmpty { schedules.removeAll() }
        for name in activities { schedules[name] = nil }
    }
}
