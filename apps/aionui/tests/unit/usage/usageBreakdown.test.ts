/**
 * Ported from T3 Code (MIT, © 2026 T3 Tools Inc.), commit
 * `dc7270581800518b9d7d4db6c8e13852067c8c2d`: `apps/web/src/components/usage/usageBreakdown.test.ts`.
 */
import type { ModelTotals } from '@renderer/pages/usage/logic/usageMerge';
import { describe, expect, it } from 'vitest';

import { cacheHitRate, costPerMillionTokens } from '@renderer/pages/usage/logic/usageBreakdown';

const model = (
  name: string,
  totalTokens: number,
  costUsd: number,
  overrides: Partial<ModelTotals> = {}
): ModelTotals => ({
  model: name,
  provider: 'codex',
  costUsd,
  totalTokens,
  tokens: {
    uncachedInputTokens: totalTokens,
    cachedInputTokens: 0,
    cacheCreationTokens: 0,
    outputTokens: 0,
    reasoningTokens: 0,
  },
  records: 1,
  unpricedRecords: 0,
  unpricedTokens: 0,
  costShare: 0,
  tokenShare: 0,
  ...overrides,
});

describe('model rates', () => {
  it('counts cache writes as misses and leaves unpriced tokens out of $/1M', () => {
    const mixed = model('mixed', 4_000_000, 6, {
      tokens: {
        uncachedInputTokens: 1_000_000,
        cachedInputTokens: 1_000_000,
        cacheCreationTokens: 2_000_000,
        outputTokens: 0,
        reasoningTokens: 0,
      },
      records: 4,
      unpricedRecords: 1,
      unpricedTokens: 1_000_000,
    });

    expect(cacheHitRate(mixed)).toBe(0.25);
    expect(costPerMillionTokens(mixed)).toBe(2);
    expect(costPerMillionTokens({ ...mixed, unpricedRecords: 4 })).toBeNull();
  });
});
