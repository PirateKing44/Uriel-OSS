// Usage and limits, read-only: totals, cache savings, API-equivalent cost, a
// per-model breakdown and the provider limit windows. The maths is in
// CommandCenterCore (`UsageTotals`, `UsageLimits`, `UsageFormat`).
//
// Mirrors the web's `renderer/pages/usage/` (ported from T3 Code, MIT, commit
// dc7270581800518b9d7d4db6c8e13852067c8c2d, `apps/web/src/components/usage/`)
// via Uriel web port `apps/aionui/packages/desktop/src/renderer/pages/usage/`.
// Custom prices (`/api/usage/settings`) stay web-only.
import CommandCenterCore
import SwiftUI

@MainActor
@Observable
final class UsageModel {
    private(set) var summary: UsageSummary?
    private(set) var totals = UsageTotals()
    private(set) var limits: [ProviderUsageLimitsEntry] = []
    private(set) var loadingSummary = false
    private(set) var loadingLimits = false
    private(set) var summaryFailed = false
    private(set) var limitsFailed = false
    private var summaryTask: Task<Void, Never>?

    func loadSummary(range: UsageRange, client: CommandCenterAPIClient?) async {
        guard let client else { return }
        loadingSummary = true
        summaryFailed = false
        defer { loadingSummary = false }
        do {
            let result = try await client.usageSummary(UsageFormat.makeWindow(range: range))
            guard !Task.isCancelled else { return }
            summary = result
            totals = UsageTotals.aggregate(result)
        } catch {
            if !Task.isCancelled { summaryFailed = true }
        }
    }

    func loadLimits(client: CommandCenterAPIClient?) async {
        guard let client else { return }
        loadingLimits = true
        limitsFailed = false
        defer { loadingLimits = false }
        do {
            let result = try await client.usageLimits()
            guard !Task.isCancelled else { return }
            limits = result
        } catch {
            if !Task.isCancelled { limitsFailed = true }
        }
    }
}

struct UsageSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var model = UsageModel()
    @State private var tab = Tab.usage
    @State private var range = UsageRange.week

    enum Tab: String, CaseIterable, Identifiable {
        case usage = "Usage", limits = "Limits"
        var id: String { rawValue }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Section", selection: $tab) {
                        ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
                switch tab {
                case .usage: UsageContent(model: model, range: $range)
                case .limits: LimitsContent(model: model)
                }
            }
            .navigationTitle("Usage")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .refreshable {
                switch tab {
                case .usage: await model.loadSummary(range: range, client: app.client)
                case .limits: await model.loadLimits(client: app.client)
                }
            }
            .task(id: range) { await model.loadSummary(range: range, client: app.client) }
            .task { await model.loadLimits(client: app.client) }
        }
    }
}

// MARK: Usage tab

private struct UsageContent: View {
    let model: UsageModel
    @Binding var range: UsageRange

    var body: some View {
        Section {
            Picker("Period", selection: $range) {
                ForEach(UsageRange.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.menu)
            if let pricing = model.summary?.pricing {
                Text(pricing.message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }

        if model.loadingSummary, model.summary == nil {
            Section { ProgressView().frame(maxWidth: .infinity) }
        }
        if model.summaryFailed {
            Section { Label("Could not load usage. Pull down to try again.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
        }
        if let summary = model.summary {
            let warnings = UsageFormat.sourceMessages(summary.sources) + [UsageFormat.contractMismatchMessage(version: summary.contractVersion)].compactMap { $0 }
            if !warnings.isEmpty {
                Section {
                    ForEach(warnings, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange) }
                }
            }
            if model.totals.records == 0, !model.loadingSummary {
                Section { ContentUnavailableView("No Usage", systemImage: "chart.bar", description: Text("No usage found for this period.")) }
                    .listRowBackground(Color.clear)
            } else if model.totals.records > 0 {
                totalsSection
                mixSection("Token mix", segments: model.totals.tokenMix, format: UsageFormat.tokens)
                mixSection("Cost mix", segments: model.totals.costMix, format: UsageFormat.usd)
                modelsSection
            }
        }
        Section {
            Text("Custom model prices are edited on the web (Usage, Custom prices).")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var totalsSection: some View {
        let totals = model.totals
        return Section {
            Grid(horizontalSpacing: 12, verticalSpacing: 12) {
                GridRow {
                    stat("API-equivalent cost", UsageFormat.usd(totals.costUsd), hint: "What these tokens would cost at API list prices")
                    stat("Tokens", UsageFormat.tokens(Double(totals.totalTokens)))
                }
                GridRow {
                    stat("Cache savings", UsageFormat.usd(totals.cacheSavingsUsd))
                    stat("Sessions", "\(totals.sessions)")
                }
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
            .listRowBackground(Color.clear)
        }
    }

    private func stat(_ label: String, _ value: String, hint: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.semibold)).minimumScaleFactor(0.7).lineLimit(1)
            if let hint { Text(hint).font(.caption2).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func mixSection(_ title: String, segments: [UsageShareSegment], format: @escaping (Double) -> String) -> some View {
        let visible = segments.filter { $0.value > 0 }
        let total = visible.reduce(0) { $0 + $1.value }
        return Group {
            if total > 0 {
                Section(title) {
                    ShareBar(segments: visible, total: total)
                    ForEach(Array(visible.enumerated()), id: \.offset) { index, segment in
                        HStack {
                            Circle().fill(ShareBar.color(index)).frame(width: 9, height: 9).accessibilityHidden(true)
                            Text(segment.label)
                            Spacer()
                            Text(format(segment.value)).foregroundStyle(.secondary)
                            Text(UsageFormat.percent(segment.value / total))
                                .foregroundStyle(.secondary)
                                .frame(width: 58, alignment: .trailing)
                        }
                        .font(.footnote)
                    }
                }
            }
        }
    }

    private var modelsSection: some View {
        Section("Models") {
            ForEach(model.totals.modelsByTokens) { item in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(item.model).font(.subheadline.weight(.medium)).lineLimit(2)
                        Text(item.provider.title)
                            .font(.caption2)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(.quaternary, in: Capsule())
                        Spacer()
                        Text(item.isCostUnknown ? "No price" : UsageFormat.usd(item.costUsd))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(item.isCostUnknown ? Color.secondary : .primary)
                    }
                    HStack(spacing: 12) {
                        Text("\(UsageFormat.tokens(Double(item.totalTokens))) tokens")
                        Text("Cache hit \(item.cacheHitRate.map { UsageFormat.percent($0, digits: 0) } ?? "—")")
                        Text("Share \(item.share(byCost: false).map { UsageFormat.percent($0) } ?? "—")")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
                .accessibilityElement(children: .combine)
            }
        }
    }
}

private struct ShareBar: View {
    let segments: [UsageShareSegment]
    let total: Double

    /// Distinct but quiet: the accent for the first, then system tints that adapt to Dark Mode.
    static func color(_ index: Int) -> Color {
        [Brand.accent, .blue, .teal, .indigo, .gray][index % 5]
    }

    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: 1) {
                ForEach(Array(segments.enumerated()), id: \.offset) { index, segment in
                    Rectangle()
                        .fill(Self.color(index))
                        .frame(width: max(2, geometry.size.width * segment.value / total))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        }
        .frame(height: 8)
        .accessibilityHidden(true)
    }
}

// MARK: Limits tab

private struct LimitsContent: View {
    let model: UsageModel

    var body: some View {
        Section {
            Text("Remaining quota in each window.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        if model.loadingLimits, model.limits.isEmpty {
            Section { ProgressView().frame(maxWidth: .infinity) }
        }
        if model.limitsFailed {
            Section { Label("Could not load limits. Pull down to try again.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
        }
        ForEach(model.limits) { entry in
            Section(entry.label) {
                if let notice = UsageLimits.notice(entry.limits), entry.limits.windows.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Not available").font(.subheadline.weight(.medium))
                        Text(notice).font(.footnote).foregroundStyle(.secondary)
                    }
                } else {
                    ForEach(entry.limits.windows) { LimitWindowRow(window: $0) }
                    if let credits = entry.limits.resetCredits {
                        Text(creditsText(credits))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func creditsText(_ credits: ProviderResetCredits) -> String {
        var text = "\(credits.availableCount) reset credit(s) available"
        if let next = credits.nextExpiresAt { text += " · next expires \(UsageFormat.dateTimeShort(next))" }
        return text
    }
}

private struct LimitWindowRow: View {
    let window: ProviderUsageWindow

    var body: some View {
        let now = Date()
        let remaining = UsageLimits.remainingPercent(window)
        let pace = UsageLimits.pace(window, now: now)
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(window.label).font(.subheadline.weight(.medium))
                Spacer()
                Text("\(remaining)% left").font(.footnote).foregroundStyle(.secondary)
            }
            ProgressView(value: Double(remaining), total: 100)
                .tint(remaining <= 10 ? .red : remaining <= 30 ? .orange : Brand.accent)
            HStack(spacing: 8) {
                if let resets = UsageLimits.resetsIn(window, now: now) { Text(resets) }
                if let at = window.resetsAt { Text("(\(UsageFormat.dateTimeShort(at)))") }
                if let pace {
                    Text(pace.title)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .foregroundStyle(pace == .ahead ? Color.red : pace == .under ? .green : .secondary)
                        .background((pace == .ahead ? Color.red : pace == .under ? .green : .gray).opacity(0.15), in: Capsule())
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}
