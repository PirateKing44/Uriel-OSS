/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import type { IBrowseShortcut } from '@/common/adapter/ipcBridge';
import { Button } from '@arco-design/web-react';
import { Computer, DocDetail, Download, FolderClose, FolderCode, History, Home } from '@icon-park/react';
import React from 'react';
import { useTranslation } from 'react-i18next';
import styles from './WebFsPicker.module.css';
import { baseName, samePath } from './webFsPickerUtils';

type PickerRailProps = {
  shortcuts: IBrowseShortcut[];
  recent: string[];
  currentPath: string | null;
  onNavigate: (path: string) => void;
};

const ICON_SIZE = 16;

const shortcutIcon = (label: string): React.ReactNode => {
  switch (label) {
    case 'Home':
      return <Home size={ICON_SIZE} />;
    case 'Desktop':
      return <Computer size={ICON_SIZE} />;
    case 'Documents':
      return <DocDetail size={ICON_SIZE} />;
    case 'Downloads':
      return <Download size={ICON_SIZE} />;
    case 'LocalProjects':
    case 'Projects':
      return <FolderCode size={ICON_SIZE} />;
    default:
      return <FolderClose size={ICON_SIZE} />;
  }
};

/** Left rail: the host's well-known folders, then recently used workspaces. */
const PickerRail: React.FC<PickerRailProps> = ({ shortcuts, recent, currentPath, onNavigate }) => {
  const { t } = useTranslation();

  // Server labels are stable English identifiers; translate the known ones.
  const shortcutLabel = (label: string): string => {
    switch (label) {
      case 'Home':
        return t('fileSelection.webFsPicker.shortcuts.home', { defaultValue: 'Home' });
      case 'Desktop':
        return t('fileSelection.webFsPicker.shortcuts.desktop', { defaultValue: 'Desktop' });
      case 'Documents':
        return t('fileSelection.webFsPicker.shortcuts.documents', { defaultValue: 'Documents' });
      case 'Downloads':
        return t('fileSelection.webFsPicker.shortcuts.downloads', { defaultValue: 'Downloads' });
      case 'LocalProjects':
        return t('fileSelection.webFsPicker.shortcuts.localProjects', { defaultValue: 'Local Projects' });
      case 'Projects':
        return t('fileSelection.webFsPicker.shortcuts.projects', { defaultValue: 'Projects' });
      default:
        return label;
    }
  };

  const itemClass = (path: string) =>
    currentPath && samePath(path, currentPath) ? `${styles.railItem} ${styles.railItemActive}` : styles.railItem;

  return (
    <nav className={styles.rail} aria-label={t('fileSelection.webFsPicker.places', { defaultValue: 'Places' })}>
      {shortcuts.length > 0 && (
        <div className={styles.railHeading}>{t('fileSelection.webFsPicker.places', { defaultValue: 'Places' })}</div>
      )}
      {shortcuts.map((shortcut) => (
        <Button
          key={`shortcut:${shortcut.path}`}
          type='text'
          size='small'
          className={itemClass(shortcut.path)}
          icon={shortcutIcon(shortcut.label)}
          title={shortcut.path}
          onClick={() => onNavigate(shortcut.path)}
        >
          {shortcutLabel(shortcut.label)}
        </Button>
      ))}
      {recent.length > 0 && (
        <div className={styles.railHeading}>{t('fileSelection.webFsPicker.recent', { defaultValue: 'Recent' })}</div>
      )}
      {recent.map((path) => (
        <Button
          key={`recent:${path}`}
          type='text'
          size='small'
          className={itemClass(path)}
          icon={<History size={ICON_SIZE} />}
          title={path}
          onClick={() => onNavigate(path)}
        >
          {baseName(path)}
        </Button>
      ))}
    </nav>
  );
};

export default PickerRail;
