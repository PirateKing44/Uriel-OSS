/**
 * Hand-built stacked bar chart (no chart library), in the spirit of t3code's
 * `UsageProviderChart.tsx` (MIT, © 2026 T3 Tools Inc., commit
 * `dc7270581800518b9d7d4db6c8e13852067c8c2d`), which is also hand-built. Bars stack the
 * providers per day or hour; the `byProvider` totals come from `mergeUsage`.
 */
import { Tooltip } from '@arco-design/web-react';
import React from 'react';
import { useTranslation } from 'react-i18next';
import type { UsageProviderKind } from '../logic/types';
import { formatDayShort, formatHourShort, formatTokens, formatUsd } from '../logic/usageFormat';
import type { DailyTotals, HourlyTotals } from '../logic/usageMerge';

export type UsageChartMetric = 'cost' | 'tokens';

export const PROVIDER_COLORS: Record<UsageProviderKind, string> = {
  claude: 'rgb(var(--orange-6))',
  codex: 'rgb(var(--arcoblue-6))',
};

type Point = DailyTotals | HourlyTotals;

const UsageDailyChart: React.FC<{
  points: readonly Point[];
  metric: UsageChartMetric;
  timeZone: string;
}> = ({ points, metric, timeZone }) => {
  const { t } = useTranslation();
  const value = (entry: { costUsd: number; totalTokens: number }) =>
    metric === 'cost' ? entry.costUsd : entry.totalTokens;
  const format = metric === 'cost' ? formatUsd : formatTokens;
  const max = Math.max(0, ...points.map((point) => value(point)));
  if (points.length === 0 || max <= 0) {
    return <div className='py-24px text-center text-13px text-t-secondary'>{t('usage.chart.empty')}</div>;
  }
  const label = (point: Point) =>
    'hourStart' in point ? formatHourShort(point.hourStart, timeZone) : formatDayShort(point.day);
  const labelEvery = Math.max(1, Math.ceil(points.length / 8));

  return (
    <div className='flex flex-col gap-6px'>
      <div className='flex h-160px items-end gap-2px' role='img' aria-label={t('usage.chart.title')}>
        {points.map((point) => (
          <Tooltip
            key={'hourStart' in point ? point.hourStart : point.day}
            content={
              <div className='flex flex-col gap-2px text-12px'>
                <strong>{label(point)}</strong>
                <span>{format(value(point))}</span>
                {[...point.byProvider].map(([provider, totals]) => (
                  <span key={provider}>
                    {provider}: {format(value(totals))}
                  </span>
                ))}
              </div>
            }
          >
            <div className='flex h-full min-w-2px flex-1 flex-col-reverse'>
              {[...point.byProvider].map(([provider, totals]) => (
                <div
                  key={provider}
                  style={{
                    height: `${(value(totals) / max) * 100}%`,
                    background: PROVIDER_COLORS[provider],
                  }}
                />
              ))}
            </div>
          </Tooltip>
        ))}
      </div>
      <div className='flex gap-2px text-11px text-t-secondary'>
        {points.map((point, index) => (
          <div
            key={'hourStart' in point ? point.hourStart : point.day}
            className='min-w-2px flex-1 overflow-visible whitespace-nowrap'
          >
            {index % labelEvery === 0 ? label(point) : ''}
          </div>
        ))}
      </div>
      <div className='flex gap-16px text-12px text-t-secondary'>
        {(Object.keys(PROVIDER_COLORS) as UsageProviderKind[]).map((provider) => (
          <span key={provider} className='flex items-center gap-6px'>
            <span className='inline-block size-8px rd-2px' style={{ background: PROVIDER_COLORS[provider] }} />
            {t(`usage.providers.${provider}`)}
          </span>
        ))}
      </div>
    </div>
  );
};

export default UsageDailyChart;
