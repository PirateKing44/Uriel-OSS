/**
 * @license
 * Copyright 2026 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

// Adapted from t3code (MIT, © 2026 T3 Tools Inc.), commit
// dc7270581800518b9d7d4db6c8e13852067c8c2d:
// apps/web/src/components/onboarding/WelcomePage.tsx
// (ImportCandidateRow, ImportRepositoryGroup, ImportRowMeta, ProjectPathText),
// rebuilt on Arco and Uriel's tokens.

import type { IAgentProjectCandidate } from '@/common/adapter/ipcBridge';
import { Button, Checkbox, Tooltip } from '@arco-design/web-react';
import { Right } from '@icon-park/react';
import React, { useState } from 'react';
import { useTranslation } from 'react-i18next';
import { splitOnboardingProjectPath, type OnboardingProjectGroup } from './projectImport';

const SOURCE_LABEL_KEYS = { claude: 'guid.onboarding.agents.claude', codex: 'guid.onboarding.agents.codex' } as const;

/** "3 days ago" in the UI language, from Unix milliseconds. */
export const formatLastActive = (lastActiveMs: number, language: string, now = Date.now()): string => {
  const formatter = new Intl.RelativeTimeFormat(language, { numeric: 'auto' });
  const minutes = Math.round((lastActiveMs - now) / 60_000);
  if (Math.abs(minutes) < 60) return formatter.format(minutes, 'minute');
  const hours = Math.round(minutes / 60);
  if (Math.abs(hours) < 24) return formatter.format(hours, 'hour');
  const days = Math.round(hours / 24);
  if (Math.abs(days) < 30) return formatter.format(days, 'day');
  return formatter.format(Math.round(days / 30), 'month');
};

/** The folder's parent is muted so the name carries the row. */
const ProjectPathText: React.FC<{ path: string; className?: string }> = ({ path, className }) => {
  const { name, parent } = splitOnboardingProjectPath(path);
  return (
    <span className={`flex min-w-0 items-baseline font-mono ${className ?? ''}`}>
      {parent.length > 0 ? <span className='truncate'>{parent}</span> : null}
      <span className='max-w-full shrink-0 truncate'>{name}</span>
    </span>
  );
};

type MetaProps = {
  sources: ReadonlyArray<'claude' | 'codex'> | null;
  sessionCount: number;
  lastActiveMs: number | null;
};

const ImportRowMeta: React.FC<MetaProps> = ({ sources, sessionCount, lastActiveMs }) => {
  const { t, i18n } = useTranslation();
  const parts = [
    sources === null ? null : sources.map((source) => t(SOURCE_LABEL_KEYS[source])).join(', '),
    t('guid.onboarding.projects.sessions', { n: sessionCount }),
    lastActiveMs === null ? null : formatLastActive(lastActiveMs, i18n.language),
  ].filter(Boolean);
  return <span className='ml-auto shrink-0 whitespace-nowrap text-12px text-t-secondary'>{parts.join(' · ')}</span>;
};

type RowProps = {
  candidate: IAgentProjectCandidate;
  /** Repository name shown ahead of the path for a single-clone repository. */
  label?: string;
  nested?: boolean;
  checked: boolean;
  onCheckedChange: (checked: boolean) => void;
};

export const ImportCandidateRow: React.FC<RowProps> = ({
  candidate,
  label,
  nested = false,
  checked,
  onCheckedChange,
}) => (
  <Checkbox
    checked={checked}
    onChange={onCheckedChange}
    className={`!m-0 !flex w-full items-center rounded-8px px-8px py-6px hover:bg-fill-2 ${nested ? 'pl-32px' : ''}`}
    data-testid='onboarding-project-row'
  >
    <Tooltip content={candidate.path} position='tl'>
      <span className='flex min-w-0 flex-1 items-baseline gap-8px'>
        {label !== undefined ? <span className='truncate text-14px font-500 text-t-primary'>{label}</span> : null}
        <ProjectPathText
          path={candidate.path}
          className={label === undefined ? 'text-12px text-t-primary' : 'text-11px text-t-tertiary'}
        />
      </span>
    </Tooltip>
    <ImportRowMeta
      sources={nested ? null : candidate.sources}
      sessionCount={candidate.session_count}
      lastActiveMs={candidate.last_active_ms}
    />
  </Checkbox>
);

type ToggleHeaderProps = {
  keys: ReadonlyArray<string>;
  selectedKeys: ReadonlySet<string>;
  onToggle: (keys: ReadonlyArray<string>, checked: boolean) => void;
  open: boolean;
  onOpenChange: (open: boolean) => void;
  title: string;
  meta?: React.ReactNode;
};

/** Group header: a tri-state checkbox plus a button that folds the rows. */
export const ImportGroupHeader: React.FC<ToggleHeaderProps> = ({
  keys,
  selectedKeys,
  onToggle,
  open,
  onOpenChange,
  title,
  meta,
}) => {
  const selectedCount = keys.filter((key) => selectedKeys.has(key)).length;
  return (
    <div className='flex items-center gap-8px rounded-8px px-8px py-6px hover:bg-fill-2'>
      <Checkbox
        checked={selectedCount === keys.length}
        indeterminate={selectedCount > 0 && selectedCount < keys.length}
        onChange={(checked: boolean) => onToggle(keys, checked)}
      />
      <Button
        type='text'
        className='!flex !h-auto min-w-0 flex-1 !items-center !justify-start !gap-6px !p-0'
        aria-expanded={open}
        onClick={() => onOpenChange(!open)}
      >
        <Right
          theme='outline'
          size={14}
          className={`shrink-0 text-t-secondary transition-transform ${open ? 'rotate-90' : ''}`}
        />
        <span className='truncate text-14px font-500 text-t-primary'>{title}</span>
        {meta}
      </Button>
    </div>
  );
};

type GroupProps = {
  group: OnboardingProjectGroup<IAgentProjectCandidate>;
  selectedKeys: ReadonlySet<string>;
  onToggle: (keys: ReadonlyArray<string>, checked: boolean) => void;
};

/** One repository: a single clone is a plain row, several fold under their remote. */
export const ImportRepositoryGroup: React.FC<GroupProps> = ({ group, selectedKeys, onToggle }) => {
  const [open, setOpen] = useState(true);
  const only = group.candidates[0];
  if (group.candidates.length === 1 && only !== undefined) {
    return (
      <ImportCandidateRow
        candidate={only}
        label={group.label}
        checked={selectedKeys.has(only.path)}
        onCheckedChange={(checked) => onToggle([only.path], checked)}
      />
    );
  }
  const sources = [...new Set(group.candidates.flatMap((candidate) => candidate.sources))];
  return (
    <div>
      <ImportGroupHeader
        keys={group.candidates.map((candidate) => candidate.path)}
        selectedKeys={selectedKeys}
        onToggle={onToggle}
        open={open}
        onOpenChange={setOpen}
        title={group.label}
        meta={<ImportRowMeta sources={sources} sessionCount={group.sessionCount} lastActiveMs={group.lastActiveMs} />}
      />
      {open
        ? group.candidates.map((candidate) => (
            <ImportCandidateRow
              key={candidate.path}
              candidate={candidate}
              nested
              checked={selectedKeys.has(candidate.path)}
              onCheckedChange={(checked) => onToggle([candidate.path], checked)}
            />
          ))
        : null}
    </div>
  );
};
