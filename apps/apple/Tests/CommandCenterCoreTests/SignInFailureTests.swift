import XCTest
@testable import CommandCenterCore

final class SignInFailureTests: XCTestCase {
    func testUnauthorizedMeansWrongPassword() {
        XCTAssertEqual(SignInFailure.message(for: APIClientError.unauthorized, host: "127.0.0.1:25828"),
                       "Wrong username or password.")
    }

    func testServerErrorShowsTheHostsOwnText() {
        XCTAssertEqual(SignInFailure.message(for: APIClientError.server(status: 500, message: "Login is disabled"),
                                             host: "127.0.0.1"),
                       "Login is disabled")
    }

    func testServerErrorWithoutTextStillSaysSomething() {
        let message = SignInFailure.message(for: APIClientError.server(status: 500, message: ""), host: "127.0.0.1")
        XCTAssertFalse(message.isEmpty)
    }

    func testConnectionFailureNamesTheHost() {
        let message = SignInFailure.message(for: URLError(.cannotConnectToHost), host: "127.0.0.1:25828")
        XCTAssertTrue(message.contains("127.0.0.1:25828"))
        XCTAssertTrue(message.hasPrefix("Can't reach"))
        XCTAssertTrue(message.contains("host Mac"))
    }

    func testTimeoutIsTreatedAsUnreachable() {
        let message = SignInFailure.message(for: URLError(.timedOut), host: "mac-mini.tailnet.ts.net")
        XCTAssertTrue(message.contains("Can't reach mac-mini.tailnet.ts.net"))
    }

    func testOfflineSaysThePhoneIsOffline() {
        let message = SignInFailure.message(for: URLError(.notConnectedToInternet), host: "127.0.0.1")
        XCTAssertTrue(message.contains("offline"))
    }

    func testCancellationHasNoMessage() {
        XCTAssertEqual(SignInFailure.message(for: URLError(.cancelled), host: "127.0.0.1"), "")
    }

    func testBadResponseIsExplained() {
        let message = SignInFailure.message(for: APIClientError.invalidResponse, host: "127.0.0.1")
        XCTAssertFalse(message.isEmpty)
    }

    func testKeychainFailureIsAPlainSentenceWithoutTheCode() {
        let error = NSError(domain: NSOSStatusErrorDomain, code: -34018)
        let message = SignInFailure.message(for: error, host: "127.0.0.1")
        XCTAssertEqual(message, SignInFailure.keychainMessage)
        XCTAssertFalse(message.contains("34018"))
        XCTAssertFalse(message.contains("OSStatus"))
    }
}
