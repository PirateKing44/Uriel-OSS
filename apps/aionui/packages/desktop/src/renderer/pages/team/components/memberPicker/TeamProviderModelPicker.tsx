import React, { useMemo, useState } from 'react';
import { Button, Empty, Spin } from '@arco-design/web-react';
import { Left } from '@icon-park/react';
import { useTranslation } from 'react-i18next';
import { AionInlineSearchInput } from '@renderer/components/base';
import {
  filterProviderModelGroups,
  type ProviderModelGroup,
  type ProviderModelSelection,
} from './useProviderModelGroups';

type Props = {
  groups: ProviderModelGroup[];
  formatModelLabel: (provider: { platform?: string } | undefined, model?: string) => string;
  /** `undefined` means "the first available model" (the backend's default). */
  onPick: (selection: ProviderModelSelection | undefined) => void;
  onBack: () => void;
  /** True while the member is being added; rows are disabled. */
  pending?: boolean;
};

const ROW_CLASS = 'w-full !h-36px !justify-start !rounded-8px !px-8px !py-0 hover:!bg-fill-2';

/**
 * Second step of "Add member" for a Uriel CLI (aionrs) assistant: choose which
 * provider model the new member runs on. A plain list rather than a Select, so
 * no nested popup opens inside the add-member dropdown.
 */
const TeamProviderModelPicker: React.FC<Props> = ({ groups, formatModelLabel, onPick, onBack, pending = false }) => {
  const { t } = useTranslation();
  const [query, setQuery] = useState('');
  const visibleGroups = useMemo(() => filterProviderModelGroups(groups, query), [groups, query]);

  return (
    <div className='flex min-h-0 flex-col gap-8px' data-testid='team-add-member-model-step'>
      <div className='flex items-center gap-6px'>
        <Button
          size='mini'
          type='text'
          icon={<Left theme='outline' size='14' />}
          aria-label={t('common.back')}
          onClick={onBack}
          disabled={pending}
          data-testid='team-add-member-model-back'
        />
        <AionInlineSearchInput
          className='min-w-0 flex-1'
          value={query}
          onChange={setQuery}
          placeholder={t('agent.model.searchPlaceholder')}
          data-testid='team-add-member-model-search'
        />
        {pending ? <Spin size={14} /> : null}
      </div>
      <div className='min-h-0 flex-1 overflow-y-auto'>
        {!query.trim() ? (
          <Button
            long
            type='text'
            className={ROW_CLASS}
            disabled={pending}
            onClick={() => onPick(undefined)}
            data-testid='team-add-member-model-default'
          >
            <span className='truncate text-13px text-t-primary'>{t('common.defaultModel')}</span>
          </Button>
        ) : null}
        {visibleGroups.length === 0 ? (
          <Empty description={t('team.addMember.noSearchResults')} />
        ) : (
          visibleGroups.map(({ provider, models }) => (
            <div key={provider.id} className='mt-6px'>
              <div className='px-8px pb-2px text-11px font-600 leading-16px text-t-tertiary'>{provider.name}</div>
              {models.map((model) => (
                <Button
                  key={model}
                  long
                  type='text'
                  className={ROW_CLASS}
                  disabled={pending}
                  onClick={() => onPick({ providerId: provider.id, model })}
                  data-testid={`team-add-member-model-${provider.id}-${model}`}
                >
                  <span className='truncate text-13px text-t-primary'>{formatModelLabel(provider, model)}</span>
                </Button>
              ))}
            </div>
          ))
        )}
      </div>
    </div>
  );
};

export default TeamProviderModelPicker;
