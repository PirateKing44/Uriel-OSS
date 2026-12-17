import Foundation
import Testing
@testable import CommandCenterCore

private let utc = TimeZone(identifier: "UTC")!
private func date(_ iso: String) -> Date { parseDate(iso)! }

private func tokens(_ input: Int = 0, cached: Int = 0, write: Int = 0, output: Int = 0) -> UsageTokenTotals {
    UsageTokenTotals(uncachedInputTokens: input, cachedInputTokens: cached, cacheCreationTokens: write, outputTokens: output, reasoningTokens: output / 2)
}

struct UsageFormatTests {
    @Test func tokensAbbreviateWithTrimmedDigits() {
        #expect(UsageFormat.tokens(0) == "0")
        #expect(UsageFormat.tokens(980) == "980")
        #expect(UsageFormat.tokens(1_500) == "1.5K")
        #expect(UsageFormat.tokens(12_000) == "12K")
        #expect(UsageFormat.tokens(123_456) == "123K")
        #expect(UsageFormat.tokens(2_500_000) == "2.5M")
        #expect(UsageFormat.tokens(3_200_000_000) == "3.2B")
        #expect(UsageFormat.tokens(1_000_000_000_000) == "1T")
        #expect(UsageFormat.tokens(-2_000) == "-2K")
    }

    @Test func moneyCountsAndPercents() {
        #expect(UsageFormat.usd(1234.5) == "$1,234.50")
        #expect(UsageFormat.usd(0) == "$0.00")
        #expect(UsageFormat.count(1234.6) == "1,235")
        #expect(UsageFormat.percent(0.5) == "50.0%")
        #expect(UsageFormat.percent(0.0001) == "<0.1%")
        #expect(UsageFormat.percent(0) == "0.0%")
        #expect(UsageFormat.percent(0.456, digits: 0) == "46%")
    }

    @Test func sevenDayWindowEndsTodayInTheViewersZone() {
        // 23:30 UTC on 11 Nov is already 12 Nov in Auckland.
        let now = date("2026-11-11T23:30:00Z")
        let utcWindow = UsageFormat.makeWindow(range: .week, now: now, timeZone: utc)
        #expect(utcWindow.untilDay == "2026-11-11")
        #expect(utcWindow.sinceDay == "2026-11-05")
        #expect(utcWindow.resolution == "day")
        let auckland = UsageFormat.makeWindow(range: .week, now: now, timeZone: TimeZone(identifier: "Pacific/Auckland")!)
        #expect(auckland.untilDay == "2026-11-12")
        #expect(auckland.timeZone == "Pacific/Auckland")
    }

    @Test func dayWindowCrossesMonthAndYearBoundaries() {
        let w = UsageFormat.makeWindow(range: .month, now: date("2027-01-10T12:00:00Z"), timeZone: utc)
        #expect(w.sinceDay == "2026-12-12")
        #expect(UsageFormat.makeWindow(range: .day, now: date("2026-11-11T12:00:00Z"), timeZone: utc).resolution == "hour")
    }

    @Test func twentyFourHourWindowIsHourlyWithRoundedMinutes() {
        let w = UsageFormat.makeWindow(range: .day, now: date("2026-11-11T10:15:42Z"), timeZone: utc)
        #expect(w.resolution == "hour")
        #expect(w.untilTime == "2026-11-11T10:15:00.000Z")
        #expect(w.sinceTime == "2026-11-10T10:15:00.000Z")
        #expect(w.sinceDay == "2026-11-10")
        #expect(w.untilDay == "2026-11-11")
    }

    @Test func requestBodyOmitsHourFieldsForDays() throws {
        let w = UsageFormat.makeWindow(range: .week, now: date("2026-11-11T12:00:00Z"), timeZone: utc)
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(w)) as! [String: Any]
        #expect(Set(json.keys) == ["sinceDay", "untilDay", "timeZone", "resolution"])
    }

    @Test func malformedWarningsAreMergedAndNotDuplicated() {
        let fp = UsageSourceFingerprint(provider: .codex)
        let warning = UsageFormat.malformedWarning(3)
        let sources = [
            UsageSource(fingerprint: fp, status: "partial", malformedRecords: 3, message: "Could not read a.jsonl. \(warning)"),
            UsageSource(fingerprint: fp, status: "partial", malformedRecords: 3, message: "Could not read a.jsonl. \(warning)"),
            UsageSource(fingerprint: .init(provider: .claude), status: "ok", malformedRecords: 9, message: "ignored"),
        ]
        #expect(UsageFormat.sourceMessages(sources) == ["Could not read a.jsonl.", warning])
        #expect(UsageFormat.sourceMessages([UsageSource(fingerprint: fp, status: "missing")]).isEmpty)
    }

    @Test func contractMismatchNamesWhichSideIsOld() {
        #expect(UsageFormat.contractMismatchMessage(version: 6) == nil)
        #expect(UsageFormat.contractMismatchMessage(version: 3)?.contains("older server") == true)
        #expect(UsageFormat.contractMismatchMessage(version: 7)?.contains("app is older") == true)
    }
}

struct UsageAggregateTests {
    private func summary(buckets: [UsageBucket], sources: [UsageSource], version: Int = 6) -> UsageSummary {
        UsageSummary(contractVersion: version, buckets: buckets, sources: sources)
    }
    private let codex = UsageSource(fingerprint: .init(provider: .codex), status: "ok", distinctSessions: 4)
    private let claude = UsageSource(fingerprint: .init(provider: .claude), status: "ok", distinctSessions: 2)

    @Test func totalsCacheSavingsAndSessionsAddUp() {
        let totals = UsageTotals.aggregate(summary(buckets: [
            UsageBucket(model: "gpt-5", totals: tokens(100, cached: 300, write: 0, output: 50), costUsd: 1.5, cacheSavingsUsd: 0.4, records: 2),
            UsageBucket(day: "2026-11-02", model: "gpt-5", totals: tokens(10, cached: 0, output: 5), costUsd: 0.25, cacheSavingsUsd: 0.1, records: 1),
            UsageBucket(provider: .claude, model: "opus", totals: tokens(1000, write: 200, output: 100), costUsd: 3, records: 1),
        ], sources: [codex, claude]))
        #expect(totals.costUsd == 4.75)
        #expect(totals.cacheSavingsUsd == 0.5)
        #expect(totals.sessions == 6)
        #expect(totals.records == 4)
        // Reasoning tokens are inside output and never added again.
        #expect(totals.totalTokens == 100 + 300 + 50 + 10 + 5 + 1000 + 200 + 100)
        #expect(totals.models.map(\.model) == ["opus", "gpt-5"])
        #expect(abs(totals.models[0].costShare - 3 / 4.75) < 1e-9)
    }

    @Test func missingSourcesAreNotCounted() {
        let missingClaude = UsageSource(fingerprint: .init(provider: .claude), status: "missing")
        let totals = UsageTotals.aggregate(summary(buckets: [
            UsageBucket(provider: .claude, model: "opus", costUsd: 9),
            UsageBucket(provider: .codex, model: "gpt-5", costUsd: 1),
        ], sources: [codex, missingClaude]))
        #expect(totals.costUsd == 1)
        #expect(totals.sessions == 4)
    }

    @Test func bucketsWithASourcePathNeedThatExactSource() {
        let totals = UsageTotals.aggregate(summary(buckets: [
            UsageBucket(model: "a", sourcePath: "/home", costUsd: 1),
            UsageBucket(model: "a", sourcePath: "/elsewhere", costUsd: 100),
        ], sources: [codex]))
        #expect(totals.costUsd == 1)
    }

    @Test func incompatibleContractIsExcluded() {
        let b = [UsageBucket(model: "a", costUsd: 5)]
        #expect(UsageTotals.aggregate(summary(buckets: b, sources: [codex], version: 3)).costUsd == 0)
        #expect(UsageTotals.aggregate(summary(buckets: b, sources: [codex], version: 7)).costUsd == 0)
        #expect(UsageTotals.aggregate(summary(buckets: b, sources: [codex], version: 4)).costUsd == 5)
    }

    @Test func unpricedModelsHaveNoCostShareAndCostPerMillionIgnoresThem() {
        let totals = UsageTotals.aggregate(summary(buckets: [
            UsageBucket(model: "known", totals: tokens(1_000_000), costUsd: 2, records: 1),
            UsageBucket(model: "mystery", totals: tokens(500_000), costUsd: 0, costSource: "unpriced", records: 2, unpricedRecords: 2),
            UsageBucket(day: "2026-11-02", model: "half", totals: tokens(1_000_000), costUsd: 1, records: 2, unpricedRecords: 1),
        ], sources: [codex]))
        let mystery = totals.models.first { $0.model == "mystery" }!
        #expect(mystery.isCostUnknown)
        #expect(mystery.share(byCost: true) == nil)
        #expect(mystery.costPerMillionTokens == nil)
        #expect(mystery.share(byCost: false) != nil)
        let known = totals.models.first { $0.model == "known" }!
        #expect(known.costPerMillionTokens == 2)
        // Half the "half" model's tokens were unpriced: $1 over 500k priced tokens.
        let half = totals.models.first { $0.model == "half" }!
        #expect(!half.isCostUnknown)
        #expect(half.costPerMillionTokens == 2)
        #expect(abs(totals.unpricedShare - 3.0 / 5.0) < 1e-9)
    }

    @Test func cacheHitRateCountsWritesAsMisses() {
        let totals = UsageTotals.aggregate(summary(buckets: [
            UsageBucket(model: "m", totals: tokens(100, cached: 600, write: 300, output: 999), costUsd: 1),
            UsageBucket(model: "noinput", totals: tokens(0, output: 5), costUsd: 1),
        ], sources: [codex]))
        #expect(totals.models.first { $0.model == "m" }!.cacheHitRate == 0.6)
        #expect(totals.models.first { $0.model == "noinput" }!.cacheHitRate == nil)
    }

    @Test func modelsSortByTokensForTheTableAndByCostInTheTotals() {
        let totals = UsageTotals.aggregate(summary(buckets: [
            UsageBucket(model: "cheap-big", totals: tokens(9_000), costUsd: 1),
            UsageBucket(model: "dear-small", totals: tokens(10), costUsd: 50),
        ], sources: [codex]))
        #expect(totals.models.map(\.model) == ["dear-small", "cheap-big"])
        #expect(totals.modelsByTokens.map(\.model) == ["cheap-big", "dear-small"])
    }

    @Test func costMixKeepsTheUnsplitRemainderAboveHalfACent() {
        let split = UsageCategoryCost(input: 1, cacheRead: 0.5, cacheWrite: 0, output: 2)
        let totals = UsageTotals.aggregate(summary(buckets: [
            UsageBucket(model: "m", costUsd: 4, categoryCostUsd: split),
            UsageBucket(model: "m2", costUsd: 0.004),
        ], sources: [codex]))
        #expect(abs(totals.unsplitCost - 0.504) < 1e-9)
        #expect(totals.costMix.last?.value == totals.unsplitCost)
        let tiny = UsageTotals.aggregate(summary(buckets: [UsageBucket(model: "m", costUsd: 3.004, categoryCostUsd: split.with(input: 1.004, output: 1.5, cacheRead: 0.5))], sources: [codex]))
        #expect(tiny.costMix.last?.value == 0)
    }

    @Test func decodesTheHostSummaryAndSkipsABrokenBucket() throws {
        let json = """
        {"contractVersion":6,"readAt":"2026-11-11T00:00:00Z","timeZone":"UTC","sinceDay":"2026-11-05","untilDay":"2026-11-11","scanDurationMs":5,
         "buckets":[{"day":"2026-11-05","provider":"codex","model":"gpt-5","totals":{"uncachedInputTokens":1,"cachedInputTokens":2,"cacheCreationTokens":0,"outputTokens":3,"reasoningTokens":1},
           "costUsd":0.5,"cacheSavingsUsd":0.1,"costSource":"modelPriced","records":1,"unpricedRecords":0,"sessions":1},{"day":"x"}],
         "sources":[{"fingerprint":{"hostId":"h","provider":"codex","resolvedHomePath":"/h","volumeId":"v"},"status":"ok","scannedFiles":1,"skippedFiles":0,"malformedRecords":0,"distinctSessions":3,"message":null}],
         "pricing":{"status":"cached","source":"x","fetchedAt":null,"knownModels":12}}
        """
        let s = try JSONDecoder().decode(UsageSummary.self, from: Data(json.utf8))
        #expect(s.buckets.count == 1)
        #expect(UsageTotals.aggregate(s).sessions == 3)
        #expect(s.pricing?.message == "Prices are from the last download (12 models); working offline.")
    }
}

private extension UsageCategoryCost {
    func with(input: Double, output: Double, cacheRead: Double) -> UsageCategoryCost {
        UsageCategoryCost(input: input, cacheRead: cacheRead, cacheWrite: cacheWrite, output: output)
    }
}

struct UsageLimitsTests {
    private let now = date("2026-11-11T12:00:00Z")

    private func window(used: Double, resetsInMinutes: Double?, lengthMinutes: Int? = 300) -> ProviderUsageWindow {
        ProviderUsageWindow(
            id: "w", label: "5 hour", usedPercent: used,
            resetsAt: resetsInMinutes.map { ISO8601DateFormatter().string(from: now.addingTimeInterval($0 * 60)) },
            windowDurationMins: lengthMinutes
        )
    }

    @Test func remainingIsClampedAndRounded() {
        #expect(UsageLimits.remainingPercent(window(used: 42.4, resetsInMinutes: nil)) == 58)
        #expect(UsageLimits.remainingPercent(window(used: 140, resetsInMinutes: nil)) == 0)
        #expect(UsageLimits.remainingPercent(window(used: -5, resetsInMinutes: nil)) == 100)
    }

    @Test func paceComparesUsedToElapsedWithAFivePointBand() {
        // Half of the 300 minute window has passed.
        #expect(UsageLimits.elapsedShare(window(used: 0, resetsInMinutes: 150), now: now) == 0.5)
        #expect(UsageLimits.pace(window(used: 56, resetsInMinutes: 150), now: now) == .ahead)
        #expect(UsageLimits.pace(window(used: 55, resetsInMinutes: 150), now: now) == .on)
        #expect(UsageLimits.pace(window(used: 45, resetsInMinutes: 150), now: now) == .on)
        #expect(UsageLimits.pace(window(used: 44, resetsInMinutes: 150), now: now) == .under)
        #expect(UsageLimits.paceRemainingPercent(window(used: 0, resetsInMinutes: 75), now: now) == 25)
        #expect(UsageLimits.pace(window(used: 90, resetsInMinutes: nil), now: now) == nil)
        #expect(UsageLimits.pace(window(used: 90, resetsInMinutes: 10, lengthMinutes: nil), now: now) == nil)
        #expect(UsageLimits.pace(window(used: 90, resetsInMinutes: 10, lengthMinutes: 0), now: now) == nil)
    }

    @Test func elapsedShareIsClampedWhenResetIsFarOrPast() {
        #expect(UsageLimits.elapsedShare(window(used: 0, resetsInMinutes: 5000), now: now) == 0)
        #expect(UsageLimits.elapsedShare(window(used: 0, resetsInMinutes: -10), now: now) == 1)
    }

    @Test func resetsInReadsLikeTheWeb() {
        #expect(UsageLimits.resetsIn(window(used: 0, resetsInMinutes: 200), now: now) == "resets in 3h 20m")
        #expect(UsageLimits.resetsIn(window(used: 0, resetsInMinutes: 3 * 24 * 60 + 90), now: now) == "resets in 3d 1h")
        #expect(UsageLimits.resetsIn(window(used: 0, resetsInMinutes: 12), now: now) == "resets in 12m")
        #expect(UsageLimits.resetsIn(window(used: 0, resetsInMinutes: 0.5), now: now) == "Resets momentarily")
        #expect(UsageLimits.resetsIn(window(used: 0, resetsInMinutes: -1), now: now) == "resets now")
        #expect(UsageLimits.resetsIn(window(used: 0, resetsInMinutes: nil), now: now) == nil)
        let bad = ProviderUsageWindow(id: "w", label: "x", usedPercent: 1, resetsAt: "tomorrow-ish")
        #expect(UsageLimits.resetsIn(bad, now: now) == nil)
    }

    @Test func claudeUnavailableShowsTheReasonNotAGuess() {
        let unsupported = ProviderUsageLimits(unavailable: .init(reason: "unsupported", message: "API-key accounts have no subscription limits."))
        #expect(UsageLimits.notice(unsupported) == "API-key accounts have no subscription limits.")
        #expect(UsageLimits.notice(.init(unavailable: .init(reason: "unsupported"))) == "This account has no subscription limits.")
        #expect(UsageLimits.notice(.init(unavailable: .init(reason: "probeFailed"))) == "Could not read limits.")
        #expect(UsageLimits.notice(.init()) == "No limits reported.")
        #expect(UsageLimits.notice(.init(windows: [window(used: 10, resetsInMinutes: 10)])) == nil)
    }

    @Test func dateTimeShortUsesTheGivenZoneAndKeepsGarbage() {
        #expect(UsageFormat.dateTimeShort("2026-11-12T15:00:00Z", timeZone: utc) == "Nov 12, 3 PM")
        #expect(UsageFormat.dateTimeShort("garbage", timeZone: utc) == "garbage")
    }

    @Test func decodesLimitsWithCodexWindowsAndClaudeUnavailable() throws {
        let json = """
        {"providers":[
         {"provider":"codex","label":"Codex","limits":{"checkedAt":"2026-11-11T12:00:00Z","windows":[
           {"id":"primary","kind":"session","label":"5 hour","usedPercent":12.5,"resetsAt":"2026-11-11T15:00:00Z","windowDurationMins":300},
           {"id":"secondary","kind":"weekly","label":"Weekly","usedPercent":40,"resetsAt":"2026-11-15T00:00:00Z","windowDurationMins":10080},
           {"broken":true}],
          "resetCredits":{"availableCount":2,"nextExpiresAt":"2026-12-01T00:00:00Z"}}},
         {"provider":"claude","label":"Claude","limits":{"checkedAt":"2026-11-11T12:00:00Z","windows":[],"unavailable":{"reason":"unsupported","message":"No subscription limits."}}},
         {"provider":"other","label":"New","limits":{"windows":[]}}]}
        """
        let r = try JSONDecoder().decode(UsageLimitsResponse.self, from: Data(json.utf8))
        #expect(r.providers.map(\.provider) == [.codex, .claude])
        #expect(r.providers[0].limits.windows.count == 2)
        #expect(r.providers[0].limits.resetCredits?.availableCount == 2)
        #expect(UsageLimits.notice(r.providers[1].limits) == "No subscription limits.")
    }
}
