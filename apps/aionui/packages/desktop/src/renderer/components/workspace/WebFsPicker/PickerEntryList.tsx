/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { Button, Spin } from '@arco-design/web-react';
import { FileText, FolderClose, Right } from '@icon-park/react';
import React, { useEffect } from 'react';
import { useTranslation } from 'react-i18next';
import styles from './WebFsPicker.module.css';
import type { PickerEntry } from './webFsPickerUtils';

type PickerEntryListProps = {
  entries: PickerEntry[];
  cursor: string | null;
  checked: string[];
  loading: boolean;
  /** `null` = no error; `''` = failed without a server message. */
  error: string | null;
  filter: string;
  fileMode: boolean;
  listRef: React.RefObject<HTMLDivElement | null>;
  onSelect: (entry: PickerEntry) => void;
  onActivate: (entry: PickerEntry) => void;
  onKeyDown: (event: React.KeyboardEvent<HTMLElement>) => void;
  onGoHome: () => void;
};

const rowId = (path: string): string => `web-fs-picker-row-${encodeURIComponent(path)}`;

/** Folder (and, in file mode, file) rows with a single keyboard cursor. */
const PickerEntryList: React.FC<PickerEntryListProps> = ({
  entries,
  cursor,
  checked,
  loading,
  error,
  filter,
  fileMode,
  listRef,
  onSelect,
  onActivate,
  onKeyDown,
  onGoHome,
}) => {
  const { t } = useTranslation();
  // Keep the keyboard cursor in view as it moves.
  useEffect(() => {
    if (!cursor) return;
    document.getElementById(rowId(cursor))?.scrollIntoView?.({ block: 'nearest' });
  }, [cursor]);

  const renderState = (): React.ReactNode => {
    if (loading) {
      return (
        <div className={styles.state}>
          <Spin />
        </div>
      );
    }
    if (error !== null) {
      return (
        <div className={`${styles.state} ${styles.stateError}`} role='alert'>
          <span>
            {error || t('fileSelection.webFsPicker.loadFailed', { defaultValue: 'Cannot open this directory' })}
          </span>
          <Button size='small' onClick={onGoHome}>
            {t('fileSelection.webFsPicker.goHome', { defaultValue: 'Go to home folder' })}
          </Button>
        </div>
      );
    }
    if (entries.length === 0) {
      return (
        <div className={styles.state}>
          {filter
            ? t('fileSelection.webFsPicker.noMatches', {
                defaultValue: 'Nothing matches "{{filter}}"',
                filter,
              })
            : fileMode
              ? t('fileSelection.webFsPicker.empty', { defaultValue: 'Nothing here' })
              : t('fileSelection.webFsPicker.emptyFolders', { defaultValue: 'No folders here' })}
        </div>
      );
    }
    return null;
  };

  const state = renderState();

  return (
    <div
      ref={listRef}
      className={styles.list}
      role='listbox'
      tabIndex={0}
      aria-label={t('fileSelection.webFsPicker.listLabel', { defaultValue: 'Folders' })}
      aria-activedescendant={cursor && !state ? rowId(cursor) : undefined}
      aria-multiselectable={fileMode && checked.length > 0 ? true : undefined}
      onKeyDown={onKeyDown}
    >
      {state ??
        entries.map((entry) => {
          const active = entry.path === cursor;
          const isChecked = checked.includes(entry.path);
          const className = [styles.row, active ? styles.rowActive : '', isChecked ? styles.rowChecked : '']
            .filter(Boolean)
            .join(' ');
          return (
            <div
              key={entry.path}
              id={rowId(entry.path)}
              role='option'
              aria-selected={active || isChecked}
              className={className}
              title={entry.path}
              onClick={() => onSelect(entry)}
              onDoubleClick={() => onActivate(entry)}
            >
              <span className={styles.rowIcon}>{entry.isDir ? <FolderClose size={16} /> : <FileText size={16} />}</span>
              <span className={styles.rowName}>{entry.name}</span>
              {entry.isSymlink && (
                <span
                  className={styles.badge}
                  title={t('fileSelection.webFsPicker.symlinkTooltip', { defaultValue: 'Symbolic link' })}
                >
                  {t('fileSelection.webFsPicker.symlink', { defaultValue: 'Link' })}
                </span>
              )}
              {entry.isDir && (
                <Button
                  type='text'
                  size='mini'
                  icon={<Right size={14} />}
                  aria-label={t('fileSelection.webFsPicker.openFolder', {
                    defaultValue: 'Open folder {{name}}',
                    name: entry.name,
                  })}
                  onClick={(event) => {
                    event.stopPropagation();
                    onActivate(entry);
                  }}
                />
              )}
            </div>
          );
        })}
    </div>
  );
};

export default PickerEntryList;
