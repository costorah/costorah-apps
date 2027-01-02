import Foundation
import UIKit
import UserNotifications

/// Generic lock-screen copy. A notification never carries file names or request details, and never approves.
enum DecisionAlert {
    static let title = "Costorah"
    static let body = "Your laptop needs a decision."

    static func tokenHex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }
}

/// Permission, the APNs token, and opening Approvals when a notification is tapped.
@MainActor
protocol Pushing: AnyObject {
    var tokenHex: String? { get }
    var onToken: ((String) -> Void)? { get set }
    var onOpenApprovals: (() -> Void)? { get set }
    func authorizationStatus() async -> UNAuthorizationStatus
    func requestPermission() async -> Bool
    func registerForRemoteNotifications()
}

@MainActor
final class SystemPush: NSObject, Pushing, UNUserNotificationCenterDelegate {
    static let shared = SystemPush()

    private(set) var tokenHex: String?
    var onToken: ((String) -> Void)?
    var onOpenApprovals: (() -> Void)?

    func start() {
        UNUserNotificationCenter.current().delegate = self
    }

    func authorizationStatus() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    func registerForRemoteNotifications() {
        UIApplication.shared.registerForRemoteNotifications()
    }

    func received(token data: Data) {
        let hex = DecisionAlert.tokenHex(data)
        tokenHex = hex
        onToken?(hex)
    }

    func failedToRegister() {
        // The simulator and a missing APNs setup never get a token. Polling while the app is open still works.
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        await MainActor.run { onOpenApprovals?() }
    }
}
