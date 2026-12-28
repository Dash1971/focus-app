import Foundation
import FamilyControls
import ManagedSettings
import DeviceActivity
import UserNotifications

protocol ActivityMonitoring {
    var activities: [DeviceActivityName] { get }
    func schedule(for activity: DeviceActivityName) -> DeviceActivitySchedule?
    func startMonitoring(_ activity: DeviceActivityName, during schedule: DeviceActivitySchedule,
                         events: [DeviceActivityEvent.Name: DeviceActivityEvent]) throws
    func stopMonitoring(_ activities: [DeviceActivityName])
}

extension DeviceActivityCenter: ActivityMonitoring {}

@MainActor
final class BlockingController {
    private let center: any ActivityMonitoring
    private let shared: SharedStore
    private let authorized: () -> Bool
    private(set) var retryMonitoringAt: Date?

    init(center: any ActivityMonitoring = DeviceActivityCenter(), shared: SharedStore = .shared,
         authorized: @escaping () -> Bool = { AuthorizationCenter.shared.authorizationStatus == .approved }) {
        self.center = center
        self.shared = shared
        self.authorized = authorized
    }

    func requestAuthorization() async throws {
        try await AuthorizationCenter.shared.requestAuthorization(for: .individual)
    }

    func reconcile() throws -> BlockingState {
        retryMonitoringAt = nil
        guard authorized() else { return try shared.load() }
        let state = try ShieldPolicy.reconcile(in: shared)
        // A missing system registration is repairable. Never replace a live
        // grant, move its expiration, or block its selected apps on refresh.
        if let grant = state.grant, center.schedule(for: relockName(grant)) == nil {
            do { try registerRelock(grant) }
            catch { retryMonitoringAt = Date.now.addingTimeInterval(5) }
        }
        do { try maintainRecovery(for: state) }
        catch {
            guard state.grant != nil else { throw error }
            retryMonitoringAt = Date.now.addingTimeInterval(5)
        }
        let obsolete = center.activities.filter { activity in
            activity.rawValue == "activeFocusSession" || activity.rawValue.hasPrefix("schedule.")
                || (activity.rawValue.hasPrefix(AppConstants.relockPrefix) && activity.rawValue != state.grant.map { AppConstants.relockPrefix + $0.id.uuidString })
        }
        stopIfNeeded(obsolete)
        if !state.legacyStoreNames.isEmpty {
            for name in state.legacyStoreNames { ManagedSettingsStore(named: .init(name)).clearAllSettings() }
            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["focus.session", "normal.timer", "interval.timer"])
            return try shared.transaction { $0.legacyStoreNames = [] }
        }
        return state
    }

    private func stopIfNeeded(_ activities: [DeviceActivityName]) {
        // DeviceActivityCenter interprets [] as “stop everything”, including
        // the current relock and daily recovery monitors.
        guard !activities.isEmpty else { return }
        center.stopMonitoring(activities)
    }

    private func relockName(_ grant: UnlockGrant) -> DeviceActivityName {
        DeviceActivityName(AppConstants.relockPrefix + grant.id.uuidString)
    }

    private func registerRelock(_ grant: UnlockGrant) throws {
        // Begin at expiry, even for grants shorter than the 15-minute minimum
        // monitoring interval. A long window covers phones asleep at expiry.
        // The end warning gives another enforcement opportunity 15s in.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        func components(_ date: Date) -> DateComponents {
            var value = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
            value.calendar = calendar
            value.timeZone = calendar.timeZone
            return value
        }
        let start = Date(timeIntervalSince1970: ceil(grant.deadline.endsAt.timeIntervalSince1970))
        let schedule = DeviceActivitySchedule(
            intervalStart: components(start), intervalEnd: components(start.addingTimeInterval(23 * 3600)),
            repeats: false, warningTime: DateComponents(hour: 22, minute: 59, second: 45))
        try center.startMonitoring(relockName(grant), during: schedule, events: [:])
    }

    private func maintainRecovery(for state: BlockingState) throws {
        let activity = DeviceActivityName(AppConstants.recoveryActivity)
        if state.selection.isEmpty && state.grant == nil {
            if center.activities.contains(activity) { center.stopMonitoring([activity]) }
        } else if !center.activities.contains(activity) {
            // Recovery only, not a user blocking schedule. Both callbacks reapply
            // persistent shields and expire grants when iOS wakes the extension.
            try center.startMonitoring(activity, during: DeviceActivitySchedule(
                intervalStart: DateComponents(hour: 0, minute: 0, second: 0),
                intervalEnd: DateComponents(hour: 23, minute: 59, second: 59), repeats: true), events: [:])
        }
    }

    func updateWait(_ seconds: Int) throws -> BlockingState {
        guard TimePolicy.waitDurations.contains(seconds) else { throw BlockingError.invalidRequest }
        return try shared.transaction { state in
            guard state.canEditSettings(authorized: authorized()) else { throw BlockingError.settingsLocked }
            state.waitSeconds = seconds
        }
    }

    func updateSelection(_ selection: FamilyActivitySelection) throws -> BlockingState {
        guard authorized() else { throw BlockingError.notAuthorized }
        guard selection.applicationTokens.count <= 50, selection.webDomainTokens.count <= 50 else {
            throw BlockingError.tooManyItems
        }
        let state = try shared.transaction({ state in
            guard state.canEditSettings(authorized: authorized()) else { throw BlockingError.settingsLocked }
            state.finishGrant()
            state.selection = selection
        }, afterSave: ShieldPolicy.apply)
        stopIfNeeded(center.activities.filter { $0.rawValue.hasPrefix(AppConstants.relockPrefix) })
        try maintainRecovery(for: state)
        return state
    }

    func lockNow() throws -> BlockingState {
        let state = try shared.transaction({ $0.finishGrant() }, afterSave: ShieldPolicy.apply)
        stopIfNeeded(center.activities.filter { $0.rawValue.hasPrefix(AppConstants.relockPrefix) })
        return state
    }

    func unlock(_ selection: FamilyActivitySelection, seconds: Int) throws -> BlockingState {
        guard authorized() else { throw BlockingError.notAuthorized }
        guard TimePolicy.validDuration(seconds), !selection.isEmpty else { throw BlockingError.invalidRequest }
        let state = try shared.load()
        try maintainRecovery(for: state)
        guard state.selection.contains(selection), state.grant == nil || state.grant?.deadline.isActive() == false else {
            throw BlockingError.invalidRequest
        }
        let grant = UnlockGrant(id: UUID(), selection: selection, deadline: UnlockDeadline(seconds: seconds))
        try registerRelock(grant)
        do {
            // Monitoring must succeed before a grant can remove any shield.
            return try shared.transaction({ current in
                guard current.selection.contains(selection), grant.deadline.isActive(),
                      current.grant == nil || current.grant?.deadline.isActive() == false else { throw BlockingError.invalidRequest }
                current.finishGrant()
                current.grant = grant
                current.unlockRecords.append(UnlockRecord(grant: grant))
                current.pruneUnlockRecords()
            }, afterSave: ShieldPolicy.apply)
        } catch {
            center.stopMonitoring([relockName(grant)])
            throw error
        }
    }
}

enum BlockingError: LocalizedError {
    case invalidRequest, notAuthorized, tooManyItems, settingsLocked
    var errorDescription: String? {
        switch self {
        case .settingsLocked: "Complete Temporary Unlock and have active access before changing Restrictions settings."
        case .invalidRequest: "Choose blocked items and one of the available durations up to 2 hours. Lock the current temporary access before requesting another."
        case .notAuthorized: "Allow Screen Time access before unlocking apps."
        case .tooManyItems: "Choose at most 50 individual apps and 50 websites. You can also select categories."
        }
    }
}
