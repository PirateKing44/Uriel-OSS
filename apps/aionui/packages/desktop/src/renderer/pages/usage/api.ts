/**
 * HTTP access to aioncore's `/api/usage/*` routes. Bodies and responses are camelCase, as the
 * Rust contract (`aionui-api-types/src/usage.rs`) defines them.
 */
import { httpGet, httpPatch, httpPost } from '@/common/adapter/httpBridge';
import type {
  UsageLimitsResponse,
  UsageSettings,
  UsageSettingsPatch,
  UsageSummary,
  UsageSummaryInput,
} from './logic/types';

export const usageApi = {
  summary: httpPost<UsageSummary, UsageSummaryInput>('/api/usage/summary'),
  limits: httpGet<UsageLimitsResponse>('/api/usage/limits'),
  settings: httpGet<UsageSettings>('/api/usage/settings'),
  patchSettings: httpPatch<UsageSettings, UsageSettingsPatch>('/api/usage/settings'),
};
