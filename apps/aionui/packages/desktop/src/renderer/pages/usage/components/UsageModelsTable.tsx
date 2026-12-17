/**
 * Per-model breakdown. Row math (`cacheHitRate`, `costPerMillionTokens`, `modelShare`) is
 * t3code's `usageBreakdown.ts` (MIT, © 2026 T3 Tools Inc., commit
 * `dc7270581800518b9d7d4db6c8e13852067c8c2d`); the table is Arco.
 */
import { Button, Table, Tag } from '@arco-design/web-react';
import type { ColumnProps } from '@arco-design/web-react/es/Table';
import React from 'react';
import { useTranslation } from 'react-i18next';
import { cacheHitRate, costPerMillionTokens, modelShare, sortModelsByTokens } from '../logic/usageBreakdown';
import { formatCount, formatPercent, formatTokens, formatUsd } from '../logic/usageFormat';
import { isModelCostUnknown, type ModelTotals } from '../logic/usageMerge';

const UsageModelsTable: React.FC<{
  models: readonly ModelTotals[];
  onPriceModel: (model: string) => void;
}> = ({ models, onPriceModel }) => {
  const { t } = useTranslation();
  const rows = sortModelsByTokens(models).map((model) => ({ ...model, key: `${model.provider}/${model.model}` }));
  const columns: ColumnProps<(typeof rows)[number]>[] = [
    {
      title: t('usage.models.model'),
      dataIndex: 'model',
      render: (_value, row) => (
        <div className='flex items-center gap-8px'>
          <span className='break-all'>{row.model}</span>
          <Tag size='small'>{t(`usage.providers.${row.provider}`)}</Tag>
        </div>
      ),
    },
    {
      title: t('usage.models.tokens'),
      align: 'right',
      render: (_value, row) => <span title={formatCount(row.totalTokens)}>{formatTokens(row.totalTokens)}</span>,
    },
    {
      title: t('usage.models.cost'),
      align: 'right',
      render: (_value, row) =>
        isModelCostUnknown(row) ? (
          <Button type='text' size='mini' onClick={() => onPriceModel(row.model)}>
            {t('usage.models.setPrice')}
          </Button>
        ) : (
          <span title={`${formatUsd(costPerMillionTokens(row) ?? 0)} / 1M`}>{formatUsd(row.costUsd)}</span>
        ),
    },
    {
      title: t('usage.models.cacheHit'),
      align: 'right',
      render: (_value, row) => {
        const rate = cacheHitRate(row);
        return rate === null ? '—' : formatPercent(rate, 0);
      },
    },
    {
      title: t('usage.models.share'),
      align: 'right',
      render: (_value, row) => {
        const share = modelShare(row, 'tokens');
        return share === null ? '—' : formatPercent(share, 1);
      },
    },
  ];
  return (
    <Table
      columns={columns}
      data={rows}
      pagination={false}
      size='small'
      border={false}
      data-testid='usage-models-table'
    />
  );
};

export default UsageModelsTable;
