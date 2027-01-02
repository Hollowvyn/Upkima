import AppKit
import UserNotifications

/// Keep existing notification categories with their current handler.
final class FolderAlertRouting: NSObject, UNUserNotificationCenterDelegate {
    private let other: (any UNUserNotificationCenterDelegate)?

    @MainActor init(center: UNUserNotificationCenter) {
        other = center.delegate
        super.init()
        center.delegate = self
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let request = response.notification.request
        guard request.content.categoryIdentifier == FolderAlert.category else {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                if other?.userNotificationCenter?(center, didReceive: response, withCompletionHandler: { done.resume() }) == nil {
                    done.resume()
                }
            }
            return
        }
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        let identifier = request.identifier
        await MainActor.run {
            guard let delegate = NSApp.delegate as? AppDelegate else { return }
            delegate.show()
            delegate.model.openAlert(identifier)
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        if notification.request.content.categoryIdentifier == FolderAlert.category { return [.banner, .list] }
        return await withCheckedContinuation { done in
            if other?.userNotificationCenter?(center, willPresent: notification,
                                              withCompletionHandler: { done.resume(returning: $0) }) == nil {
                done.resume(returning: [])
            }
        }
    }
}

extension AppSession {
    func openAlert(_ identifier: String) {
        guard let (id, activity) = FolderAlert.route(identifier), failure == nil else { return }
        if busy || runtime == nil {
            pendingFolderAlert = identifier
            return
        }
        guard config.folders.contains(where: { $0.id == id }) else { return }
        select(id, page: activity ? .activity : .rules)
    }
}
