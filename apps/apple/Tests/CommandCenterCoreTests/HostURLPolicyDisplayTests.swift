import XCTest
@testable import CommandCenterCore

final class HostURLPolicyDisplayTests: XCTestCase {
    private func name(_ string: String) -> String {
        HostURLPolicy.displayName(for: URL(string: string)!)
    }

    func testKeepsANonDefaultPort() {
        XCTAssertEqual(name("http://127.0.0.1:25828"), "127.0.0.1:25828")
        XCTAssertEqual(name("https://mac-mini.tailnet.ts.net:8443"), "mac-mini.tailnet.ts.net:8443")
    }

    func testDropsTheDefaultPortForTheScheme() {
        XCTAssertEqual(name("https://example.com:443"), "example.com")
        XCTAssertEqual(name("http://127.0.0.1:80"), "127.0.0.1")
    }

    func testShowsNoPortWhenThereIsNone() {
        XCTAssertEqual(name("https://example.com"), "example.com")
    }

    func testBracketsAnIPv6Host() {
        XCTAssertEqual(name("http://[::1]:25828"), "[::1]:25828")
    }
}
