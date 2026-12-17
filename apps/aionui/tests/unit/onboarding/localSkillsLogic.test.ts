/**
 * @license
 * Copyright 2026 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import type { ILocalSkill, ILocalSkillScan } from '@/common/adapter/ipcBridge';
import {
  defaultLocalSelection,
  localSkillKey,
  needsHermesTools,
  selectableKeys,
  selectedLocalRefs,
  sourcesNotFound,
  sourcesWithSkills,
  withKeys,
} from '@/renderer/pages/settings/SkillsSettings/localImport/localSkillsLogic';
import { describe, expect, it } from 'vitest';

const skill = (name: string, tool: string, over: Partial<ILocalSkill> = {}): ILocalSkill => ({
  name,
  description: '',
  path: `/h/.${tool}/${name}`,
  sourceTool: tool,
  linkable: true,
  importStatus: 'new',
  importAs: name,
  mayNeedHermesTools: false,
  ...over,
});

const scan: ILocalSkillScan = {
  sources: [
    { sourceTool: 'claude', label: 'Claude', path: '/h/.claude', exists: true, skills: [skill('a', 'claude')] },
    {
      sourceTool: 'hermes',
      label: 'Hermes',
      path: '/h/.hermes',
      exists: true,
      skills: [
        skill('b', 'hermes'),
        skill('c', 'hermes', { importStatus: 'imported' }),
        skill('d', 'hermes', { linkable: false, unlinkableReason: 'outside_home' }),
      ],
    },
    { sourceTool: 'gemini', label: 'Gemini', path: '/h/.gemini', exists: false, skills: [] },
  ],
  missing: [],
};

describe('local skills selection', () => {
  it('ticks everything linkable that is not imported yet', () => {
    expect([...defaultLocalSelection(scan)].sort()).toEqual(
      [localSkillKey(skill('a', 'claude')), localSkillKey(skill('b', 'hermes'))].sort()
    );
  });

  it('turns the selection into import refs in scan order, never including unlinkable skills', () => {
    const all = new Set(scan.sources.flatMap((s) => s.skills.map(localSkillKey)));
    expect(selectedLocalRefs(scan, all).map((r) => r.path)).toEqual(['/h/.claude/a', '/h/.hermes/b', '/h/.hermes/c']);
    expect(selectedLocalRefs(scan, new Set())).toEqual([]);
  });

  it('only sources with skills are shown, and missing tools are named', () => {
    expect(sourcesWithSkills(scan).map((s) => s.label)).toEqual(['Claude', 'Hermes']);
    expect(sourcesNotFound(scan)).toEqual(['Gemini']);
  });

  it('a group checkbox controls only the skills that can be ticked', () => {
    expect(selectableKeys(scan.sources[1])).toHaveLength(2);
    const next = withKeys(new Set(['x']), selectableKeys(scan.sources[1]), true);
    expect(next.size).toBe(3);
    expect(withKeys(next, selectableKeys(scan.sources[1]), false)).toEqual(new Set(['x']));
  });

  it('flags a skill as needing Hermes tools only when every source is Hermes', () => {
    expect(needsHermesTools([{ sourceTool: 'hermes' }, { sourceTool: 'hermes' }])).toBe(true);
    expect(needsHermesTools([{ sourceTool: 'hermes' }, { sourceTool: 'claude' }])).toBe(false);
    expect(needsHermesTools(undefined, 'hermes')).toBe(true);
    expect(needsHermesTools([], 'claude')).toBe(false);
  });
});
