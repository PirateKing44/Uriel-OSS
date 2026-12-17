import React from 'react';
import { Button, Select, Tooltip } from '@arco-design/web-react';
import { Refresh } from '@icon-park/react';
import { useTranslation } from 'react-i18next';
import { useAgentModelCatalog } from '@/renderer/hooks/agent/useManagedAgents';

type Props = {
  agentId?: string;
  value?: string;
  onChange: (model: string | undefined) => void;
};

const TeamMemberModelSelect: React.FC<Props> = ({ agentId, value, onChange }) => {
  const { t } = useTranslation();
  const { modelInfo, isRefreshing, error, refresh, canDiscover } = useAgentModelCatalog(agentId);
  const models = modelInfo?.available_models ?? [];
  if (!canDiscover && models.length === 0) return null;
  return (
    <div className='flex min-w-160px max-w-full items-center gap-4px'>
      <Select
        className='min-w-160px'
        size='small'
        aria-label={t('common.model')}
        placeholder={t('common.default')}
        value={value}
        allowClear
        showSearch
        loading={isRefreshing}
        onChange={onChange}
        options={[
          ...(value && !models.some((model) => model.id === value) ? [{ value, label: value }] : []),
          ...models.map((model) => ({ value: model.id, label: model.label })),
        ]}
      />
      {canDiscover && (
        <Tooltip content={error ? t('common.retry') : t('common.refresh')}>
          <Button
            size='small'
            type='text'
            status={error ? 'danger' : undefined}
            aria-label={t('common.refresh')}
            loading={isRefreshing}
            icon={<Refresh size='14' />}
            onClick={() => {
              void refresh().catch(() => {});
            }}
          />
        </Tooltip>
      )}
    </div>
  );
};
export default TeamMemberModelSelect;
