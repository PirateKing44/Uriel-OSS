import Foundation
import Testing
@testable import CommandCenterCore

@Test func annotateResponseDecodesAndFlagsNewAndTooNewModels() throws {
    let json = """
    {"models":[{"slug":"opus","isLegacy":false,"isDefault":true,"badgeNew":true},{"slug":"haiku","isLegacy":true,"isDefault":false,"badgeNew":false}],
     "updateRequiredModels":[{"slug":"sonnet-5","name":"Sonnet 5","badgeNew":true,"minVersion":"2.1.0"}],
     "installedVersion":"2.0.0","compatibility":null,"upgradeMessage":null}
    """
    let hints = try JSONDecoder().decode(ModelManifestHints.self, from: Data(json.utf8))
    #expect(hints.newSlugs == ["opus"])
    #expect(hints.needsNewerCLI(slug: "sonnet-5") == "needs a newer CLI (v2.1.0+)")
    #expect(hints.needsNewerCLI(slug: "opus") == nil)
    #expect(hints.installedVersion == "2.0.0")
}

@Test func driversCoverOnlyClaudeAndCodex() {
    #expect(ModelManifest.driver(forBackend: "claude") == "claudeAgent")
    #expect(ModelManifest.driver(forBackend: "Codex") == "codex")
    #expect(ModelManifest.driver(forBackend: "gemini") == nil)
    #expect(ModelManifest.driver(forBackend: nil) == nil)
}

@Test func versionsCompareNumerically() {
    #expect(ModelManifest.compareVersions("2.10.0", "2.9.9") == 1)
    #expect(ModelManifest.compareVersions("v1.2", "1.2.0") == 0)
    #expect(ModelManifest.compareVersions("1.0.0-beta", "1.0.1") == -1)
}

@Test func updateNoticeNamesModelsAtTheHighestVersion() {
    func model(_ name: String, _ version: String) -> UpdateRequiredModel { .init(slug: name, name: name, minVersion: version) }
    #expect(ModelManifest.updateNotice([]) == nil)
    #expect(ModelManifest.updateNotice([model("A", "1.9.0")]) == "Update the CLI on your host Mac to v1.9.0 or newer to use A.")
    #expect(ModelManifest.updateNotice([model("A", "1.9.0"), model("B", "1.10.0")])?.contains("v1.10.0 or newer to use A and B") == true)
    #expect(ModelManifest.updateNotice([model("A", "1"), model("B", "2"), model("C", "1")])?.hasSuffix("use A, B, and C.") == true)
}
