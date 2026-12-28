import DeviceActivity
import Foundation
import OSLog

final class DeviceActivityMonitorExtension: DeviceActivityMonitor {
    override func intervalDidStart(for activity: DeviceActivityName) {
        super.intervalDidStart(for: activity)
        reconcile(activity)
    }

    override func intervalDidEnd(for activity: DeviceActivityName) {
        super.intervalDidEnd(for: activity)
        reconcile(activity)
    }

    override func intervalWillEndWarning(for activity: DeviceActivityName) {
        super.intervalWillEndWarning(for: activity)
        reconcile(activity)
    }

    private func reconcile(_ activity: DeviceActivityName) {
        // Old callbacks must never clear the new permanent store.
        guard activity.rawValue.hasPrefix(AppConstants.relockPrefix) || activity.rawValue == AppConstants.recoveryActivity else { return }
        do {
            _ = try ShieldPolicy.reconcile(in: .shared)
        } catch {
            Logger(subsystem: "com.dash1971.focusapp", category: "relock").error("Relock state unavailable: \(error.localizedDescription, privacy: .public)")
            // Do not erase existing shields or replace unreadable state with defaults.
        }
    }
}
