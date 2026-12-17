import Testing
@testable import CommandCenterCore

@Test func replacesUpstreamProductNamesInDisplayedText() {
    #expect(ProductBranding.display("AionUI") == "Uriel")
    #expect(ProductBranding.display("Aion CLI") == "Uriel")
    #expect(ProductBranding.display("Uriel CLI") == "Uriel")
    #expect(ProductBranding.display("Aionrs") == "Uriel CLI")
    #expect(ProductBranding.display("AionCore status") == "Uriel Core status")
}

@Test func replacesUpstreamProductNamesWithoutDependingOnCase() {
    #expect(ProductBranding.display("aion ui and AION CORE") == "Uriel and Uriel Core")
}

@Test func leavesUnrelatedTextUntouched() {
    #expect(ProductBranding.display("Codex and Claude") == "Codex and Claude")
}

@Test func brandsAngelAndCodeToolLabels() {
    #expect(ProductBranding.display("Uriel Buttler") == "Uriel Angel")
    #expect(ProductBranding.display("AionUi Butler") == "Uriel Angel")
    #expect(ProductBranding.display("mcp__aionui-browser__execute_code") == "mcp__Uriel-browser__execute_code")
}
