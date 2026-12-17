// Push notifications: the user's choice, the APNs token, and the honest state
// when the phone has been told no.
//
// The opt-in is a local preference; turning it on asks iOS once and registers
// with APNs. Delivery itself is the host's job — this only makes the token
// available and keeps the choice.
import CommandCenterCore
import Foundation
import Observation
import UIKit
import UserNotifications

@MainActor
@Observable
final class PushStore {
    static let shared = PushStore()

    private(set) var isEnabled: Bool
    private(set) var token: String?
    /// The app wants notifications but iOS is set to deny them.
    private(set) var authorizationDenied = false

    @ObservationIgnored private let defaults: UserDefaults

    private enum Key {
        static let enabled = "push.enabled"
        static let token = "push.token"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        isEnabled = defaults.bool(forKey: Key.enabled)
        token = defaults.string(forKey: Key.token)
    }

    /// True when the user asked for notifications but the system blocks them, so
    /// the only fix left is a trip to Settings.
    var needsSettings: Bool { isEnabled == false && authorizationDenied }

    /// Turn notifications on or off. On asks iOS, then registers with APNs.
    func setEnabled(_ on: Bool) async {
        isEnabled = on
        defaults.set(on, forKey: Key.enabled)
        guard on else { return }
        let center = UNUserNotificationCenter.current()
        let granted = (try? await center.requestAuthorization(options: [.alert, .badge, .sound])) ?? false
        guard granted else {
            authorizationDenied = true
            isEnabled = false
            defaults.set(false, forKey: Key.enabled)
            return
        }
        authorizationDenied = false
        UIApplication.shared.registerForRemoteNotifications()
    }

    /// Re-read the system status and, if the choice stands, ask APNs again so the
    /// token is fresh for this launch.
    func refreshOnLaunch() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        authorizationDenied = settings.authorizationStatus == .denied
        if isEnabled, !authorizationDenied {
            UIApplication.shared.registerForRemoteNotifications()
        }
    }

    /// The app delegate hands the APNs token back here.
    func record(token data: Data) {
        let hex = PushToken.hex(data)
        token = hex
        defaults.set(hex, forKey: Key.token)
        isEnabled = true
        authorizationDenied = false
        defaults.set(true, forKey: Key.enabled)
    }

    func noteRegistrationFailed() {
        authorizationDenied = true
        isEnabled = false
        defaults.set(false, forKey: Key.enabled)
    }
}
