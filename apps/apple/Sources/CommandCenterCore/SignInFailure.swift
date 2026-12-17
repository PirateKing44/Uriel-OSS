import Foundation

/// The line under the sign-in fields when `POST /login` fails.
///
/// The host answers a bad password with HTTP 401 and a JSON body (`code`,
/// `error`, `success`); a wrong port or a sleeping host Mac fails before there is
/// any body at all. Both used to read "Sign in to continue.", which tells nobody
/// what to fix, so this is the one place that turns a failure into a sentence.
public enum SignInFailure {
    public static func message(for error: Error, host: String) -> String {
        if let apiError = error as? APIClientError {
            switch apiError {
            case .unauthorized:
                return "Wrong username or password."
            case let .server(_, message) where !message.isEmpty:
                // The host's own error text, e.g. "Login is disabled".
                return message
            case .server(_, _):
                return "The host Mac could not sign you in. Try again."
            case .invalidResponse, .missingData:
                return apiError.errorDescription ?? "The host Mac returned an unexpected response."
            }
        }
        if let urlError = error as? URLError {
            if urlError.code == .cancelled { return "" }
            if urlError.code == .notConnectedToInternet {
                return "This iPhone is offline. Check its connection and try again."
            }
            return "Can't reach \(host). Check the address and that the host Mac is on."
        }
        // Saving the session in the Keychain failed (an unsigned build's
        // -34018, a locked device). The status code belongs in the log, not on
        // screen, where "OSStatus error -34018" tells nobody what to do.
        if (error as NSError).domain == NSOSStatusErrorDomain {
            return keychainMessage
        }
        return error.localizedDescription
    }

    public static let keychainMessage =
        "Uriel couldn't save your sign-in on this device. Restart the app and try again."
}
