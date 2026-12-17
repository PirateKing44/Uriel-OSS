// Usage and limits: the wire types of `/api/usage/summary` and
// `/api/usage/limits`, the aggregation the Usage screen shows (totals, cache
// savings, API-equivalent cost, per-model breakdown) and the Limits maths
// (remaining quota, pace, resets-in).
//
// Ported from T3 Code (MIT, © 2026 T3 Tools Inc.), commit
// dc7270581800518b9d7d4db6c8e13852067c8c2d:
// `packages/shared/src/usageFormat.ts`, `usageMerge.ts`, `usageLimits.ts` and
// `apps/web/src/components/usage/usageBreakdown.ts`, via Uriel web port
// `apps/aionui/packages/desktop/src/renderer/pages/usage/logic/`
// (`usageFormat.ts`, `usageMerge.ts`, `usageLimits.ts`, `usageBreakdown.ts`,
// `types.ts`). The merge is the single-host case only: the phone talks to one
// host Mac, so the multi-environment claiming of duplicate sources is dropped.
import Foundation

// MARK: Wire types

public let usageContractVersion = 6
public let usageMergeCompatibleSince = 4

public enum UsageProviderKind: String, Codable, Sendable, Equatable, Hashable {
    case claude, codex

    public var title: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        }
    }
}

public struct UsageTokenTotals: Codable, Sendable, Equatable {
    public var uncachedInputTokens = 0
    public var cachedInputTokens = 0
    public var cacheCreationTokens = 0
    public var outputTokens = 0
    public var reasoningTokens = 0

    public init(uncachedInputTokens: Int = 0, cachedInputTokens: Int = 0, cacheCreationTokens: Int = 0, outputTokens: Int = 0, reasoningTokens: Int = 0) {
        self.uncachedInputTokens = uncachedInputTokens
        self.cachedInputTokens = cachedInputTokens
        self.cacheCreationTokens = cacheCreationTokens
        self.outputTokens = outputTokens
        self.reasoningTokens = reasoningTokens
    }
}

public struct UsageCategoryCost: Codable, Sendable, Equatable {
    public let input: Double
    public let cacheRead: Double
    public let cacheWrite: Double
    public let output: Double

    public init(input: Double = 0, cacheRead: Double = 0, cacheWrite: Double = 0, output: Double = 0) {
        self.input = input
        self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite
        self.output = output
    }
}

public struct UsageBucket: Codable, Sendable, Equatable {
    public let day: String
    public let hourStart: String?
    public let provider: UsageProviderKind
    public let model: String
    public let sourcePath: String?
    public let totals: UsageTokenTotals
    public let costUsd: Double
    public let cacheSavingsUsd: Double
    public let categoryCostUsd: UsageCategoryCost?
    public let fastCostUsd: Double?
    public let ultrafastCostUsd: Double?
    public let speedPremiumUsd: Double?
    /// `providerReported`, `modelPriced` or `unpriced`.
    public let costSource: String
    public let records: Int
    public let unpricedRecords: Int
    public let sessions: Int

    public init(
        day: String = "2026-11-01", hourStart: String? = nil, provider: UsageProviderKind = .codex, model: String,
        sourcePath: String? = nil, totals: UsageTokenTotals = .init(), costUsd: Double = 0, cacheSavingsUsd: Double = 0,
        categoryCostUsd: UsageCategoryCost? = nil, fastCostUsd: Double? = nil, ultrafastCostUsd: Double? = nil,
        speedPremiumUsd: Double? = nil, costSource: String = "modelPriced", records: Int = 1, unpricedRecords: Int = 0, sessions: Int = 1
    ) {
        self.day = day
        self.hourStart = hourStart
        self.provider = provider
        self.model = model
        self.sourcePath = sourcePath
        self.totals = totals
        self.costUsd = costUsd
        self.cacheSavingsUsd = cacheSavingsUsd
        self.categoryCostUsd = categoryCostUsd
        self.fastCostUsd = fastCostUsd
        self.ultrafastCostUsd = ultrafastCostUsd
        self.speedPremiumUsd = speedPremiumUsd
        self.costSource = costSource
        self.records = records
        self.unpricedRecords = unpricedRecords
        self.sessions = sessions
    }
}

public struct UsageSourceFingerprint: Codable, Sendable, Equatable {
    public let hostId: String
    public let provider: UsageProviderKind
    public let resolvedHomePath: String
    public let volumeId: String

    public init(hostId: String = "h", provider: UsageProviderKind, resolvedHomePath: String = "/home", volumeId: String = "v") {
        self.hostId = hostId
        self.provider = provider
        self.resolvedHomePath = resolvedHomePath
        self.volumeId = volumeId
    }
}

public struct UsageSource: Codable, Sendable, Equatable {
    public let fingerprint: UsageSourceFingerprint
    /// `ok`, `missing`, `partial` or `failed`.
    public let status: String
    public let malformedRecords: Int
    public let distinctSessions: Int
    public let message: String?

    public init(fingerprint: UsageSourceFingerprint, status: String = "ok", malformedRecords: Int = 0, distinctSessions: Int = 0, message: String? = nil) {
        self.fingerprint = fingerprint
        self.status = status
        self.malformedRecords = malformedRecords
        self.distinctSessions = distinctSessions
        self.message = message
    }

    private enum CodingKeys: String, CodingKey { case fingerprint, status, malformedRecords, distinctSessions, message }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        fingerprint = try c.decode(UsageSourceFingerprint.self, forKey: .fingerprint)
        status = try c.decode(String.self, forKey: .status)
        malformedRecords = try c.decodeIfPresent(Int.self, forKey: .malformedRecords) ?? 0
        distinctSessions = try c.decodeIfPresent(Int.self, forKey: .distinctSessions) ?? 0
        message = try c.decodeIfPresent(String.self, forKey: .message)
    }
}

public struct UsagePricing: Codable, Sendable, Equatable {
    /// `fresh`, `cached` or `unavailable`.
    public let status: String
    public let knownModels: Int

    public init(status: String, knownModels: Int) {
        self.status = status
        self.knownModels = knownModels
    }

    /// The web's `usage.pricing.*` strings.
    public var message: String {
        switch status {
        case "fresh": "Prices are current (\(knownModels) models)."
        case "cached": "Prices are from the last download (\(knownModels) models); working offline."
        default: "No price table available. Only custom prices and provider-reported costs are shown."
        }
    }
}

public struct UsageSummary: Codable, Sendable, Equatable {
    public let contractVersion: Int
    public let readAt: String
    public let timeZone: String
    public let buckets: [UsageBucket]
    public let sources: [UsageSource]
    public let pricing: UsagePricing?

    public init(contractVersion: Int = usageContractVersion, readAt: String = "", timeZone: String = "UTC", buckets: [UsageBucket], sources: [UsageSource], pricing: UsagePricing? = nil) {
        self.contractVersion = contractVersion
        self.readAt = readAt
        self.timeZone = timeZone
        self.buckets = buckets
        self.sources = sources
        self.pricing = pricing
    }

    private enum CodingKeys: String, CodingKey { case contractVersion, readAt, timeZone, buckets, sources, pricing }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        contractVersion = try c.decode(Int.self, forKey: .contractVersion)
        readAt = try c.decodeIfPresent(String.self, forKey: .readAt) ?? ""
        timeZone = try c.decodeIfPresent(String.self, forKey: .timeZone) ?? "UTC"
        // One unreadable bucket must not blank the whole screen.
        buckets = (try c.decode([Lossy<UsageBucket>].self, forKey: .buckets)).compactMap(\.value)
        sources = (try c.decodeIfPresent([Lossy<UsageSource>].self, forKey: .sources) ?? []).compactMap(\.value)
        pricing = try c.decodeIfPresent(UsagePricing.self, forKey: .pricing)
    }
}

public struct UsageSummaryInput: Codable, Sendable, Equatable {
    public let sinceDay: String
    public let untilDay: String
    public let timeZone: String
    public let resolution: String
    public let sinceTime: String?
    public let untilTime: String?
}

public struct ProviderUsageWindow: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    /// `session`, `weekly`, `monthly` or `other`.
    public let kind: String
    public let label: String
    public let usedPercent: Double
    public let resetsAt: String?
    public let windowDurationMins: Int?

    public init(id: String, kind: String = "session", label: String, usedPercent: Double, resetsAt: String? = nil, windowDurationMins: Int? = nil) {
        self.id = id
        self.kind = kind
        self.label = label
        self.usedPercent = usedPercent
        self.resetsAt = resetsAt
        self.windowDurationMins = windowDurationMins
    }
}

public struct ProviderResetCredits: Codable, Sendable, Equatable {
    public let availableCount: Int
    public let nextExpiresAt: String?
}

public struct ProviderUsageUnavailable: Codable, Sendable, Equatable {
    /// `unsupported` or `probeFailed`.
    public let reason: String
    public let message: String?

    public init(reason: String, message: String? = nil) {
        self.reason = reason
        self.message = message
    }
}

public struct ProviderUsageLimits: Codable, Sendable, Equatable {
    public let checkedAt: String
    public let windows: [ProviderUsageWindow]
    public let resetCredits: ProviderResetCredits?
    public let unavailable: ProviderUsageUnavailable?

    public init(checkedAt: String = "", windows: [ProviderUsageWindow] = [], resetCredits: ProviderResetCredits? = nil, unavailable: ProviderUsageUnavailable? = nil) {
        self.checkedAt = checkedAt
        self.windows = windows
        self.resetCredits = resetCredits
        self.unavailable = unavailable
    }

    private enum CodingKeys: String, CodingKey { case checkedAt, windows, resetCredits, unavailable }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        checkedAt = try c.decodeIfPresent(String.self, forKey: .checkedAt) ?? ""
        windows = (try c.decodeIfPresent([Lossy<ProviderUsageWindow>].self, forKey: .windows) ?? []).compactMap(\.value)
        resetCredits = try c.decodeIfPresent(ProviderResetCredits.self, forKey: .resetCredits)
        unavailable = try c.decodeIfPresent(ProviderUsageUnavailable.self, forKey: .unavailable)
    }
}

public struct ProviderUsageLimitsEntry: Codable, Sendable, Equatable, Identifiable {
    public let provider: UsageProviderKind
    public let label: String
    public let limits: ProviderUsageLimits

    public var id: UsageProviderKind { provider }

    public init(provider: UsageProviderKind, label: String, limits: ProviderUsageLimits) {
        self.provider = provider
        self.label = label
        self.limits = limits
    }
}

public struct UsageLimitsResponse: Decodable, Sendable, Equatable {
    public let providers: [ProviderUsageLimitsEntry]

    private enum CodingKeys: String, CodingKey { case providers }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        providers = (try c.decode([Lossy<ProviderUsageLimitsEntry>].self, forKey: .providers)).compactMap(\.value)
    }
}

// MARK: Windows

public enum UsageRange: String, CaseIterable, Sendable, Identifiable {
    case day = "24 hours", week = "7 days", month = "30 days", quarter = "90 days"

    public var id: String { rawValue }
    public var days: Int {
        switch self {
        case .day: 1
        case .week: 7
        case .month: 30
        case .quarter: 90
        }
    }
    public var hourly: Bool { self == .day }
}

public enum UsageFormat {
    /// The request body of `POST /api/usage/summary`: calendar days in the viewer's zone, or the
    /// last 24 hours by the hour. Day arithmetic is calendar arithmetic in UTC, as the web does.
    public static func makeWindow(range: UsageRange, now: Date = Date(), timeZone: TimeZone = .current) -> UsageSummaryInput {
        var local = Calendar(identifier: .gregorian)
        local.timeZone = timeZone
        func day(_ date: Date) -> String {
            let c = local.dateComponents([.year, .month, .day], from: date)
            return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 1, c.day ?? 1)
        }
        let untilDay = day(now)
        if range.hourly {
            let untilMs = (now.timeIntervalSince1970 / 60).rounded(.down) * 60
            let until = Date(timeIntervalSince1970: untilMs)
            let since = until.addingTimeInterval(-24 * 3600)
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return UsageSummaryInput(
                sinceDay: day(since), untilDay: day(until), timeZone: timeZone.identifier, resolution: "hour",
                sinceTime: iso.string(from: since), untilTime: iso.string(from: until)
            )
        }
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let parts = untilDay.split(separator: "-").compactMap { Int($0) }
        var components = DateComponents(year: parts[0], month: parts[1], day: parts[2] - (range.days - 1))
        components.timeZone = utc.timeZone
        let start = utc.date(from: components) ?? now
        let s = utc.dateComponents([.year, .month, .day], from: start)
        return UsageSummaryInput(
            sinceDay: String(format: "%04d-%02d-%02d", s.year ?? 0, s.month ?? 1, s.day ?? 1), untilDay: untilDay,
            timeZone: timeZone.identifier, resolution: "day", sinceTime: nil, untilTime: nil
        )
    }

    // MARK: Number formatting

    /// "$1,234.50".
    public static func usd(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.numberStyle = .currency
        formatter.currencyCode = "USD"
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        return formatter.string(from: NSNumber(value: value)) ?? "$0.00"
    }

    /// "1,234".
    public static func count(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 0
        return formatter.string(from: NSNumber(value: value.rounded())) ?? "0"
    }

    /// "980", "1.5K", "12M", "3.2B", "1T".
    public static func tokens(_ value: Double) -> String {
        let abs = Swift.abs(value)
        if abs >= 1e12 { return trim(value / 1e12) + "T" }
        if abs >= 1e9 { return trim(value / 1e9) + "B" }
        if abs >= 1e6 { return trim(value / 1e6) + "M" }
        if abs >= 1e3 { return trim(value / 1e3) + "K" }
        return count(value)
    }

    private static func trim(_ value: Double) -> String {
        let abs = Swift.abs(value)
        let digits = abs >= 100 ? 0 : abs >= 10 ? 1 : 2
        var text = String(format: "%.\(digits)f", value)
        if text.contains(".") {
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
        }
        return text
    }

    /// A share as a percent; a non-zero share under the smallest step reads "<0.1%".
    public static func percent(_ share: Double, digits: Int = 1) -> String {
        let percent = share * 100
        let smallest = pow(10, -Double(digits))
        if percent > 0, percent < smallest { return "<" + String(format: "%.\(digits)f", smallest) + "%" }
        return String(format: "%.\(digits)f", percent) + "%"
    }

    /// "Nov 12, 3 PM" in `timeZone`; the input unchanged when it does not parse.
    public static func dateTimeShort(_ instant: String, timeZone: TimeZone = .current) -> String {
        guard let date = parseDate(instant) else { return instant }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "MMM d, h a"
        return formatter.string(from: date)
    }

    // MARK: Source warnings

    public static func malformedWarning(_ count: Int) -> String {
        "\(count) malformed or inconsistent usage record(s) were skipped; usage may be incomplete."
    }

    /// Warnings worth showing: partial or failed sources' messages, plus one malformed-record total.
    public static func sourceMessages(_ sources: [UsageSource]) -> [String] {
        var messages: [String] = []
        var malformedBySource: [String: Int] = [:]
        for source in sources {
            guard source.status == "partial" || source.status == "failed" || (source.status == "missing" && source.malformedRecords > 0) else { continue }
            var message = source.message
            if source.malformedRecords > 0 {
                let f = source.fingerprint
                let key = [f.hostId, f.provider.rawValue, f.resolvedHomePath, f.volumeId].joined(separator: "\u{0}")
                malformedBySource[key] = max(malformedBySource[key] ?? 0, source.malformedRecords)
                // The host also appends this warning to the message; keep any read failure before it.
                let warning = malformedWarning(source.malformedRecords)
                if let text = message, text.hasSuffix(warning) {
                    message = String(text.dropLast(warning.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            if let message, !message.isEmpty, !messages.contains(message) { messages.append(message) }
        }
        let malformed = malformedBySource.values.reduce(0, +)
        if malformed > 0 {
            let warning = malformedWarning(malformed)
            if !messages.contains(warning) { messages.append(warning) }
        }
        return messages
    }

    public static func contractMismatchMessage(version: Int, expected: Int = usageContractVersion) -> String? {
        if isCompatible(version: version, expected: expected) { return nil }
        return version < expected
            ? "This Mac runs an older server version and is excluded from totals."
            : "This app is older than the server on this Mac; its usage is excluded from totals."
    }

    public static func isCompatible(version: Int, expected: Int = usageContractVersion) -> Bool {
        version >= usageMergeCompatibleSince && version <= expected
    }
}

// MARK: Aggregation

public struct UsageModelTotals: Sendable, Equatable, Identifiable {
    public let model: String
    public let provider: UsageProviderKind
    public var costUsd = 0.0
    public var totalTokens = 0
    public var tokens = UsageTokenTotals()
    public var records = 0
    public var unpricedRecords = 0
    public var unpricedTokens = 0.0
    public var costShare = 0.0
    public var tokenShare = 0.0

    public var id: String { "\(provider.rawValue)/\(model)" }

    /// When every record lacks rates, `costUsd` is unknown and must not be shown as a dollar figure.
    public var isCostUnknown: Bool { records > 0 && unpricedRecords >= records }

    /// Cost share, or nil when the cost is unknown (the token share still exists).
    public func share(byCost: Bool) -> Double? {
        byCost ? (isCostUnknown ? nil : costShare) : tokenShare
    }

    /// Cached input over all input, or nil without input. Cache writes count as misses.
    public var cacheHitRate: Double? {
        let input = tokens.uncachedInputTokens + tokens.cachedInputTokens + tokens.cacheCreationTokens
        return input == 0 ? nil : Double(tokens.cachedInputTokens) / Double(input)
    }

    /// Effective USD per million priced tokens, or nil when none were priced.
    public var costPerMillionTokens: Double? {
        let priced = Double(totalTokens) - unpricedTokens
        return priced <= 0 || isCostUnknown ? nil : costUsd / priced * 1_000_000
    }
}

public struct UsageShareSegment: Sendable, Equatable {
    public let label: String
    public let value: Double
}

public struct UsageTotals: Sendable, Equatable {
    public var costUsd = 0.0
    public var cacheSavingsUsd = 0.0
    public var uncachedInputTokens = 0
    public var cachedInputTokens = 0
    public var cacheCreationTokens = 0
    public var outputTokens = 0
    public var reasoningTokens = 0
    public var records = 0
    public var sessions = 0
    public var models: [UsageModelTotals] = []
    public var categoryCost = UsageCategoryCost()
    /// Cost not attributed to a category (providers that report one total).
    public var unsplitCost = 0.0
    public var providerReportedShare = 0.0
    public var unpricedShare = 0.0

    public init() {}

    /// Reasoning tokens are a subset of output and are not added again.
    public var totalTokens: Int { uncachedInputTokens + cachedInputTokens + cacheCreationTokens + outputTokens }

    public var tokenMix: [UsageShareSegment] {
        [
            .init(label: "Input", value: Double(uncachedInputTokens)),
            .init(label: "Cache read", value: Double(cachedInputTokens)),
            .init(label: "Cache write", value: Double(cacheCreationTokens)),
            .init(label: "Output", value: Double(outputTokens)),
        ]
    }

    public var costMix: [UsageShareSegment] {
        [
            .init(label: "Input", value: categoryCost.input),
            .init(label: "Cache read", value: categoryCost.cacheRead),
            .init(label: "Cache write", value: categoryCost.cacheWrite),
            .init(label: "Output", value: categoryCost.output),
            .init(label: "Other", value: unsplitCost >= 0.005 ? unsplitCost : 0),
        ]
    }

    /// Models by tokens, then cost (the web table's order).
    public var modelsByTokens: [UsageModelTotals] {
        models.sorted { $0.totalTokens != $1.totalTokens ? $0.totalTokens > $1.totalTokens : $0.costUsd > $1.costUsd }
    }

    /// Sums the buckets of sources that exist on the host. A bucket without a source
    /// path counts when its provider has a source; one with a path counts when that
    /// exact source exists. Sessions are distinct sessions per source, because bucket
    /// sums overcount a session spanning days or models. A summary from an
    /// incompatible contract version is not summed.
    public static func aggregate(_ summary: UsageSummary) -> UsageTotals {
        guard UsageFormat.isCompatible(version: summary.contractVersion) else { return UsageTotals() }

        var ownedProviders = Set<UsageProviderKind>()
        var ownedSources = Set<String>()
        var seenFingerprints = Set<String>()
        var sessions = 0
        for status in ["ok", "partial", "failed"] {
            for source in summary.sources where source.status == status {
                let f = source.fingerprint
                guard seenFingerprints.insert([f.hostId, f.provider.rawValue, f.resolvedHomePath, f.volumeId].joined(separator: "\u{0}")).inserted else { continue }
                ownedProviders.insert(f.provider)
                ownedSources.insert("\(f.provider.rawValue)\u{0}\(f.resolvedHomePath)")
                sessions += source.distinctSessions
            }
        }

        var totals = UsageTotals()
        totals.sessions = sessions
        var providerReportedRecords = 0
        var unpricedRecordsTotal = 0
        var models: [String: UsageModelTotals] = [:]
        var order: [String] = []
        var categoryCost = (input: 0.0, cacheRead: 0.0, cacheWrite: 0.0, output: 0.0)

        for bucket in summary.buckets {
            let owned = bucket.sourcePath.map { ownedSources.contains("\(bucket.provider.rawValue)\u{0}\($0)") } ?? ownedProviders.contains(bucket.provider)
            guard owned else { continue }
            let t = bucket.totals
            let tokens = t.uncachedInputTokens + t.cachedInputTokens + t.cacheCreationTokens + t.outputTokens

            totals.costUsd += bucket.costUsd
            totals.cacheSavingsUsd += bucket.cacheSavingsUsd
            totals.uncachedInputTokens += t.uncachedInputTokens
            totals.cachedInputTokens += t.cachedInputTokens
            totals.cacheCreationTokens += t.cacheCreationTokens
            totals.outputTokens += t.outputTokens
            totals.reasoningTokens += t.reasoningTokens
            totals.records += bucket.records
            unpricedRecordsTotal += bucket.unpricedRecords
            if bucket.costSource == "providerReported" { providerReportedRecords += bucket.records }
            if let c = bucket.categoryCostUsd {
                categoryCost.input += c.input
                categoryCost.cacheRead += c.cacheRead
                categoryCost.cacheWrite += c.cacheWrite
                categoryCost.output += c.output
            }

            let key = "\(bucket.provider.rawValue) \(bucket.model)"
            if models[key] == nil {
                models[key] = UsageModelTotals(model: bucket.model, provider: bucket.provider)
                order.append(key)
            }
            models[key]!.costUsd += bucket.costUsd
            models[key]!.totalTokens += tokens
            models[key]!.tokens.uncachedInputTokens += t.uncachedInputTokens
            models[key]!.tokens.cachedInputTokens += t.cachedInputTokens
            models[key]!.tokens.cacheCreationTokens += t.cacheCreationTokens
            models[key]!.tokens.outputTokens += t.outputTokens
            models[key]!.tokens.reasoningTokens += t.reasoningTokens
            models[key]!.records += bucket.records
            models[key]!.unpricedRecords += bucket.unpricedRecords
            if bucket.records > 0 { models[key]!.unpricedTokens += Double(tokens) * Double(bucket.unpricedRecords) / Double(bucket.records) }
        }

        let records = Double(totals.records)
        totals.providerReportedShare = records == 0 ? 0 : Double(providerReportedRecords) / records
        totals.unpricedShare = records == 0 ? 0 : Double(unpricedRecordsTotal) / records
        totals.categoryCost = UsageCategoryCost(input: categoryCost.input, cacheRead: categoryCost.cacheRead, cacheWrite: categoryCost.cacheWrite, output: categoryCost.output)
        totals.unsplitCost = max(0, totals.costUsd - categoryCost.input - categoryCost.cacheRead - categoryCost.cacheWrite - categoryCost.output)
        let grandTokens = totals.totalTokens
        totals.models = order.map { key in
            var model = models[key]!
            model.costShare = totals.costUsd == 0 ? 0 : model.costUsd / totals.costUsd
            model.tokenShare = grandTokens == 0 ? 0 : Double(model.totalTokens) / Double(grandTokens)
            return model
        }.sorted { $0.costUsd != $1.costUsd ? $0.costUsd > $1.costUsd : $0.totalTokens > $1.totalTokens }
        return totals
    }
}

// MARK: Limits

public enum LimitPace: String, Sendable, Equatable {
    case ahead, on, under

    public var title: String {
        switch self {
        case .ahead: "Ahead of pace"
        case .on: "On pace"
        case .under: "Under pace"
        }
    }
}

public enum UsageLimits {
    /// Why a provider shows "Not available" (or nothing to show), or nil when it has windows.
    public static func notice(_ limits: ProviderUsageLimits) -> String? {
        if limits.unavailable?.reason == "unsupported" {
            return limits.unavailable?.message ?? "This account has no subscription limits."
        }
        if limits.unavailable?.reason == "probeFailed" {
            return limits.unavailable?.message ?? "Could not read limits."
        }
        return limits.windows.isEmpty ? "No limits reported." : nil
    }

    /// Percent of quota left, clamped to 0...100.
    public static func remainingPercent(_ window: ProviderUsageWindow) -> Int {
        Int((100 - max(0, min(100, window.usedPercent))).rounded())
    }

    private static func resetDate(_ window: ProviderUsageWindow) -> Date? {
        window.resetsAt.flatMap(parseDate)
    }

    /// How much of the window's length has passed, 0...1; nil without a reset time or length.
    public static func elapsedShare(_ window: ProviderUsageWindow, now: Date) -> Double? {
        guard let resetsAt = resetDate(window), let minutes = window.windowDurationMins else { return nil }
        let length = Double(minutes) * 60
        guard length > 0 else { return nil }
        return max(0, min(1, (length - resetsAt.timeIntervalSince(now)) / length))
    }

    /// Bars show quota remaining, so even pace tracks time remaining.
    public static func paceRemainingPercent(_ window: ProviderUsageWindow, now: Date) -> Int? {
        elapsedShare(window, now: now).map { Int(((1 - $0) * 100).rounded()) }
    }

    public static func pace(_ window: ProviderUsageWindow, now: Date) -> LimitPace? {
        guard let elapsed = elapsedShare(window, now: now) else { return nil }
        let gap = window.usedPercent - elapsed * 100
        if gap > 5 { return .ahead }
        if gap < -5 { return .under }
        return .on
    }

    /// "2d 3h", "4h 5m" or "12m".
    public static func duration(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds) * 1000) / 60_000 // whole minutes, as the web floors
        let days = total / (24 * 60)
        let hours = (total % (24 * 60)) / 60
        let minutes = total % 60
        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return "\(hours)h \(minutes)m" }
        return "\(minutes)m"
    }

    /// "resets in 3h 20m", "Resets momentarily", "resets now"; nil without a reset time.
    public static func resetsIn(_ window: ProviderUsageWindow, now: Date) -> String? {
        guard let resetsAt = resetDate(window) else { return nil }
        let remaining = resetsAt.timeIntervalSince(now)
        if remaining <= 0 { return "resets now" }
        if remaining < 60 { return "Resets momentarily" }
        return "resets in \(duration(remaining))"
    }
}
