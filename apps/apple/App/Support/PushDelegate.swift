// The app-delegate hooks: the APNs token, a re-register on launch while the
// user has notifications on, and the background upload session's relaunch.
import CommandCenterCore
import UIKit

/// The one background upload session for the app's lifetime. Every client
/// uploads through it, so an attachment keeps going while the phone is locked.
enum BackgroundUploads {
    static let transport = BackgroundUploadTransport()
}

final class PushDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        Task { @MainActor in await PushStore.shared.refreshOnLaunch() }
        // Start the upload session now: it reclaims transfers left by an
        // earlier process, and sweeps old picks and body files.
        _ = BackgroundUploads.transport
        AttachmentReader.sweepPicked()
        return true
    }

    /// iOS relaunched the app because a background upload finished while it
    /// was not running. The session delivers those completions to its
    /// delegate; the handler is called once it has (see BackgroundUploadTransport).
    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        let done = UncheckedHandler(completionHandler)
        if !BackgroundUploads.transport.handleEvents(forSession: identifier, completion: { done.call() }) {
            completionHandler()
        }
    }

    func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        Task { @MainActor in PushStore.shared.record(token: deviceToken) }
    }

    func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: Error
    ) {
        Task { @MainActor in PushStore.shared.noteRegistrationFailed() }
    }
}

/// iOS's completion handler, called on the main queue by the session.
private struct UncheckedHandler: @unchecked Sendable {
    let call: () -> Void
    init(_ call: @escaping () -> Void) { self.call = call }
}
