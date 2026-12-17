/**
 * @license
 * Copyright 2026 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { ipcBridge } from '@/common';
import type { ILocalSkillImportResult } from '@/common/adapter/ipcBridge';
import { Button, Empty, Message, Spin } from '@arco-design/web-react';
import React, { useEffect, useState } from 'react';
import { useTranslation } from 'react-i18next';
import LocalSkillsList from './LocalSkillsList';
import {
  defaultLocalSelection,
  linkableSkills,
  localSkillKey,
  selectedLocalRefs,
  sourcesWithSkills,
} from './localSkillsLogic';
import { useLocalSkillsScan } from './useLocalSkillsScan';

export type LocalSkillsActions = {
  /** How many skills are ticked. */
  count: number;
  busy: boolean;
  /** The scan has arrived and the user may import (not owner-only, not failed). */
  ready: boolean;
  /** The caller is not this host's owner. */
  ownerOnly: boolean;
  importSelected: () => Promise<void>;
  rescan: () => Promise<void>;
};

type Props = {
  /** Scan only while true (a closed modal does not scan). */
  active?: boolean;
  /** Called after a successful import, with what the host linked. */
  onImported?: (result: ILocalSkillImportResult) => void;
  /** The buttons below the list (Import / Skip / Re-scan ...), supplied by the host view. */
  renderActions: (actions: LocalSkillsActions) => React.ReactNode;
};

/**
 * Scan this computer, tick what to import (everything, to begin with), import.
 * The same view serves the onboarding step and the Skills hub.
 */
const LocalSkillsPanel: React.FC<Props> = ({ active = true, onImported, renderActions }) => {
  const { t } = useTranslation();
  const { scan, loading, ownerOnly, failed, rescan } = useLocalSkillsScan(active);
  const [selected, setSelected] = useState<ReadonlySet<string> | null>(null);
  const [busy, setBusy] = useState(false);

  // Tick everything once, when a scan first arrives (or a re-scan replaces it);
  // after that the user's choice rules.
  useEffect(() => {
    if (scan) setSelected(defaultLocalSelection(scan));
  }, [scan]);
  useEffect(() => {
    if (!active) setSelected(null);
  }, [active]);

  const ticked = selected ?? new Set<string>();
  const total = scan ? linkableSkills(scan).length : 0;
  const refs = scan ? selectedLocalRefs(scan, ticked) : [];

  const importSelected = async () => {
    if (refs.length === 0) return;
    setBusy(true);
    try {
      const result = await ipcBridge.fs.importLocalSkills.invoke({ skills: refs });
      if (result.failed.length > 0) {
        Message.warning(
          t('settings.skillsHub.local.importPartial', { count: result.imported.length, failed: result.failed.length })
        );
      } else {
        Message.success(t('settings.skillsHub.local.importSuccess', { count: result.imported.length }));
      }
      onImported?.(result);
    } catch (error) {
      console.error('[skills] could not link local skills:', error);
      Message.error(t('settings.skillsHub.local.importFailed'));
    } finally {
      setBusy(false);
    }
  };

  const actions: LocalSkillsActions = {
    count: refs.length,
    busy,
    ready: Boolean(scan) && !ownerOnly && !failed,
    ownerOnly,
    importSelected,
    rescan: async () => {
      setSelected(null);
      await rescan();
    },
  };

  let body: React.ReactNode;
  if (ownerOnly) {
    body = <Empty description={t('settings.skillsHub.local.ownerOnly')} />;
  } else if (failed) {
    body = (
      <div className='flex flex-col items-center gap-10px py-24px'>
        <span className='text-14px text-t-secondary'>{t('settings.skillsHub.local.scanFailed')}</span>
        <Button size='small' onClick={() => void actions.rescan()} data-testid='local-skills-retry'>
          {t('settings.skillsHub.local.retry')}
        </Button>
      </div>
    );
  } else if (!scan || loading) {
    body = (
      <div className='flex items-center justify-center gap-8px py-32px text-t-secondary'>
        <Spin size={16} />
        <span className='text-14px'>{t('settings.skillsHub.local.scanning')}</span>
      </div>
    );
  } else if (sourcesWithSkills(scan).length === 0 && scan.missing.length === 0) {
    body = <Empty description={t('settings.skillsHub.local.empty')} />;
  } else {
    body = (
      <div className='flex flex-col gap-8px'>
        <div className='flex items-center gap-4px'>
          <span className='flex-1 text-13px text-t-secondary' data-testid='local-skills-count'>
            {t('settings.skillsHub.local.selectedCount', { selected: refs.length, total })}
          </span>
          <Button
            size='mini'
            type='text'
            onClick={() => scan && setSelected(new Set(linkableSkills(scan).map(localSkillKey)))}
            data-testid='local-skills-select-all'
          >
            {t('settings.skillsHub.local.selectAll')}
          </Button>
          <Button size='mini' type='text' onClick={() => setSelected(new Set())} data-testid='local-skills-select-none'>
            {t('settings.skillsHub.local.selectNone')}
          </Button>
        </div>
        <LocalSkillsList scan={scan} selected={ticked} onSelectedChange={setSelected} />
      </div>
    );
  }

  return (
    <div className='flex flex-col gap-16px'>
      {body}
      {renderActions(actions)}
    </div>
  );
};

export default LocalSkillsPanel;
