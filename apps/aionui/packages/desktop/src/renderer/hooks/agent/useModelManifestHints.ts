/**
 * Asks aioncore's model manifest which listed models are legacy/new and which catalog models
 * the installed CLI is too old to offer ("needs a newer CLI"). Never blocks the picker: while the
 * request is pending, or if it fails, the picker shows exactly the CLI's own list.
 */
import { httpPost } from '@/common/adapter/httpBridge';
import useSWR from 'swr';
import type { ManifestDriver, UpdateRequiredModel } from '@renderer/utils/model/providerUpdateRequired';

export type AnnotatedModel = { slug: string; isLegacy: boolean; isDefault: boolean; badgeNew: boolean };

export type ModelManifestHints = {
  models: AnnotatedModel[];
  updateRequiredModels: UpdateRequiredModel[];
  installedVersion: string | null;
};

type AnnotateRequest = { driver: ManifestDriver; models: { slug: string; name?: string }[] };

const annotateModels = httpPost<ModelManifestHints, AnnotateRequest>('/api/model-manifest/annotate');

const EMPTY: ModelManifestHints = { models: [], updateRequiredModels: [], installedVersion: null };

export function useModelManifestHints(
  driver: ManifestDriver | undefined,
  modelIds: readonly string[]
): ModelManifestHints {
  const key = driver ? ['model-manifest-hints', driver, ...modelIds] : null;
  const { data } = useSWR(
    key,
    // A failed lookup is not an error state: the picker just shows the CLI's own list.
    () => annotateModels.invoke({ driver: driver!, models: modelIds.map((slug) => ({ slug })) }).catch(() => EMPTY),
    { revalidateOnFocus: false, shouldRetryOnError: false, dedupingInterval: 60_000 }
  );
  return data ?? EMPTY;
}
