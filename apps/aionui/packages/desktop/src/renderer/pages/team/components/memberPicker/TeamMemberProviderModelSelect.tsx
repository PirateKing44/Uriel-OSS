import React, { useMemo } from 'react';
import { Select } from '@arco-design/web-react';
import { useTranslation } from 'react-i18next';
import { type ProviderModelSelection, useProviderModelGroups } from './useProviderModelGroups';

export { usesProviderModels, type ProviderModelSelection } from './useProviderModelGroups';

type Props = {
  providerId?: string;
  model?: string;
  onChange: (selection: ProviderModelSelection | undefined) => void;
};

/** Option value for one provider's model. Provider ids never contain a newline. */
const optionKey = (providerId: string, model: string) => `${providerId}\n${model}`;

/**
 * Model picker for a Uriel CLI (aionrs) Team member: every enabled model of every
 * configured provider, grouped by provider. Clearing it leaves the member on the
 * first available model, the same one a new chat preselects.
 */
const TeamMemberProviderModelSelect: React.FC<Props> = ({ providerId, model, onChange }) => {
  const { t } = useTranslation();
  const { groups, formatModelLabel } = useProviderModelGroups();

  const selections = useMemo(() => {
    const byKey = new Map<string, ProviderModelSelection>();
    for (const { provider, models } of groups) {
      for (const name of models) byKey.set(optionKey(provider.id, name), { providerId: provider.id, model: name });
    }
    return byKey;
  }, [groups]);

  if (groups.length === 0) return null;

  const value = providerId && model ? optionKey(providerId, model) : undefined;
  const providerName = (id: string) => groups.find((group) => group.provider.id === id)?.provider;

  return (
    <Select
      className='min-w-200px max-w-full'
      size='small'
      aria-label={t('common.model')}
      placeholder={t('common.default')}
      value={value && selections.has(value) ? value : undefined}
      allowClear
      showSearch
      filterOption={(input, option) => {
        const key = (option as { props?: { value?: string } })?.props?.value;
        const selection = key ? selections.get(key) : undefined;
        if (!selection) return false;
        const haystack = `${providerName(selection.providerId)?.name ?? ''} ${selection.model}`.toLowerCase();
        return haystack.includes(input.trim().toLowerCase());
      }}
      renderFormat={(_option, key) => {
        const selection = typeof key === 'string' ? selections.get(key) : undefined;
        if (!selection) return null;
        const provider = providerName(selection.providerId);
        return `${provider?.name ?? ''} · ${formatModelLabel(provider, selection.model)}`;
      }}
      onChange={(key?: string) => onChange(key ? selections.get(key) : undefined)}
      data-testid='team-member-provider-model-select'
    >
      {groups.map(({ provider, models }) => (
        <Select.OptGroup key={provider.id} label={provider.name}>
          {models.map((name) => (
            <Select.Option key={optionKey(provider.id, name)} value={optionKey(provider.id, name)}>
              {formatModelLabel(provider, name)}
            </Select.Option>
          ))}
        </Select.OptGroup>
      ))}
    </Select>
  );
};

export default TeamMemberProviderModelSelect;
