import Foundation
import Testing
@testable import CommandCenterCore

@Suite("Untrusted content")
struct UntrustedContentTests {
    private func decide(_ text: String, host: Bool = true) -> LinkPolicy.Action {
        LinkPolicy.decide(URL(string: text)!, hostFile: host ? { HostFileLinks.path(from: $0) } : nil)
    }

    @Test func webLinksOpenInTheBrowser() {
        #expect(decide("https://example.com/a") == .openWeb(URL(string: "https://example.com/a")!))
        #expect(decide("HTTP://example.com") == .openWeb(URL(string: "HTTP://example.com")!))
    }

    @Test func hostFileLinksOpenAsFilesOnlyWhereOffered() {
        #expect(decide("/Users/me/report.md") == .openHostFile("/Users/me/report.md"))
        #expect(decide("file:///tmp/a.png") == .openHostFile("/tmp/a.png"))
        #expect(decide("/Users/me/report.md", host: false) == .confirm(URL(string: "/Users/me/report.md")!))
    }

    @Test func otherSchemesNeedConfirmation() {
        for text in ["tel:+15555550100", "sms:+15555550100", "facetime://a@b.c", "shortcuts://run-shortcut?name=x",
                     "itms-services://?action=download-manifest&url=https://x", "venmo://paycharge", "javascript:alert(1)"] {
            #expect(decide(text) == .confirm(URL(string: text)!), "\(text)")
        }
    }

    @Test func webImagesWaitForATapAndHostFilesLoad() {
        #expect(RemoteImagePolicy.decide(source: "https://tracker.example/p.png?u=1", isHostPath: false) == .tapToLoad(host: "tracker.example"))
        #expect(RemoteImagePolicy.decide(source: "/Users/me/shot.png", isHostPath: true) == .autoLoad)
        #expect(RemoteImagePolicy.decide(source: "data:image/png;base64,AAAA", isHostPath: false) == .refuse)
        #expect(RemoteImagePolicy.decide(source: "ftp://x/y.png", isHostPath: false) == .refuse)
        #expect(RemoteImagePolicy.decide(source: "https:///nohost.png", isHostPath: false) == .refuse)
    }

    @Test func imageByteCap() {
        #expect(RemoteImagePolicy.withinCap(declaredLength: nil))
        #expect(RemoteImagePolicy.withinCap(declaredLength: -1))
        #expect(RemoteImagePolicy.withinCap(declaredLength: Int64(RemoteImagePolicy.maxBytes)))
        #expect(!RemoteImagePolicy.withinCap(declaredLength: Int64(RemoteImagePolicy.maxBytes) + 1))
        #expect(RemoteImagePolicy.withinCap(received: RemoteImagePolicy.maxBytes))
        #expect(!RemoteImagePolicy.withinCap(received: RemoteImagePolicy.maxBytes + 1))
    }
}

@Test func approvalNeedsTheReviewedCommitToBeTheOneShown() {
    #expect(ReviewGate.canApprove(reviewedHead: "abc", displayedHead: "abc", acknowledged: false))
    #expect(!ReviewGate.canApprove(reviewedHead: "abc", displayedHead: "def", acknowledged: false))
    #expect(!ReviewGate.canApprove(reviewedHead: "abc", displayedHead: nil, acknowledged: false))
    #expect(ReviewGate.canApprove(reviewedHead: "abc", displayedHead: "def", acknowledged: true))
    #expect(ReviewGate.short("0123456789abcdef") == "01234567")
}
