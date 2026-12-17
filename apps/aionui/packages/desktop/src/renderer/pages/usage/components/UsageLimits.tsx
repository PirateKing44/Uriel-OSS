/**
 * Limits tab: session / weekly windows with remaining quota and reset times.
 *
 * Presentation logic comes from t3code's `packages/shared/src/usageLimits.ts` (MIT, © 2026
 * T3 Tools Inc., commit `dc7270581800518b9d7d4db6c8e13852067c8c2d`), ported in
 * `../logic/usageLimits.ts`. A provider whose limits are unavailable shows "Not available"
 * with the reason, never a guessed percentage.
 */
import { Button, Card, Empty, Progress, Spin, Tag } from '@arco-design/web-react';
import { Refresh } from '@icon-park/react';
import React from 'react';
import { useTranslation } from 'react-i18next';
import useSWR from 'swr';
import { usageApi } from '../api';
import type { ProviderUsageLimitsEntry, ProviderUsageWindow } from '../logic/types';
import { formatDateTimeShort } from '../logic/usageFormat';
import { formatResetsIn, limitsNotice, paceOf, remainingPercent } from '../logic/usageLimits';

const PACE_COLOR = { ahead: 'red', on: 'arcoblue', under: 'green' } as const;

const WindowRow: React.FC<{ window: ProviderUsageWindow; now: number }> = ({ window, now }) => {
  const { t } = useTranslation();
  const remaining = remainingPercent(window);
  const pace = paceOf(window, now);
  const resets = formatResetsIn(window, now);
  return (
    <div className='flex flex-col gap-6px' data-testid={`usage-limit-${window.id}`}>
      <div className='flex items-baseline justify-between gap-12px'>
        <span className='text-14px font-medium text-t-primary'>{window.label}</span>
        <span className='text-13px text-t-secondary'>{t('usage.limits.remaining', { percent: remaining })}</span>
      </div>
      <Progress
        percent={remaining}
        showText={false}
        status={remaining <= 10 ? 'error' : remaining <= 30 ? 'warning' : 'normal'}
      />
      <div className='flex flex-wrap items-center gap-8px text-12px text-t-secondary'>
        {resets ? <span>{resets}</span> : null}
        {window.resetsAt ? <span>({formatDateTimeShort(window.resetsAt)})</span> : null}
        {pace ? (
          <Tag color={PACE_COLOR[pace]} size='small'>
            {t(`usage.limits.pace.${pace}`)}
          </Tag>
        ) : null}
      </div>
    </div>
  );
};

const ProviderCard: React.FC<{ entry: ProviderUsageLimitsEntry; now: number }> = ({ entry, now }) => {
  const { t } = useTranslation();
  const notice = limitsNotice(entry.limits);
  return (
    <Card title={entry.label} bordered={false} className='bg-2' data-testid={`usage-limits-${entry.provider}`}>
      {notice && entry.limits.windows.length === 0 ? (
        <Empty
          description={
            <span data-testid='usage-limits-unavailable'>
              {t('usage.limits.notAvailable')} — {notice}
            </span>
          }
        />
      ) : (
        <div className='flex flex-col gap-16px'>
          {entry.limits.windows.map((window) => (
            <WindowRow key={window.id} window={window} now={now} />
          ))}
          {entry.limits.resetCredits ? (
            <div className='text-12px text-t-secondary'>
              {t('usage.limits.resetCredits', { count: entry.limits.resetCredits.availableCount })}
              {entry.limits.resetCredits.nextExpiresAt
                ? ` · ${t('usage.limits.nextExpires', { date: formatDateTimeShort(entry.limits.resetCredits.nextExpiresAt) })}`
                : ''}
            </div>
          ) : null}
        </div>
      )}
    </Card>
  );
};

const UsageLimits: React.FC = () => {
  const { t } = useTranslation();
  const { data, error, isLoading, isValidating, mutate } = useSWR('usage-limits', () => usageApi.limits.invoke(), {
    refreshInterval: 60_000,
    revalidateOnFocus: false,
  });
  const now = Date.now();
  return (
    <div className='flex flex-col gap-16px'>
      <div className='flex items-center justify-between'>
        <span className='text-12px text-t-secondary'>{t('usage.limits.hint')}</span>
        <Button
          size='small'
          icon={<Refresh theme='outline' size='14' />}
          loading={isValidating}
          onClick={() => void mutate()}
        >
          {t('usage.refresh')}
        </Button>
      </div>
      {isLoading ? <Spin className='m-auto' /> : null}
      {error ? <Empty description={t('usage.loadFailed')} /> : null}
      {data?.providers.map((entry) => (
        <ProviderCard key={entry.provider} entry={entry} now={now} />
      ))}
    </div>
  );
};

export default UsageLimits;
