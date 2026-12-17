import Foundation
import Testing
@testable import CommandCenterCore

@Suite("Push token")
struct PushTokenTests {
    @Test func hexIsLowercasePadded() {
        #expect(PushToken.hex(Data([0x0a, 0xff, 0x00, 0x10])) == "0aff0010")
    }

    @Test func emptyDataIsEmpty() {
        #expect(PushToken.hex(Data()) == "")
    }

    @Test func aRealisticTokenIsEvenLength() {
        let token = PushToken.hex(Data((0..<32).map { UInt8($0) }))
        #expect(token.count == 64)
        #expect(token.allSatisfy { $0.isHexDigit })
    }
}
