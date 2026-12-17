/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import type { AcpConfigSetStatus, AcpDerivedOption } from '@/renderer/hooks/agent/useAcpConfigOptions';
import AionInlineSearchInput from '@/renderer/components/base/AionInlineSearchInput';
import { Menu, Modal, Tag, Tooltip } from '@arco-design/web-react';
import type { TFunction } from 'i18next';
import React, { useMemo, useState } from 'react';
import { useTranslation } from 'react-i18next';
import { useModelManifestHints } from '@/renderer/hooks/agent/useModelManifestHints';
import { summarizeUpdateRequired, type ManifestDriver } from '@/renderer/utils/model/providerUpdateRequired';

/** Above this option count a dropdown list gains a search box. Shared by every searchable dropdown. */
export const DROPDOWN_SEARCH_THRESHOLD = 5;

/** Trigger props for a Menu.SubMenu: fly out to the left, auto-flip when there is no room. */
export const RUNTIME_SUBMENU_TRIGGER_PROPS = { position: 'lt', autoFitPosition: true } as const;

/** Claude's synthetic effort level that also opts the session into multi-agent workflows. */
export const ULTRACODE_THOUGHT_LEVEL = 'ultracode';

const TOP_TIER_MODEL_PATTERN = /fable|opus/i;

/** Ultracode on a top-tier model is where subagent fan-out cost concentrates. */
export const needsUltracodeCostWarning = (thoughtLevel: string, modelId: string | null | undefined): boolean =>
  thoughtLevel === ULTRACODE_THOUGHT_LEVEL && !!modelId && TOP_TIER_MODEL_PATTERN.test(modelId);

/** Ask before applying ultracode to a top-tier model. Resolves true when the user confirms. */
export const confirmUltracodeCost = (t: TFunction): Promise<boolean> =>
  new Promise((resolve) => {
    Modal.confirm({
      title: t('agent.thoughtLevel.ultracodeWarningTitle'),
      content: t('agent.thoughtLevel.ultracodeWarningContent'),
      okText: t('agent.thoughtLevel.ultracodeWarningConfirm'),
      onOk: () => resolve(true),
      onCancel: () => resolve(false),
    });
  });

type RuntimeSelectorModel = { id: string; label?: string; description?: string };

/** A titled group of models (e.g. one provider), used by the grouped model list. */
export type RuntimeSelectorModelGroup = { key: string; title: string; models: RuntimeSelectorModel[] };

const matchesModelQuery = (model: RuntimeSelectorModel, keyword: string): boolean =>
  (model.label || model.id).toLowerCase().includes(keyword);

export const getCurrentThoughtLevelLabel = (thoughtLevel: AcpDerivedOption | null | undefined): string => {
  if (!thoughtLevel) return '';
  return (
    thoughtLevel.options.find((item) => item.value === thoughtLevel.currentValue)?.label ||
    thoughtLevel.currentValue ||
    ''
  );
};

export const composeRuntimeSelectorLabel = ({
  modelLabel,
  thoughtLevel,
}: {
  modelLabel: string;
  thoughtLevel?: AcpDerivedOption | null;
}): string => {
  const thoughtLevelLabel = getCurrentThoughtLevelLabel(thoughtLevel);
  if (!thoughtLevelLabel) return modelLabel;
  return `${modelLabel} · ${thoughtLevelLabel}`;
};

export const isConfigSetting = (setStatus?: AcpConfigSetStatus): boolean => setStatus?.state === 'setting';

export const RuntimeSelectorCheckedItem: React.FC<{
  selected: boolean;
  description?: React.ReactNode;
  children: React.ReactNode;
}> = ({ selected, description, children }) => {
  const content = (
    <div className='flex items-center gap-8px w-full min-w-0'>
      <span aria-hidden='true' className='w-16px shrink-0 text-primary'>
        {selected ? '\u2713' : ''}
      </span>
      <span className='min-w-0 truncate'>{children}</span>
    </div>
  );

  return description ? (
    <Tooltip content={description} position='right'>
      {content}
    </Tooltip>
  ) : (
    content
  );
};

/**
 * Title row for a first-level entry in the two-level runtime selector:
 * `Label ............ currentValue`. Menu.SubMenu renders its own expand arrow,
 * so we must not add another chevron here.
 */
export const RuntimeSelectorSubMenuTitle: React.FC<{ label: string; value: string }> = ({ label, value }) => (
  <div className='flex items-center justify-between gap-8px w-full min-w-0'>
    <span className='shrink-0'>{label}</span>
    <span className='min-w-0 truncate text-t-tertiary'>{value}</span>
  </div>
);

/**
 * Model options with search + fixed-height scroll. Reused by:
 * - the direct dropdown (no thought level) and the model submenu — flat via `models`;
 * - the aionrs selector — provider-grouped via `groups`.
 * Search box shows only when the total model count exceeds DROPDOWN_SEARCH_THRESHOLD;
 * filtering is client-side, case-insensitive on label/id, and spans all groups.
 */
export const RuntimeSelectorModelList: React.FC<{
  models?: RuntimeSelectorModel[];
  groups?: RuntimeSelectorModelGroup[];
  currentModelId?: string | null;
  disabled?: boolean;
  onSelect: (modelId: string) => void;
  /**
   * Claude or Codex: asks the model manifest which catalog models this CLI is too old to offer and
   * shows them as disabled "needs a newer CLI" rows. Omit for every other agent.
   */
  manifestDriver?: ManifestDriver;
}> = ({ models, groups, currentModelId, disabled = false, onSelect, manifestDriver }) => {
  const { t } = useTranslation();
  const [query, setQuery] = useState('');
  const listedIds = useMemo(
    () => (groups ? groups.flatMap((group) => group.models) : (models ?? [])).map((model) => model.id),
    [groups, models]
  );
  const hints = useModelManifestHints(manifestDriver, listedIds);
  const newIds = useMemo(() => new Set(hints.models.filter((m) => m.badgeNew).map((m) => m.slug)), [hints.models]);

  const totalCount = groups ? groups.reduce((sum, group) => sum + group.models.length, 0) : (models?.length ?? 0);
  const showSearch = totalCount > DROPDOWN_SEARCH_THRESHOLD;
  const keyword = query.trim().toLowerCase();

  const filteredModels = useMemo(() => {
    if (!models) return [];
    if (!keyword) return models;
    return models.filter((model) => matchesModelQuery(model, keyword));
  }, [models, keyword]);

  const filteredGroups = useMemo(() => {
    if (!groups) return [];
    return groups
      .map((group) => ({
        ...group,
        models: keyword ? group.models.filter((m) => matchesModelQuery(m, keyword)) : group.models,
      }))
      .filter((group) => group.models.length > 0);
  }, [groups, keyword]);

  const renderRow = (model: RuntimeSelectorModel) => (
    <Menu.Item
      key={model.id}
      className={model.id === currentModelId ? 'bg-2!' : ''}
      onClick={() => {
        if (!disabled) onSelect(model.id);
      }}
    >
      <RuntimeSelectorCheckedItem selected={model.id === currentModelId} description={model.description}>
        {model.label || model.id}
        {newIds.has(model.id) ? (
          <Tag size='small' color='arcoblue' className='ms-6px'>
            {t('modelManifest.new')}
          </Tag>
        ) : null}
      </RuntimeSelectorCheckedItem>
    </Menu.Item>
  );

  const isEmpty = groups ? filteredGroups.length === 0 : filteredModels.length === 0;
  const updateRequired = hints.updateRequiredModels.filter((model) => {
    const needle = keyword;
    return !needle || model.name.toLowerCase().includes(needle) || model.slug.toLowerCase().includes(needle);
  });
  const updateNotice = manifestDriver ? summarizeUpdateRequired(manifestDriver, updateRequired) : null;

  // Layout: a fixed (non-scrolling) search box on top, and a single scroll
  // container below for the list (`.dropdown-search-scroll`). The host Arco popup's
  // own scroll/height cap is disabled via a CSS override keyed off
  // `:has(.dropdown-search-scroll)`, so there is exactly one scrollbar — this one.
  // The search box lives outside it, so it never moves or leaves a gap, and
  // provider group titles pin to the top of the scroll container cleanly.
  return (
    <>
      {showSearch ? (
        <div className='px-6px pt-4px pb-6px' style={{ background: 'var(--color-bg-popup)' }}>
          <AionInlineSearchInput
            value={query}
            onChange={setQuery}
            placeholder={t('agent.model.searchPlaceholder', { defaultValue: 'Search models' })}
            data-testid='runtime-selector-model-search'
          />
        </div>
      ) : null}
      <div className='dropdown-search-scroll max-h-280px overflow-y-auto'>
        {isEmpty && updateRequired.length === 0 ? (
          <div className='px-12px py-10px text-12px text-t-tertiary text-center'>
            {t('agent.model.noResults', { defaultValue: 'No matching models' })}
          </div>
        ) : groups ? (
          filteredGroups.map((group) => (
            <Menu.ItemGroup key={group.key} title={group.title}>
              {group.models.map(renderRow)}
            </Menu.ItemGroup>
          ))
        ) : (
          filteredModels.map(renderRow)
        )}
        {updateNotice ? (
          <div data-testid='runtime-selector-update-required'>
            {updateRequired.map((model) => (
              <Menu.Item key={`update-required:${model.slug}`} disabled>
                <span className='text-t-tertiary'>{model.name}</span>
                <Tag size='small' className='ms-6px'>
                  {t('modelManifest.needsNewerCli', { version: model.minVersion })}
                </Tag>
              </Menu.Item>
            ))}
            <div className='px-12px py-6px text-12px text-t-tertiary'>
              {t(`modelManifest.updateNotice.${updateNotice.driver}`, {
                version: updateNotice.version,
                names: updateNotice.names,
              })}
            </div>
          </div>
        ) : null}
      </div>
    </>
  );
};
