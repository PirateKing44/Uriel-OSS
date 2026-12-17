/**
 * Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
 * fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159:
 * packages/client/ui-open-in-app/src/client/OpenTargetButton.tsx (`ApplicationIcon`).
 */
import { FolderOpen } from '@icon-park/react';
import React, { useState } from 'react';
import { openInAppIconUrl } from './openInApps';

/** One application image with a fallback glyph when the host serves no icon. */
const OpenInAppIcon: React.FC<{ appId: string; size?: number }> = ({ appId, size = 16 }) => {
  const [failed, setFailed] = useState(false);
  if (failed) return <FolderOpen theme='outline' size={size} />;
  return (
    <img
      src={openInAppIconUrl(appId)}
      width={size}
      height={size}
      alt=''
      draggable={false}
      style={{ objectFit: 'contain' }}
      onError={() => setFailed(true)}
    />
  );
};

export default OpenInAppIcon;
