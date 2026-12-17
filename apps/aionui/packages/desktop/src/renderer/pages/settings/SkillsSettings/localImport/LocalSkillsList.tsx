/**
 * @license
 * Copyright 2026 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import type { ILocalSkill, ILocalSkillScan, ILocalSkillSource } from '@/common/adapter/ipcBridge';
import { Checkbox, Tag } from '@arco-design/web-react';
import React from 'react';
import { useTranslation } from 'react-i18next';
import { localSkillKey, selectableKeys, sourcesNotFound, sourcesWithSkills, withKeys } from './localSkillsLogic';

type Props = {
  scan: ILocalSkillScan;
  /** Selection keys, see `localSkillKey`. */
  selected: ReadonlySet<string>;
  onSelectedChange: (next: ReadonlySet<string>) => void;
};

const SkillRow: React.FC<{ skill: ILocalSkill; checked: boolean; onChange: (checked: boolean) => void }> = ({
  skill,
  checked,
  onChange,
}) => {
  const { t } = useTranslation();
  return (
    <div
      className='flex items-start gap-10px rounded-8px px-8px py-6px hover:bg-fill-1'
      data-testid='local-skill-row'
      data-skill={skill.name}
      data-source={skill.sourceTool}
    >
      <Checkbox
        className='mt-2px'
        checked={checked}
        disabled={!skill.linkable}
        onChange={onChange}
        data-testid={`local-skill-check-${skill.sourceTool}-${skill.name}`}
      />
      <div className='flex min-w-0 flex-1 flex-col gap-2px'>
        <div className='flex flex-wrap items-center gap-6px'>
          <span className='text-14px font-600 text-t-primary'>{skill.name}</span>
          {skill.mayNeedHermesTools ? (
            <Tag size='small' color='orange' data-testid='badge-hermes-tools'>
              {t('settings.skillsHub.local.mayNeedHermes')}
            </Tag>
          ) : null}
          {skill.importStatus === 'imported' ? (
            <Tag size='small' color='green'>
              {t('settings.skillsHub.local.alreadyImported')}
            </Tag>
          ) : null}
          {skill.importStatus === 'conflict' ? (
            <Tag size='small' color='arcoblue'>
              {t('settings.skillsHub.local.renamedTo', { name: skill.importAs })}
            </Tag>
          ) : null}
        </div>
        {skill.description ? (
          <span className='line-clamp-2 text-12px text-t-secondary'>{skill.description}</span>
        ) : null}
        {!skill.linkable ? (
          <span className='text-12px text-warning-6'>
            {t(`settings.skillsHub.local.unlinkable.${skill.unlinkableReason ?? 'not_a_directory'}`, {
              defaultValue: t('settings.skillsHub.local.unlinkable.not_a_directory'),
            })}
          </span>
        ) : null}
      </div>
    </div>
  );
};

const SourceGroup: React.FC<{
  source: ILocalSkillSource;
  selected: ReadonlySet<string>;
  onSelectedChange: (next: ReadonlySet<string>) => void;
}> = ({ source, selected, onSelectedChange }) => {
  const { t } = useTranslation();
  const keys = selectableKeys(source);
  const ticked = keys.filter((key) => selected.has(key)).length;
  return (
    <div data-testid='local-skill-source' data-source={source.sourceTool} data-label={source.label}>
      <div className='flex items-center gap-8px px-8px py-6px'>
        <Checkbox
          checked={keys.length > 0 && ticked === keys.length}
          indeterminate={ticked > 0 && ticked < keys.length}
          disabled={keys.length === 0}
          onChange={(checked) => onSelectedChange(withKeys(selected, keys, checked))}
          data-testid={`local-skill-source-check-${source.label}`}
        />
        <span className='text-13px font-600 text-t-primary'>{source.label}</span>
        <span className='ml-auto shrink-0 text-12px text-t-secondary'>
          {t('settings.skillsHub.local.skillCount', { n: source.skills.length })}
        </span>
      </div>
      {source.skills.map((skill) => (
        <SkillRow
          key={localSkillKey(skill)}
          skill={skill}
          checked={selected.has(localSkillKey(skill))}
          onChange={(checked) => onSelectedChange(withKeys(selected, [localSkillKey(skill)], checked))}
        />
      ))}
    </div>
  );
};

/**
 * The scan result, grouped by source (Claude, Codex, Hermes and its profiles,
 * Claude plugins, the agents folder), with a checkbox per skill. Shared by the
 * onboarding step and the Skills hub.
 */
const LocalSkillsList: React.FC<Props> = ({ scan, selected, onSelectedChange }) => {
  const { t } = useTranslation();
  const notFound = sourcesNotFound(scan);
  return (
    <div className='flex flex-col gap-8px'>
      <div
        className='flex max-h-[min(26rem,50vh)] flex-col gap-6px overflow-y-auto rounded-12px border border-solid border-border-2 p-6px'
        data-testid='local-skills-list'
      >
        {sourcesWithSkills(scan).map((source) => (
          <SourceGroup
            key={`${source.sourceTool}:${source.path}`}
            source={source}
            selected={selected}
            onSelectedChange={onSelectedChange}
          />
        ))}
      </div>
      {scan.missing.length > 0 ? (
        <div
          className='flex flex-col gap-4px rounded-12px border border-solid border-border-2 p-8px'
          data-testid='local-skills-missing'
        >
          <span className='text-13px font-600 text-t-primary'>{t('settings.skillsHub.local.missingSection')}</span>
          <span className='text-12px text-t-tertiary'>{t('settings.skillsHub.local.missingHint')}</span>
          {scan.missing.map((skill) => (
            <div key={skill.name} className='flex items-center gap-6px text-13px text-t-secondary'>
              <span>{skill.name}</span>
              <Tag size='small' color='red'>
                {t('settings.skillsHub.local.missing')}
              </Tag>
            </div>
          ))}
        </div>
      ) : null}
      {notFound.length > 0 ? (
        <span className='text-12px text-t-tertiary'>
          {t('settings.skillsHub.local.notFound', { names: notFound.join(', ') })}
        </span>
      ) : null}
    </div>
  );
};

export default LocalSkillsList;
