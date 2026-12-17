// The APNs device token, in the form the host expects.
import Foundation

public enum PushToken {
    /// Lowercase hex, the shape Apple and most servers use. Empty for empty data.
    public static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }
}
