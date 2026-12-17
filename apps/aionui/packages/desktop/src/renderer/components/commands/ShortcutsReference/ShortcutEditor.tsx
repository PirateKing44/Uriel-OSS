/**
 * Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
 * `fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159`: packages/client/ui-shortcuts/src/client/Editor.tsx
 * Uriel changes: Arco Design controls, react-i18next keys, localStorage-only storage, no native chord recording.
 */
import { Button } from '@arco-design/web-react';
import classNames from 'classnames';
import React, { useEffect, useId, useLayoutEffect, useRef, useState } from 'react';
import type { ShortcutsService } from '@/renderer/utils/commands/shortcuts/app/service';
import type {
  ShortcutBinding,
  ShortcutCommandId,
  ShortcutConfigSnapshot,
  ShortcutEdit,
  ShortcutPlatform,
  ShortcutRevision,
  ShortcutRuntime,
} from '@/renderer/utils/commands/shortcuts/protocol';
import { observeComposition } from '@/renderer/utils/commands/shortcuts/dom';
import type { ShortcutCatalogEntry, ShortcutFixedCatalogEntry } from '@/renderer/utils/commands/shortcuts/types';
import { shortcutFailure, shortcutReadFailure, type ShortcutsT } from './feedback';
import ShortcutKeys from './ShortcutKeys';
import css from './ShortcutsReference.module.css';

export type EditorProps = {
  target: ShortcutCatalogEntry;
  config: ShortcutConfigSnapshot;
  catalog: readonly ShortcutCatalogEntry[];
  fixed: readonly ShortcutFixedCatalogEntry[];
  platform: ShortcutPlatform;
  runtime: ShortcutRuntime;
  edit: ShortcutsService['edit'];
  recording: ShortcutsService['recording'];
  describeBinding: ShortcutsService['describeBinding'];
  t: ShortcutsT;
  onClose(this: void): void;
  onSaved(this: void): void;
  onError(this: void, message: string): void;
};

/**
 * Save a released physical combination against the configuration the user reviewed.
 * @param props - command, accepted snapshots, and storage/feedback callbacks.
 * @returns inline command controls; failures retain the draft and allow another recording.
 */
export function ShortcutEditor({
  target,
  config,
  catalog,
  fixed,
  onClose,
  onSaved,
  onError,
  edit,
  recording,
  describeBinding,
  runtime,
  platform,
  t,
}: EditorProps) {
  const [revision, setRevision] = useState<ShortcutRevision>(config.revision);
  const [candidate, setCandidate] = useState<ShortcutBinding | null>(null);
  const [captured, setCaptured] = useState(false);
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState('');
  const [retry, setRetry] = useState<ShortcutBinding | null>(null);
  const descriptionId = useId();
  const recorder = useRef<HTMLButtonElement | null>(null);
  const mounted = useRef(true);
  const writing = useRef(false);
  const restart = useRef(() => {});
  // The Electron renderer has no native chord bridge, so chords (two non-modifier keys) are never recorded.
  const desktopChords = false;
  const targetId = target.id;
  const stale = revision !== config.revision;
  const report = (text: string): void => {
    setMessage(text);
    onError(text);
  };
  const save = async (operation: ShortcutEdit, reviewedRevision = revision): Promise<void> => {
    if (writing.current) return;
    writing.current = true;
    setBusy(true);
    const result = await edit(operation, reviewedRevision);
    if (!mounted.current) return;
    writing.current = false;
    setBusy(false);
    if (result.status === 'saved') onSaved();
    else {
      setRetry(operation.type === 'set' ? operation.binding : null);
      report(shortcutFailure(result, [...catalog, ...fixed], t));
    }
  };
  const capture = (binding: ShortcutBinding, id: ShortcutCommandId): void => {
    setCandidate(binding);
    setCaptured(true);
    setRetry(null);
    const described = describeBinding(binding);
    const conflicts = described.conflicts
      .filter((value) => value !== id)
      .map((value) => [...catalog, ...fixed].find((row) => row.id === value)?.label ?? value);
    if (described.issue !== null) {
      report(t(described.issue));
      return;
    }
    if (conflicts.length > 0) {
      report(t('conflict', { commands: conflicts.join(', ') }));
      return;
    }
    if (stale) {
      setRetry(binding);
      report(t('stale'));
      return;
    }
    if (config.status !== 'ready') {
      report(config.status === 'loading' ? t('not-ready') : shortcutReadFailure(config, t));
      return;
    }
    void save({ type: 'set', id, binding });
  };
  const handlers = useRef({ capture, report, onClose });
  useLayoutEffect(() => {
    handlers.current = { capture, report, onClose };
  });
  useEffect(() => {
    mounted.current = true;
    return () => {
      mounted.current = false;
    };
  }, []);
  useEffect(() => {
    void recording(true);
    const composition = observeComposition(document);
    let pending: ShortcutBinding | null = null;
    let dead = false;
    const reset = (): void => {
      pending = null;
      dead = false;
    };
    restart.current = reset;
    const down = (event: KeyboardEvent): void => {
      if (composition.guards(event) || event.getModifierState('AltGraph')) return;
      if (event.key === 'Escape' && !event.ctrlKey && !event.altKey && !event.metaKey && !event.shiftKey) {
        event.preventDefault();
        event.stopPropagation();
        if (!event.repeat && !writing.current) handlers.current.onClose();
        return;
      }
      const commandDeadKey =
        runtime === 'web' &&
        platform === 'macos' &&
        document.activeElement === recorder.current &&
        event.code === 'KeyN' &&
        event.metaKey &&
        event.altKey &&
        !event.ctrlKey &&
        !event.shiftKey;
      if (event.key === 'Dead' && !commandDeadKey) {
        dead = true;
        return;
      }
      if (dead) {
        dead = false;
        return;
      }
      const modifiers = (['control', 'alt', 'shift', 'meta'] as const).filter(
        (value) => ({ control: event.ctrlKey, alt: event.altKey, shift: event.shiftKey, meta: event.metaKey })[value]
      );
      const recordTab = (platform === 'macos' || platform === 'windows') && modifiers.length >= 3;
      if (document.activeElement !== recorder.current || (event.key === 'Tab' && !recordTab)) return;
      event.preventDefault();
      event.stopPropagation();
      if (writing.current || event.repeat) return;
      if (/^(Control|Alt|Shift|Meta)(Left|Right)$/u.test(event.code)) return;
      try {
        pending = describeBinding({ code: event.code, modifiers }).binding;
        setCandidate(pending);
        setCaptured(false);
        setMessage('');
        setRetry(null);
      } catch (_error) {
        pending = null;
        handlers.current.report(t('unsupported-key'));
      }
    };
    const up = (event: KeyboardEvent): void => {
      const binding =
        pending !== null &&
        (pending.code === event.code ||
          pending.modifiers.some((modifier) => modifier === event.code.replace(/(Left|Right)$/u, '').toLowerCase()))
          ? pending
          : null;
      if (binding !== null) pending = null;
      if (binding === null) return;
      handlers.current.capture(binding, targetId);
    };
    const blur = (): void => {
      reset();
    };
    document.addEventListener('keydown', down, true);
    document.addEventListener('keyup', up, true);
    window.addEventListener('blur', blur);
    return () => {
      composition.dispose();
      document.removeEventListener('keydown', down, true);
      document.removeEventListener('keyup', up, true);
      window.removeEventListener('blur', blur);
      void recording(false).catch(() => {
        /* The owning window may already be closed. */
      });
    };
  }, [describeBinding, recording, t, targetId, runtime, platform]);
  useEffect(() => {
    recorder.current?.focus({ preventScroll: true });
  }, []);
  const readonly = busy || stale || config.status !== 'ready';
  const review = stale && (
    <div className={css.review}>
      <span>{t('stale')}</span>
      <Button
        type='text'
        size='mini'
        className={css.inlineAction}
        disabled={busy}
        onClick={() => {
          setRevision(config.revision);
          setMessage('');
        }}
      >
        {t('review')}
      </Button>
    </div>
  );
  const help =
    message ||
    (desktopChords
      ? ''
      : t(
          runtime === 'web'
            ? platform === 'windows'
              ? 'windows-web-help'
              : platform === 'macos'
                ? 'macos-web-help'
                : 'web-help'
            : 'record-help'
        ));
  return (
    <div
      className={css.inlineEditor}
      role='group'
      aria-label={target.label}
      data-shortcut-modal='shortcut-edit'
      aria-busy={busy}
    >
      <div className={css.inlineControls}>
        <Button
          type='text'
          size='mini'
          className={css.inlineAction}
          disabled={readonly}
          onClick={() => void save({ type: 'reset', id: target.id })}
        >
          {t('reset')}
        </Button>
        {target.binding !== null && (
          <Button
            type='text'
            size='mini'
            className={css.inlineAction}
            disabled={readonly}
            onClick={() => void save({ type: 'set', id: target.id, binding: null })}
          >
            {t('clear')}
          </Button>
        )}
        <Button
          ref={recorder as React.Ref<unknown>}
          size='mini'
          className={classNames(css.recorder, message && css.invalid)}
          aria-label={t('record')}
          aria-invalid={message !== ''}
          aria-describedby={descriptionId}
          onBlur={() => {
            restart.current();
          }}
          onClick={() => {
            if (!writing.current) {
              restart.current();
              setCaptured(false);
              setMessage('');
              setRetry(null);
            }
          }}
        >
          {captured && message === '' ? (
            <ShortcutKeys keys={describeBinding(candidate).keys} className={css.recorded} />
          ) : (
            t('record')
          )}
        </Button>
      </div>
      <span id={descriptionId} className={css.srOnly}>
        {help}
      </span>
      {review}
      {retry !== null && !stale && (
        <Button
          type='text'
          size='mini'
          className={css.inlineAction}
          disabled={readonly}
          onClick={() => capture(retry, target.id)}
        >
          {t('retry-save')}
        </Button>
      )}
    </div>
  );
}
