/**
 * Custom per-model prices and "Map to" aliases.
 *
 * Draft handling and validation are t3code's `usagePriceTable.ts` / `usagePriceForm.ts` (MIT,
 * © 2026 T3 Tools Inc., commit `dc7270581800518b9d7d4db6c8e13852067c8c2d`); this component
 * replaces `UsagePriceOverrides.tsx` with Arco inputs and a single save to
 * `PATCH /api/usage/settings`.
 */
import { Button, Input, Message } from '@arco-design/web-react';
import { Delete, Plus } from '@icon-park/react';
import React, { useMemo, useState } from 'react';
import { useTranslation } from 'react-i18next';
import { usageApi } from '../api';
import type { UsageSettings } from '../logic/types';
import { USAGE_PRICE_FIELDS, isUsagePriceEdit } from '../logic/usagePriceForm';
import {
  type UsagePriceDraft,
  type UsagePriceField,
  isEmptyUsagePriceDraft,
  usagePriceCell,
  usagePriceTableChanges,
} from '../logic/usagePriceTable';
import { buildUsageSettingsPatch, type UsagePriceTarget } from '../logic/usagePriceTargets';

const FIELD_LABEL_KEYS: Record<UsagePriceField, string> = {
  inputCostPerMillionTokens: 'usage.prices.input',
  outputCostPerMillionTokens: 'usage.prices.output',
  cacheReadCostPerMillionTokens: 'usage.prices.cacheRead',
  cacheWriteCostPerMillionTokens: 'usage.prices.cacheWrite',
};

let draftCounter = 0;
const newDraftId = () => `new:${(draftCounter += 1)}`;

const UsagePriceOverrides: React.FC<{
  settings: UsageSettings;
  seedModel?: string;
  onSaved: (settings: UsageSettings) => void;
}> = ({ settings, seedModel, onSaved }) => {
  const { t } = useTranslation();
  const target = useMemo<UsagePriceTarget>(
    () => ({
      label: t('usage.prices.thisHost'),
      prices: settings.priceOverrides,
      aliases: settings.modelAliases,
      unavailable: null,
    }),
    [settings, t]
  );
  const existing = useMemo(
    () => [...new Set([...Object.keys(settings.priceOverrides), ...Object.keys(settings.modelAliases)])].sort(),
    [settings]
  );
  const [edits, setEdits] = useState<Record<string, UsagePriceDraft>>({});
  const [added, setAdded] = useState<UsagePriceDraft[]>(() =>
    seedModel ? [{ id: newDraftId(), model: seedModel, isNew: true, values: {} }] : []
  );
  const [saving, setSaving] = useState(false);

  const drafts: UsagePriceDraft[] = [
    ...existing.map((model) => edits[model] ?? { id: `model:${model}`, model, isNew: false, values: {} }),
    ...added,
  ];
  const { changes, errors } = usagePriceTableChanges(target, drafts);

  const update = (draft: UsagePriceDraft, patch: Partial<UsagePriceDraft>) => {
    const next = { ...draft, ...patch };
    if (draft.isNew) setAdded((rows) => rows.map((row) => (row.id === draft.id ? next : row)));
    else setEdits((rows) => ({ ...rows, [draft.model]: next }));
  };

  const save = async () => {
    if (errors.size > 0 || changes.length === 0) return;
    setSaving(true);
    try {
      const saved = await usageApi.patchSettings.invoke(buildUsageSettingsPatch(changes));
      setEdits({});
      setAdded([]);
      onSaved(saved);
      Message.success(t('usage.prices.saved'));
    } catch {
      Message.error(t('usage.prices.saveFailed'));
    } finally {
      setSaving(false);
    }
  };

  return (
    <div className='flex flex-col gap-12px' data-testid='usage-price-overrides'>
      <p className='m-0 text-12px text-t-secondary'>{t('usage.prices.hint')}</p>
      {drafts
        .filter((draft) => !isEmptyUsagePriceDraft(draft) || draft.isNew)
        .map((draft) => {
          const error = errors.get(draft.id);
          return (
            <div key={draft.id} className='flex flex-col gap-6px'>
              <div className='flex flex-wrap items-center gap-8px'>
                <Input
                  className='w-220px!'
                  size='small'
                  placeholder={t('usage.prices.modelId')}
                  value={draft.model}
                  disabled={!draft.isNew}
                  onChange={(model) => update(draft, { model })}
                />
                {USAGE_PRICE_FIELDS.map((field) => {
                  const cell = usagePriceCell([target], draft.model.trim(), field.key);
                  const value = draft.values[field.key] ?? cell.value;
                  return (
                    <Input
                      key={field.key}
                      className='w-110px!'
                      size='small'
                      aria-label={t(FIELD_LABEL_KEYS[field.key])}
                      placeholder={t(FIELD_LABEL_KEYS[field.key])}
                      value={value}
                      disabled={draft.removed || (draft.alias ?? '') !== ''}
                      onChange={(next) => {
                        if (isUsagePriceEdit(value, next))
                          update(draft, { values: { ...draft.values, [field.key]: next } });
                      }}
                    />
                  );
                })}
                <Input
                  className='w-180px!'
                  size='small'
                  placeholder={t('usage.prices.mapTo')}
                  value={draft.alias ?? settings.modelAliases[draft.model.trim()] ?? ''}
                  onChange={(alias) => update(draft, { alias })}
                />
                <Button
                  size='mini'
                  type='text'
                  status='danger'
                  aria-label={t('usage.prices.remove')}
                  icon={<Delete theme='outline' size='14' />}
                  onClick={() =>
                    draft.isNew
                      ? setAdded((rows) => rows.filter((row) => row.id !== draft.id))
                      : update(draft, { removed: !draft.removed })
                  }
                />
              </div>
              {draft.removed ? (
                <span className='text-12px text-t-secondary'>{t('usage.prices.willRemove')}</span>
              ) : null}
              {error ? <span className='text-12px text-danger'>{error}</span> : null}
            </div>
          );
        })}
      <div className='flex items-center gap-8px'>
        <Button
          size='small'
          icon={<Plus theme='outline' size='14' />}
          onClick={() => setAdded((rows) => [...rows, { id: newDraftId(), model: '', isNew: true, values: {} }])}
        >
          {t('usage.prices.add')}
        </Button>
        <Button
          size='small'
          type='primary'
          loading={saving}
          disabled={errors.size > 0 || changes.length === 0}
          onClick={() => void save()}
        >
          {t('usage.prices.save')}
        </Button>
      </div>
    </div>
  );
};

export default UsagePriceOverrides;
