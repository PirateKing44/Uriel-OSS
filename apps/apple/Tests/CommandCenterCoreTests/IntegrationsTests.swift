import Foundation
import Testing
@testable import CommandCenterCore

@Test func integrationsSettingsDecodeFromTheEnvelope() throws {
    let json = #"{"success":true,"data":{"grokBotEnabled":true,"hermesEnabled":false}}"#
    let envelope = try JSONDecoder().decode(APIEnvelope<IntegrationsSettings>.self, from: Data(json.utf8))
    #expect(envelope.data == IntegrationsSettings(grokBotEnabled: true, hermesEnabled: false))
}

@Test func integrationsSettingsReencodeEveryKey() throws {
    let data = try JSONEncoder().encode(IntegrationsSettings(grokBotEnabled: false, hermesEnabled: true, isOwner: false))
    let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Bool])
    #expect(object == ["grokBotEnabled": false, "hermesEnabled": true, "isOwner": false])
}

@Test func isOwnerDecodesAndDefaultsToTrueForOlderHosts() throws {
    let owner = #"{"grokBotEnabled":true,"hermesEnabled":true,"isOwner":true}"#
    let other = #"{"grokBotEnabled":true,"hermesEnabled":true,"isOwner":false}"#
    let older = #"{"grokBotEnabled":true,"hermesEnabled":true}"#
    let junk = #"{"grokBotEnabled":true,"hermesEnabled":true,"isOwner":"no"}"#
    let decode = { (json: String) in try JSONDecoder().decode(IntegrationsSettings.self, from: Data(json.utf8)) }
    #expect(try decode(owner).isOwner)
    #expect(try !decode(other).isOwner)
    #expect(try decode(older).isOwner)
    #expect(try decode(junk).isOwner)
}

@Test func nonOwnersGetNeitherIntegration() {
    let other = IntegrationsSettings(grokBotEnabled: true, hermesEnabled: true, isOwner: false)
    #expect(!other.grokBotAvailable)
    #expect(!other.hermesAvailable)
    let owner = IntegrationsSettings(grokBotEnabled: true, hermesEnabled: false, isOwner: true)
    #expect(owner.grokBotAvailable)
    #expect(!owner.hermesAvailable)
}

@Test func aPushedChangeKeepsTheCallersOwnership() throws {
    let frame = #"{"name":"integrations.settingsChanged","data":{"grokBotEnabled":true,"hermesEnabled":true}}"#
    let event = try JSONDecoder().decode(RealtimeEvent.self, from: Data(frame.utf8))
    let change = try #require(IntegrationsSettings(event: event))
    let current = IntegrationsSettings(grokBotEnabled: false, hermesEnabled: false, isOwner: false)
    let next = current.updated(by: change)
    #expect(next == IntegrationsSettings(grokBotEnabled: true, hermesEnabled: true, isOwner: false))
    #expect(!next.grokBotAvailable && !next.hermesAvailable)
}

@Test func partialUpdateSendsOnlyTheNamedSwitch() throws {
    let data = try JSONEncoder().encode(UpdateIntegrationsRequest(hermesEnabled: true))
    let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Bool])
    #expect(object == ["hermesEnabled": true])
}

@Test func settingsChangedEventDecodes() throws {
    let frame = #"{"name":"integrations.settingsChanged","data":{"grokBotEnabled":false,"hermesEnabled":true}}"#
    let event = try JSONDecoder().decode(RealtimeEvent.self, from: Data(frame.utf8))
    #expect(IntegrationsSettings(event: event) == IntegrationsSettings(grokBotEnabled: false, hermesEnabled: true))
}

@Test func otherOrMalformedEventsAreNotSettings() {
    let other = RealtimeEvent(name: "grokbot.roster_changed", data: .object(["grokBotEnabled": .bool(true), "hermesEnabled": .bool(true)]))
    #expect(IntegrationsSettings(event: other) == nil)
    let partial = RealtimeEvent(name: IntegrationsSettings.eventName, data: .object(["grokBotEnabled": .bool(true)]))
    #expect(IntegrationsSettings(event: partial) == nil)
    let wrongType = RealtimeEvent(name: IntegrationsSettings.eventName, data: .object(["grokBotEnabled": .string("yes"), "hermesEnabled": .bool(true)]))
    #expect(IntegrationsSettings(event: wrongType) == nil)
}

@Test func settingsChangedEventStaysOffTheTopicFeeds() {
    let event = RealtimeEvent(name: IntegrationsSettings.eventName, data: .object([:]))
    #expect(RealtimeTopic.of(event) == nil)
}
