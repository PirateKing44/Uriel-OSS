/**
 * Usage contract as the aioncore `/api/usage/*` endpoints return it.
 *
 * Adapted from T3 Code (MIT, © 2026 T3 Tools Inc.), commit
 * `dc7270581800518b9d7d4db6c8e13852067c8c2d`: `packages/contracts/src/usage.ts` and
 * `providerUsageLimits.ts`. Plain TypeScript types replace the Effect schemas; the Rust types
 * in `aionui-api-types/src/usage.rs` are the source of truth. Only Claude and Codex exist.
 */

export const USAGE_CONTRACT_VERSION = 6;
export const USAGE_MERGE_COMPATIBLE_SINCE = 4;

export type UsageProviderKind = 'claude' | 'codex';
export type UsageResolution = 'day' | 'hour';
export type UsageCostSource = 'providerReported' | 'modelPriced' | 'unpriced';

export type UsageTokenTotals = {
  uncachedInputTokens: number;
  cachedInputTokens: number;
  cacheCreationTokens: number;
  outputTokens: number;
  reasoningTokens: number;
};

export type UsageCategoryCost = { input: number; cacheRead: number; cacheWrite: number; output: number };

export type UsageBucket = {
  day: string;
  hourStart?: string;
  provider: UsageProviderKind;
  model: string;
  sourcePath?: string;
  totals: UsageTokenTotals;
  costUsd: number;
  cacheSavingsUsd: number;
  categoryCostUsd?: UsageCategoryCost;
  fastCostUsd?: number;
  ultrafastCostUsd?: number;
  speedPremiumUsd?: number;
  costSource: UsageCostSource;
  records: number;
  unpricedRecords: number;
  sessions: number;
};

export type UsageSourceFingerprint = {
  hostId: string;
  provider: UsageProviderKind;
  resolvedHomePath: string;
  volumeId: string;
};

export type UsageSource = {
  fingerprint: UsageSourceFingerprint;
  status: 'ok' | 'missing' | 'partial' | 'failed';
  scannedFiles: number;
  skippedFiles: number;
  malformedRecords: number;
  distinctSessions: number;
  message: string | null;
  refreshing?: true;
};

export type UsagePricing = {
  status: 'fresh' | 'cached' | 'unavailable';
  source: string;
  fetchedAt: string | null;
  knownModels: number;
};

export type UsageModelSelector = { provider?: string; model: string };
export type UsageModelFilter = { include?: UsageModelSelector[]; exclude?: UsageModelSelector[] };

export type UsageSummaryInput = {
  sinceDay: string;
  untilDay: string;
  timeZone: string;
  resolution?: UsageResolution;
  sinceTime?: string;
  untilTime?: string;
  modelFilter?: UsageModelFilter;
};

export type UsageSummary = {
  contractVersion: number;
  readAt: string;
  timeZone: string;
  sinceDay: string;
  untilDay: string;
  buckets: UsageBucket[];
  sources: UsageSource[];
  pricing: UsagePricing;
  scanDurationMs: number;
  modelFilter?: UsageModelFilter;
};

/** Omitted cache rates use the input rate. */
export type UsageModelPriceOverride = {
  inputCostPerMillionTokens: number;
  outputCostPerMillionTokens: number;
  cacheReadCostPerMillionTokens?: number;
  cacheWriteCostPerMillionTokens?: number;
};

export type UsageSettings = {
  priceOverrides: Record<string, UsageModelPriceOverride>;
  modelAliases: Record<string, string>;
};

/** A `null` value removes the entry. */
export type UsageSettingsPatch = {
  priceOverrides?: Record<string, UsageModelPriceOverride | null>;
  modelAliases?: Record<string, string | null>;
};

export type ProviderUsageWindow = {
  id: string;
  kind: 'session' | 'weekly' | 'monthly' | 'other';
  label: string;
  usedPercent: number;
  resetsAt?: string;
  windowDurationMins?: number;
};

export type ProviderUsageLimits = {
  checkedAt: string;
  windows: ProviderUsageWindow[];
  resetCredits?: { availableCount: number; nextExpiresAt?: string };
  unavailable?: { reason: 'unsupported' | 'probeFailed'; message?: string };
};

export type ProviderUsageLimitsEntry = { provider: UsageProviderKind; label: string; limits: ProviderUsageLimits };
export type UsageLimitsResponse = { providers: ProviderUsageLimitsEntry[] };
