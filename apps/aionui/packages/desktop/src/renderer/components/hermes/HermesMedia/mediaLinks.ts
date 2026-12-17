/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { withDownload } from '@renderer/pages/hermes/logic/media';
import { openExternalUrl, resolveBackendAssetUrl } from '@renderer/utils/platform';

/** The host's relative media URL, made absolute where the renderer is not same-origin (Electron). */
export function mediaSrc(url: string): string {
  return resolveBackendAssetUrl(url) ?? url;
}

/** Save a file: the host answers `download=1` with `Content-Disposition: attachment`. */
export function downloadMedia(url: string, name: string): void {
  const anchor = document.createElement('a');
  // Blob previews (the user's own images) download as they are.
  anchor.href = url.startsWith('blob:') ? url : mediaSrc(withDownload(url));
  anchor.download = name;
  anchor.rel = 'noopener';
  document.body.appendChild(anchor);
  anchor.click();
  anchor.remove();
}

/** Open a file in a new tab (web) or the system viewer (desktop), e.g. a PDF. */
export function openMedia(url: string): void {
  void openExternalUrl(mediaSrc(url)).catch((): void => undefined);
}
