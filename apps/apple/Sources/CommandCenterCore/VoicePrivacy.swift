// Where a voice call's speech recognition runs, and whether the user has to agree first.
import Foundation

public enum VoicePrivacy {
    public enum Decision: Sendable, Equatable {
        /// Recognition stays on the phone.
        case onDevice
        /// Recognition would go to Apple and the user has not agreed yet.
        case needsConsent
        /// Recognition goes to Apple and the user agreed earlier.
        case serverWithConsent
    }

    public static let consentKey = "voice.appleSpeechConsent"

    public static let consentTitle = "Speech goes to Apple"
    public static let consentMessage =
        "Your phone can't recognize speech on the device for this language, so what you say during the call is sent to Apple to be turned into text. Continue only if that is fine."

    public static func decision(supportsOnDevice: Bool, consented: Bool) -> Decision {
        if supportsOnDevice { return .onDevice }
        return consented ? .serverWithConsent : .needsConsent
    }
}
