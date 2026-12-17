/**
 * Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
 * `fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159`: packages/client/ui-shortcuts/src/client/Reference.tsx
 * Uriel changes: Arco Design controls, react-i18next keys, localStorage-only storage, no native chord recording.
 */
import { Button, Input, Message, Modal } from '@arco-design/web-react';
import { Close, Edit, Refresh, Search } from '@icon-park/react';
import type { RefInputType } from '@arco-design/web-react/es/Input/interface';
import React, { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState } from 'react';
import { getShortcutsService } from '@/renderer/utils/commands/shortcuts/app/service';
import {
  closeShortcutsReference,
  searchShortcutsReference,
  useShortcutsReference,
} from '@/renderer/utils/commands/shortcuts/app/referenceStore';
import { rankByName } from '@/renderer/utils/commands/shortcuts/app/rankByName';
import { useSnapshot } from '@/renderer/utils/commands/shortcuts/store';
import type { ShortcutCatalogEntry } from '@/renderer/utils/commands/shortcuts/types';
import { fixedCommands } from './fixedCommands';
import { shortcutFailure, shortcutReadFailure } from './feedback';
import { ShortcutEditor } from './ShortcutEditor';
import ShortcutKeys from './ShortcutKeys';
import { useShortcutsT } from './useShortcutsT';
import css from './ShortcutsReference.module.css';

/** Core reference positions are independent of labels and registration order. */
const coreActionOrder = new Map<string, number>(
  [
    'shortcuts.open',
    'palette.open',
    'session.new',
    'sidebar.left.toggle',
    'workspace.toggle',
    'session.next',
    'session.previous',
    'search.history',
    'chat.find',
    'session.archive',
    'scheduled.open',
    'settings.open',
    'theme.toggle',
  ].map((id, index) => [id, index])
);

/**
 * Render core actions in product order, then other commands by ID within each group. Search relevance takes precedence.
 * @returns the single reference dialog when open.
 */
export function ShortcutsReference() {
  const service = getShortcutsService();
  const { registry, describeBinding, edit, recording } = service;
  const { runtime, platform } = registry;
  const t = useShortcutsT();
  const { open, query, focusRequest } = useShortcutsReference();
  const catalog = useSnapshot(registry.catalog);
  const config = useSnapshot(registry.config);
  const fixedCatalog = useSnapshot(registry.fixedCatalog);
  const [target, setTarget] = useState<ShortcutCatalogEntry | null>(null);
  const [resetRevision, setResetRevision] = useState<typeof config.revision | null>(null);
  const [busy, setBusy] = useState(false);
  const mounted = useRef(true);
  const search = useRef<RefInputType | null>(null);
  const dialogRef = useRef<HTMLDivElement | null>(null);
  useEffect(() => {
    mounted.current = true;
    return () => {
      mounted.current = false;
    };
  }, []);
  // Fixed rows are owned by this dialog's integration, like DeepSeek Harness's `fixedCommands`.
  // Labels read the latest `t` when the catalog refreshes (on language change), so the rows register once.
  const latestT = useRef(t);
  latestT.current = t;
  useEffect(() => {
    const disposers = fixedCommands((key, params) => latestT.current(key, params), platform).map((command) =>
      service.registerFixed(command)
    );
    return () => {
      for (const dispose of disposers) dispose();
    };
  }, [service, platform]);
  const notify = useCallback((text: string, error = false): void => {
    if (error) Message.error({ content: text, id: 'shortcuts-error' });
    else Message.success({ content: text, id: 'shortcuts-saved' });
  }, []);
  useEffect(() => {
    if (open && config.status === 'unreadable') notify(shortcutReadFailure(config, t), true);
  }, [open, config, notify, t]);
  const closeEditor = (): void => {
    setTarget(null);
    search.current?.focus();
  };
  const closeReference = (): void => {
    if (busy) return;
    if (resetRevision !== null) setResetRevision(null);
    else if (target !== null) closeEditor();
    else closeShortcutsReference();
  };
  useEffect(() => {
    if (!open) {
      setResetRevision(null);
      setTarget(null);
    }
  }, [open]);
  const persist: typeof edit = async (...args) => {
    setBusy(true);
    const result = await edit(...args);
    if (mounted.current) setBusy(false);
    return result;
  };
  const resetAll = async (): Promise<void> => {
    if (resetRevision === null) return;
    const result = await persist({ type: 'reset-all' }, resetRevision);
    if (!mounted.current) return;
    if (result.status === 'saved' || result.status === 'stale') setResetRevision(null);
    notify(
      result.status === 'saved'
        ? t('reset-saved')
        : result.status === 'write-failed'
          ? t('reset-failed')
          : shortcutFailure(result, catalog, t),
      result.status !== 'saved'
    );
  };
  useLayoutEffect(() => {
    if (open) search.current?.focus();
  }, [open, focusRequest]);
  // Search matches the label, aliases and keys ("cmd k", "⌘K", "Meta+K").
  const entries = useMemo(
    () =>
      [
        ...catalog.map((row) => ({
          ...row,
          names: [
            ...row.aliases,
            row.keys.filter((key) => key !== '+').join('+'),
            row.keys.filter((key) => key !== '+').join(''),
            row.aria ?? '',
            row.aria?.replace('Meta', 'Cmd') ?? '',
          ],
          group: 'application' as const,
        })),
        ...fixedCatalog.map((row) => ({ ...row, names: [row.id, row.keys.join(' ')] })),
      ].toSorted(
        (left, right) =>
          (coreActionOrder.get(left.id) ?? coreActionOrder.size) -
            (coreActionOrder.get(right.id) ?? coreActionOrder.size) ||
          Number(left.id > right.id) - Number(left.id < right.id)
      ),
    [catalog, fixedCatalog]
  );
  const matches = useMemo(() => {
    const ranked = rankByName(
      entries.flatMap((row) => row.names.map((name) => ({ name, label: row.label, row }))),
      query.trim()
    );
    return [...new Set(ranked.map((match) => match.row))];
  }, [entries, query]);
  const modifiedCount = Object.keys(config.document.profiles[`${runtime}:${platform}`] ?? {}).length;
  const editorProps = {
    config,
    catalog,
    fixed: fixedCatalog,
    platform,
    runtime,
    edit: persist,
    recording,
    describeBinding,
    t,
    onClose: closeEditor,
    onSaved: () => {
      notify(t('saved'));
      closeEditor();
    },
    onError: (message: string) => {
      notify(message, true);
    },
  };
  return (
    <>
      <Modal
        visible={open}
        onCancel={closeReference}
        footer={null}
        title={null}
        closable={false}
        autoFocus={false}
        unmountOnExit
        alignCenter
        className={css.dialog}
        getPopupContainer={() => document.body}
      >
        <div
          ref={dialogRef}
          className={css.contents}
          data-shortcut-modal='shortcuts'
          onPointerDownCapture={(event) => {
            if (
              target === null ||
              busy ||
              !(event.target instanceof Element) ||
              event.target.closest('button, input, a, [contenteditable="true"], [role="group"]') !== null
            )
              return;
            event.preventDefault();
            closeEditor();
          }}
        >
          <header className={css.header}>
            <h2 className={css.title}>{t('title')}</h2>
            <Button
              type='text'
              shape='circle'
              className={css.close}
              aria-label={t('close')}
              disabled={busy}
              icon={<Close theme='outline' size={14} />}
              onClick={closeReference}
            />
          </header>
          <div className={css.searchRow} role='search' aria-label={t('search')}>
            <Input
              ref={search}
              className={css.search}
              prefix={<Search theme='outline' size={14} />}
              allowClear
              aria-label={t('search')}
              placeholder={t('search')}
              value={query}
              onChange={searchShortcutsReference}
            />
          </div>
          <div className={css.list} aria-busy={config.status === 'loading'}>
            {(['application', 'input', 'menus'] as const).map((group) => {
              const rows = matches.filter((row) => row.group === group);
              if (rows.length === 0) return null;
              return (
                <section key={group} aria-label={t(group)}>
                  {group !== 'application' && <h3 className={css.group}>{t(group)}</h3>}
                  <ul className={css.rows}>
                    {rows.map((row) => (
                      <li key={row.id} className={css.row}>
                        {'modified' in row && target?.id !== row.id && (
                          <Button
                            type='text'
                            long
                            className={css.rowButton}
                            aria-label={t('edit-label', { command: row.label })}
                            disabled={busy || config.status !== 'ready'}
                            onClick={() => {
                              setTarget(row);
                            }}
                          />
                        )}
                        <span className={css.commandLabel}>{row.label}</span>
                        <span className={css.binding}>
                          {'modified' in row ? (
                            target?.id === row.id ? (
                              <ShortcutEditor key={row.id} target={row} {...editorProps} />
                            ) : (
                              <>
                                <span className={css.rowActions}>
                                  <Edit theme='outline' size={12} />
                                </span>
                                {row.keys.length === 0 ? (
                                  <span className={css.unbound}>{t('unbound')}</span>
                                ) : (
                                  <ShortcutKeys keys={row.keys} className={css.keyBadge} />
                                )}
                              </>
                            )
                          ) : (
                            <ShortcutKeys keys={row.keys} className={css.fixedKeyBadge} />
                          )}
                        </span>
                      </li>
                    ))}
                  </ul>
                </section>
              );
            })}
            {matches.length === 0 && (
              <p className={css.hint} role='status'>
                {t('empty')}
              </p>
            )}
          </div>
          <footer className={css.footer}>
            <Button
              type='text'
              className={css.resetAll}
              disabled={busy || config.status !== 'ready' || modifiedCount === 0}
              icon={<Refresh theme='outline' size={12} />}
              onClick={() => {
                setTarget(null);
                setResetRevision(config.revision);
              }}
            >
              {t('reset-all')}
            </Button>
            {modifiedCount > 0 && (
              <span className={css.modifiedCount}>{t('modified-count', { count: modifiedCount })}</span>
            )}
          </footer>
        </div>
      </Modal>
      <Modal
        visible={open && resetRevision !== null}
        title={t('reset-title')}
        closeIcon={null}
        okText={t('reset')}
        cancelText={t('cancel')}
        okButtonProps={{ disabled: busy || config.status !== 'ready' }}
        cancelButtonProps={{ disabled: busy }}
        onOk={() => void resetAll()}
        onCancel={() => {
          if (!busy) setResetRevision(null);
        }}
        alignCenter
        getPopupContainer={() => document.body}
      >
        <div data-shortcut-modal='shortcuts-reset'>{t('reset-description')}</div>
      </Modal>
    </>
  );
}

export default ShortcutsReference;
