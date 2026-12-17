/**
 * Adapted from T3 Code (MIT, © 2026 T3 Tools Inc.), commit
 * `dc7270581800518b9d7d4db6c8e13852067c8c2d`: `apps/web/src/components/usage/usagePriceTargets.ts`.
 * Upstream writes prices to several environments; Uriel has one host, so the multi-environment
 * `writeUsagePrices` is replaced by `buildUsageSettingsPatch`, which turns the same
 * `UsagePriceChange` list into one `/api/usage/settings` patch.
 */
import type { UsageModelPriceOverride, UsageSettingsPatch } from './types';

export type UsagePriceTarget = {
  readonly label: string;
  readonly prices: Readonly<Record<string, UsageModelPriceOverride>> | null;
  readonly aliases: Readonly<Record<string, string>> | null;
  readonly unavailable: string | null;
};

/** `null` removes the model's custom price or mapping. */
export type UsagePriceChange =
  | { readonly model: string; readonly price: UsageModelPriceOverride | null }
  | { readonly model: string; readonly alias: string | null };

export function buildUsageSettingsPatch(changes: readonly UsagePriceChange[]): UsageSettingsPatch {
  const prices = changes.flatMap((change) => ('price' in change ? [[change.model, change.price] as const] : []));
  const aliases = changes.flatMap((change) => ('alias' in change ? [[change.model, change.alias] as const] : []));
  return {
    ...(prices.length > 0 ? { priceOverrides: Object.fromEntries(prices) } : {}),
    ...(aliases.length > 0 ? { modelAliases: Object.fromEntries(aliases) } : {}),
  };
}
