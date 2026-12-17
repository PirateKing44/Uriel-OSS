/**
 * @license
 * Copyright 2026 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import type { ILocalSkill, ILocalSkillRef, ILocalSkillScan, ILocalSkillSource } from '@/common/adapter/ipcBridge';

/** Selection key of one scanned skill: the tool plus its folder. */
export const localSkillKey = (skill: Pick<ILocalSkill, 'sourceTool' | 'path'>): string =>
  `${skill.sourceTool}::${skill.path}`;

/** Sources that have something to show, in scan order. */
export const sourcesWithSkills = (scan: ILocalSkillScan): ILocalSkillSource[] =>
  scan.sources.filter((source) => source.skills.length > 0);

/** Labels of the sources that were looked for but are not on this computer. */
export const sourcesNotFound = (scan: ILocalSkillScan): string[] =>
  scan.sources.filter((source) => !source.exists).map((source) => source.label);

/** Skills that can be linked at all (the rest are listed but disabled). */
export const linkableSkills = (scan: ILocalSkillScan): ILocalSkill[] =>
  scan.sources.flatMap((source) => source.skills.filter((skill) => skill.linkable));

/** Everything linkable that is not already in the library, all ticked. */
export const defaultLocalSelection = (scan: ILocalSkillScan): Set<string> =>
  new Set(
    linkableSkills(scan)
      .filter((skill) => skill.importStatus !== 'imported')
      .map(localSkillKey)
  );

/** The `import-local` request body for the ticked skills, in scan order. */
export const selectedLocalRefs = (scan: ILocalSkillScan, selected: ReadonlySet<string>): ILocalSkillRef[] =>
  linkableSkills(scan)
    .filter((skill) => selected.has(localSkillKey(skill)))
    .map((skill) => ({ sourceTool: skill.sourceTool, path: skill.path }));

/** Keys a group checkbox controls: the skills of that source that can be ticked. */
export const selectableKeys = (source: ILocalSkillSource): string[] =>
  source.skills.filter((skill) => skill.linkable).map(localSkillKey);

/** Tick or untick several keys at once, leaving the rest of the selection alone. */
export const withKeys = (selected: ReadonlySet<string>, keys: readonly string[], checked: boolean): Set<string> => {
  const next = new Set(selected);
  for (const key of keys) {
    if (checked) next.add(key);
    else next.delete(key);
  }
  return next;
};

/** A skill that is only found in Hermes may lean on Hermes' own tools. */
export const needsHermesTools = (sources: ReadonlyArray<{ sourceTool: string }> | undefined, tool?: string): boolean =>
  sources && sources.length > 0 ? sources.every((source) => source.sourceTool === 'hermes') : tool === 'hermes';
