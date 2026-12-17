// Host-wide switches for the Grok Bots and Hermes integrations
// (`GET`/`PUT /api/integrations`, `integrations.settingsChanged`). The host
// holds the state and enforces it; the app only reflects it.
import Foundation

public struct IntegrationsSettings: Codable, Equatable, Sendable {
    public let grokBotEnabled: Bool
    public let hermesEnabled: Bool
    /// Whether the signed-in account is the host owner. Only the owner may use
    /// either integration or flip the switches, so the tabs stay hidden and the
    /// switches disabled when this is false. Hosts from before the field had a
    /// single owner-only account model, so a missing value reads as true.
    public let isOwner: Bool

    public init(grokBotEnabled: Bool, hermesEnabled: Bool, isOwner: Bool = true) {
        self.grokBotEnabled = grokBotEnabled
        self.hermesEnabled = hermesEnabled
        self.isOwner = isOwner
    }

    private enum CodingKeys: String, CodingKey {
        case grokBotEnabled, hermesEnabled, isOwner
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        grokBotEnabled = try container.decode(Bool.self, forKey: .grokBotEnabled)
        hermesEnabled = try container.decode(Bool.self, forKey: .hermesEnabled)
        isOwner = (try? container.decodeIfPresent(Bool.self, forKey: .isOwner)) ?? true
    }

    public static let eventName = "integrations.settingsChanged"
    /// Error codes the host answers with while an integration is off.
    public static let grokBotDisabledCode = "GROKBOT_DISABLED"
    public static let hermesDisabledCode = "HERMES_DISABLED"
    /// Error codes the host answers to an account other than its owner's.
    public static let grokBotOwnerOnlyCode = "GROKBOT_OWNER_ONLY"
    public static let hermesOwnerOnlyCode = "HERMES_OWNER_ONLY"

    /// The Grok Bots tab is for this account: the switch is on and it owns the host.
    public var grokBotAvailable: Bool { grokBotEnabled && isOwner }
    /// The Hermes switch is on and this account owns the host (the host's
    /// Hermes mode still decides whether the tab shows).
    public var hermesAvailable: Bool { hermesEnabled && isOwner }

    /// The settings a `integrations.settingsChanged` frame carries, or nil for
    /// any other or malformed frame. The push goes to every account, so it
    /// carries no `isOwner`; apply it with `updated(by:)` to keep the caller's.
    public init?(event: RealtimeEvent) {
        guard event.name == Self.eventName,
              case let .object(object) = event.data,
              case let .bool(grok)? = object["grokBotEnabled"],
              case let .bool(hermes)? = object["hermesEnabled"]
        else { return nil }
        self.init(grokBotEnabled: grok, hermesEnabled: hermes)
    }

    /// These settings with the switches from `change` (a pushed frame) and
    /// this account's ownership kept.
    public func updated(by change: IntegrationsSettings) -> IntegrationsSettings {
        IntegrationsSettings(grokBotEnabled: change.grokBotEnabled, hermesEnabled: change.hermesEnabled, isOwner: isOwner)
    }
}

/// A partial update: a nil field is left out of the body and stays as it is.
public struct UpdateIntegrationsRequest: Codable, Equatable, Sendable {
    public var grokBotEnabled: Bool?
    public var hermesEnabled: Bool?

    public init(grokBotEnabled: Bool? = nil, hermesEnabled: Bool? = nil) {
        self.grokBotEnabled = grokBotEnabled
        self.hermesEnabled = hermesEnabled
    }
}
