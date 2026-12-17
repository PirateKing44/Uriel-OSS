/**
 * Adapted from T3 Code (MIT, © 2026 T3 Tools Inc.), commit
 * `dc7270581800518b9d7d4db6c8e13852067c8c2d`:
 * `packages/client-runtime/src/providerUpdateRequiredModels.ts`
 * (`formatProviderUpdateRequiredNotice`). It returns the parts of the "Update <CLI> to vX or newer
 * to use <models>" notice so the UI can translate the sentence; the search filter and highest-
 * `minVersion` selection are unchanged.
 */
import { compareSemverVersions } from './semver';

/** A catalog model the installed CLI is too old to offer (`UpdateRequiredModel` in the Rust API). */
export type UpdateRequiredModel = {
  slug: string;
  name: string;
  badgeNew: boolean;
  minVersion: string;
};

export type ManifestDriver = 'claudeAgent' | 'codex';

/** ACP backend names of the two agents the manifest covers. */
export function manifestDriverForBackend(backend: string | undefined | null): ManifestDriver | undefined {
  if (backend === 'claude') return 'claudeAgent';
  if (backend === 'codex') return 'codex';
  return undefined;
}

export type UpdateRequiredNotice = {
  driver: ManifestDriver;
  /** With a leading `v`. */
  version: string;
  /** Model names joined as "A", "A and B" or "A, B, and C". */
  names: string;
};

function formatModelList(names: readonly string[]): string {
  if (names.length <= 2) return names.join(' and ');
  return `${names.slice(0, -1).join(', ')}, and ${names[names.length - 1]}`;
}

export function summarizeUpdateRequired(
  driver: ManifestDriver,
  updateRequiredModels: readonly UpdateRequiredModel[],
  searchQuery = ''
): UpdateRequiredNotice | null {
  const query = searchQuery.trim().toLocaleLowerCase();
  const models = updateRequiredModels.filter(
    (model) =>
      query.length === 0 ||
      model.name.toLocaleLowerCase().includes(query) ||
      model.slug.toLocaleLowerCase().includes(query)
  );
  if (models.length === 0) return null;
  const minVersion = models
    .map((model) => model.minVersion)
    .reduce((highest, version) => (compareSemverVersions(version, highest) > 0 ? version : highest));
  return {
    driver,
    version: minVersion.startsWith('v') ? minVersion : `v${minVersion}`,
    names: formatModelList(models.map((model) => model.name)),
  };
}
