import Foundation

public enum ProductBranding {
    public static let productName = "Uriel"
    public static let assistantName = "Uriel"

    /// Removes upstream product names from server-provided text before it is shown in the client.
    public static func display(_ value: String) -> String {
        var result = value
        let replacements = [
            ("Uriel CLI", assistantName),
            ("AionCore", "Uriel Core"),
            ("Aion Core", "Uriel Core"),
            ("AionUI", productName),
            ("Aion UI", productName),
            ("Aion CLI", assistantName),
            ("Aionrs", "Uriel CLI"),
            ("Aion", productName),
        ]

        for (source, replacement) in replacements {
            result = result.replacingOccurrences(
                of: source,
                with: replacement,
                options: [.caseInsensitive]
            )
        }
        return result
            .replacingOccurrences(of: "Uriel Butler", with: "Uriel Angel", options: [.caseInsensitive])
            .replacingOccurrences(of: "Uriel Buttler", with: "Uriel Angel", options: [.caseInsensitive])
    }
}
