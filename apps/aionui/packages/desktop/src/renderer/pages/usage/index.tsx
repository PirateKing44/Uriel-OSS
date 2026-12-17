/**
 * Usage and limits page (`/usage`).
 *
 * Adapted from T3 Code (MIT, © 2026 T3 Tools Inc.), commit
 * `dc7270581800518b9d7d4db6c8e13852067c8c2d`: `apps/web/src/components/usage/UsagePage.tsx`
 * (windows, stat tiles, daily chart, mix bars, model table, price overrides). Rebuilt on Arco
 * and SWR for one local host.
 */
import { Alert, Card, Empty, Radio, Spin } from '@arco-design/web-react';
import React, { useMemo, useState } from 'react';
import { useTranslation } from 'react-i18next';
import useSWR from 'swr';
import SettingsPageHeader from '@renderer/pages/settings/components/SettingsPageHeader';
import { usageApi } from './api';
import UsageDailyChart, { type UsageChartMetric } from './components/UsageDailyChart';
import UsageLimits from './components/UsageLimits';
import UsageModelsTable from './components/UsageModelsTable';
import UsagePriceOverrides from './components/UsagePriceOverrides';
import UsageShareBar from './components/UsageShareBar';
import { USAGE_CONTRACT_VERSION } from './logic/types';
import { costTypeSegments, speedCostSegments, tokenTypeSegments } from './logic/usageBreakdown';
import {
  formatTokens,
  formatUsd,
  formatUsageContractMismatch,
  makeWindow,
  usageSourceMessages,
} from './logic/usageFormat';
import { mergeUsage } from './logic/usageMerge';

type RangeKey = '24h' | '7d' | '30d' | '90d';
const RANGES: Record<RangeKey, { days: number; resolution: 'day' | 'hour' }> = {
  '24h': { days: 1, resolution: 'hour' },
  '7d': { days: 7, resolution: 'day' },
  '30d': { days: 30, resolution: 'day' },
  '90d': { days: 90, resolution: 'day' },
};

const Stat: React.FC<{ label: string; value: string; hint?: string }> = ({ label, value, hint }) => (
  <div className='flex min-w-140px flex-1 flex-col gap-4px rd-12px bg-2 px-16px py-12px'>
    <span className='text-12px text-t-secondary'>{label}</span>
    <span className='text-20px font-semibold text-t-primary'>{value}</span>
    {hint ? <span className='text-11px text-t-secondary'>{hint}</span> : null}
  </div>
);

const UsageTab: React.FC = () => {
  const { t } = useTranslation();
  const [range, setRange] = useState<RangeKey>('7d');
  const [metric, setMetric] = useState<UsageChartMetric>('cost');
  const [seedModel, setSeedModel] = useState<string | undefined>();
  const input = useMemo(() => makeWindow(RANGES[range].days, new Date(), RANGES[range].resolution), [range]);
  const summary = useSWR(['usage-summary', range], () => usageApi.summary.invoke(input), { revalidateOnFocus: false });
  const settings = useSWR('usage-settings', () => usageApi.settings.invoke(), { revalidateOnFocus: false });

  const merged = useMemo(
    () =>
      summary.data
        ? mergeUsage(
            [{ environmentId: 'local', label: t('usage.thisHost'), summary: summary.data }],
            USAGE_CONTRACT_VERSION
          )
        : undefined,
    [summary.data, t]
  );
  const messages = summary.data ? usageSourceMessages(summary.data.sources) : [];
  const pricing = summary.data?.pricing;

  return (
    <div className='flex flex-col gap-20px'>
      <div className='flex flex-wrap items-center justify-between gap-12px'>
        <Radio.Group type='button' size='small' value={range} onChange={(value: RangeKey) => setRange(value)}>
          {(Object.keys(RANGES) as RangeKey[]).map((key) => (
            <Radio key={key} value={key}>
              {t(`usage.range.${key}`)}
            </Radio>
          ))}
        </Radio.Group>
        {pricing ? (
          <span className='text-12px text-t-secondary' data-testid='usage-pricing-status'>
            {t(`usage.pricing.${pricing.status}`, { count: pricing.knownModels })}
          </span>
        ) : null}
      </div>

      {summary.isLoading ? <Spin className='m-auto' /> : null}
      {summary.error ? <Alert type='error' content={t('usage.loadFailed')} /> : null}
      {messages.map((message) => (
        <Alert key={message} type='warning' content={message} />
      ))}
      {merged?.contractMismatches.map((mismatch) => (
        <Alert
          key={mismatch.environmentId}
          type='warning'
          content={formatUsageContractMismatch(t('usage.thisHost'), mismatch)}
        />
      ))}

      {merged && merged.records === 0 && !summary.isLoading ? <Empty description={t('usage.empty')} /> : null}

      {merged && merged.records > 0 ? (
        <>
          <div className='flex flex-wrap gap-12px'>
            <Stat label={t('usage.stats.cost')} value={formatUsd(merged.costUsd)} hint={t('usage.stats.costHint')} />
            <Stat label={t('usage.stats.tokens')} value={formatTokens(merged.totalTokens)} />
            <Stat label={t('usage.stats.cacheSavings')} value={formatUsd(merged.costQuality.cacheSavingsUsd)} />
            <Stat label={t('usage.stats.sessions')} value={String(merged.sessions)} />
          </div>

          <Card
            title={t('usage.chart.title')}
            bordered={false}
            className='bg-2'
            extra={
              <Radio.Group
                type='button'
                size='mini'
                value={metric}
                onChange={(value: UsageChartMetric) => setMetric(value)}
              >
                <Radio value='cost'>{t('usage.chart.cost')}</Radio>
                <Radio value='tokens'>{t('usage.chart.tokens')}</Radio>
              </Radio.Group>
            }
          >
            <UsageDailyChart
              points={RANGES[range].resolution === 'hour' ? merged.hourly : merged.daily}
              metric={metric}
              timeZone={input.timeZone}
            />
          </Card>

          <Card bordered={false} className='bg-2'>
            <div className='flex flex-col gap-20px'>
              <UsageShareBar
                label={t('usage.mix.tokenTypes')}
                segments={tokenTypeSegments(merged)}
                format={formatTokens}
              />
              <UsageShareBar
                label={t('usage.mix.costTypes')}
                segments={costTypeSegments(merged.categoryCost)}
                format={formatUsd}
              />
              <UsageShareBar
                label={t('usage.mix.speed')}
                segments={speedCostSegments(merged.speedCost)}
                format={formatUsd}
              />
            </div>
          </Card>

          <Card title={t('usage.models.title')} bordered={false} className='bg-2'>
            <UsageModelsTable models={merged.models} onPriceModel={setSeedModel} />
          </Card>
        </>
      ) : null}

      <Card title={t('usage.prices.title')} bordered={false} className='bg-2'>
        {settings.data ? (
          <UsagePriceOverrides
            key={`${seedModel ?? ''}:${JSON.stringify(settings.data)}`}
            settings={settings.data}
            seedModel={seedModel}
            onSaved={(saved) => {
              void settings.mutate(saved, { revalidate: false });
              void summary.mutate();
            }}
          />
        ) : (
          <Spin />
        )}
      </Card>
    </div>
  );
};

const UsagePage: React.FC = () => {
  const { t } = useTranslation();
  const [tab, setTab] = useState<'usage' | 'limits'>('usage');
  return (
    <div className='h-full overflow-y-auto'>
      <div className='mx-auto flex max-w-1100px flex-col gap-16px px-16px py-16px md:px-32px'>
        <SettingsPageHeader
          title={t('usage.title')}
          description={t('usage.description')}
          tabs={[
            { key: 'usage', label: t('usage.tabs.usage') },
            { key: 'limits', label: t('usage.tabs.limits') },
          ]}
          activeTab={tab}
          onTabChange={(key) => setTab(key as 'usage' | 'limits')}
        />
        {tab === 'usage' ? <UsageTab /> : <UsageLimits />}
      </div>
    </div>
  );
};

export default UsagePage;
