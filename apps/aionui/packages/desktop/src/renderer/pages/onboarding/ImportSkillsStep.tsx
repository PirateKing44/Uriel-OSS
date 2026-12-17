/**
 * @license
 * Copyright 2026 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import LocalSkillsPanel from '@/renderer/pages/settings/SkillsSettings/localImport/LocalSkillsPanel';
import { Button } from '@arco-design/web-react';
import React from 'react';
import { useTranslation } from 'react-i18next';

type Props = {
  onBack: () => void;
  /** Move on, whether or not anything was imported. */
  onContinue: () => void;
};

/**
 * "Import your skills": the skills already on this computer, from Claude,
 * Codex, Hermes and the shared agents folder, grouped by source and all ticked.
 * Importing LINKS them into Uriel's library (edits in the original tool show up
 * here) and turns them on for every chat. Skip leaves the library as it is.
 */
const ImportSkillsStep: React.FC<Props> = ({ onBack, onContinue }) => {
  const { t } = useTranslation();
  return (
    <div className='flex flex-col gap-16px'>
      <div className='flex flex-col gap-6px'>
        <span className='text-22px font-600 text-t-primary'>{t('guid.onboarding.skills.title')}</span>
        <span className='text-14px text-t-secondary'>{t('guid.onboarding.skills.description')}</span>
      </div>
      <LocalSkillsPanel
        onImported={onContinue}
        renderActions={({ count, busy, ready, importSelected }) => (
          <div className='flex items-center justify-between gap-8px'>
            <Button type='text' onClick={onBack} disabled={busy}>
              {t('guid.onboarding.back')}
            </Button>
            <div className='flex items-center gap-8px'>
              <Button onClick={onContinue} disabled={busy} data-testid='onboarding-skills-skip'>
                {t('guid.onboarding.skills.skip')}
              </Button>
              <Button
                type='primary'
                loading={busy}
                disabled={!ready || count === 0}
                onClick={() => void importSelected()}
                data-testid='onboarding-skills-import'
              >
                {t('guid.onboarding.skills.import', { n: count })}
              </Button>
            </div>
          </div>
        )}
      />
    </div>
  );
};

export default ImportSkillsStep;
