/**
 * @license
 * Copyright 2026 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

// Adapted from t3code (MIT, © 2026 T3 Tools Inc.), commit
// dc7270581800518b9d7d4db6c8e13852067c8c2d:
// apps/web/src/components/onboarding/WelcomePage.tsx (ImportCandidateList).

import type { IAgentProjectCandidate } from '@/common/adapter/ipcBridge';
import React, { useMemo, useState } from 'react';
import { useTranslation } from 'react-i18next';
import { ImportCandidateRow, ImportGroupHeader, ImportRepositoryGroup } from './ImportCandidateRow';
import { groupOnboardingProjects } from './projectImport';

type Props = {
  candidates: ReadonlyArray<IAgentProjectCandidate>;
  /** Selected folder paths. */
  selected: ReadonlySet<string>;
  onSelectionChange: (next: ReadonlySet<string>) => void;
};

/**
 * Repositories grouped by origin, most recent first; folders outside git fold
 * into "Other folders" at the end.
 */
const ImportCandidateList: React.FC<Props> = ({ candidates, selected, onSelectionChange }) => {
  const { t } = useTranslation();
  const [otherOpen, setOtherOpen] = useState(false);
  const { repositories, other } = useMemo(() => groupOnboardingProjects(candidates), [candidates]);

  const setKeys = (keys: ReadonlyArray<string>, checked: boolean) => {
    const next = new Set(selected);
    for (const key of keys) {
      if (checked) next.add(key);
      else next.delete(key);
    }
    onSelectionChange(next);
  };

  return (
    <>
      {repositories.map((group) => (
        <ImportRepositoryGroup key={group.key} group={group} selectedKeys={selected} onToggle={setKeys} />
      ))}
      {other.length > 0 ? (
        <div>
          <ImportGroupHeader
            keys={other.map((candidate) => candidate.path)}
            selectedKeys={selected}
            onToggle={setKeys}
            open={otherOpen}
            onOpenChange={setOtherOpen}
            title={t('guid.onboarding.projects.otherFolders')}
            meta={
              <span className='ml-auto shrink-0 text-12px text-t-secondary'>
                {t('guid.onboarding.projects.folderCount', { n: other.length })}
              </span>
            }
          />
          {otherOpen
            ? other.map((candidate) => (
                <ImportCandidateRow
                  key={candidate.path}
                  candidate={candidate}
                  label={candidate.name}
                  nested
                  checked={selected.has(candidate.path)}
                  onCheckedChange={(checked) => setKeys([candidate.path], checked)}
                />
              ))
            : null}
        </div>
      ) : null}
    </>
  );
};

export default ImportCandidateList;
