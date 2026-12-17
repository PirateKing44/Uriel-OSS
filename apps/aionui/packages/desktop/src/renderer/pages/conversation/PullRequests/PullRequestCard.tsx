/**
 * One linked pull request as a card: title and state, a one-line CI summary,
 * and (expanded) checks, review, merge state, and the two user-confirmed
 * actions, Mark ready and Merge. Neither action ever runs without a click.
 *
 * Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
 * fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159:
 * `packages/experimental/client-ui-forge/src/client/ChangeRequestCard.tsx`.
 * Their primitives and CSS module are replaced with Arco components, icon-park
 * icons and UnoCSS tokens; the diff and worktree views are not taken (Uriel's
 * WorktreeReview covers them).
 */

import { Button, Dropdown, Menu, Message, Modal, Tag, Tooltip } from '@arco-design/web-react';
import { Check, CloseSmall, Copy, Down, LinkOne, Refresh, Right } from '@icon-park/react';
import { ipcBridge } from '@/common';
import React, { useState } from 'react';
import { useTranslation } from 'react-i18next';
import { formatAgo, formatDuration } from './format';
import { checkCounts, checkDuration, ciSummary, flagOf, toneOf, type ChangeRequestTone } from './status';
import type { ChangeRequestSnapshot, MergeMethod, PullRequestLink } from './types';

const TONE_COLOR: Record<ChangeRequestTone, string> = {
  open: 'green',
  blocked: 'red',
  draft: 'gray',
  merged: 'purple',
  closed: 'red',
  unknown: 'gray',
};

type Props = {
  link: PullRequestLink;
  expanded: boolean;
  onToggle: () => void;
  onChanged: () => void;
  /** Open the worktree review that integrates this chat's branch, when the chat has one. */
  onOpenWorktrees?: () => void;
};

function Row({ label, value, tone }: { label: string; value: React.ReactNode; tone?: 'error' | 'success' }) {
  const color =
    tone === 'error'
      ? 'text-[rgb(var(--danger-6))]'
      : tone === 'success'
        ? 'text-[rgb(var(--success-6))]'
        : 'text-t-primary';
  return (
    <div className='flex items-center gap-8px py-2px text-12px'>
      <span className='w-64px flex-shrink-0 text-t-secondary'>{label}</span>
      <span className={`min-w-0 flex-1 ${color}`}>{value}</span>
    </div>
  );
}

function ChecksList({ snapshot }: { snapshot: ChangeRequestSnapshot }) {
  const { t } = useTranslation();
  const order = { failure: 0, pending: 1, success: 2, neutral: 3, skipped: 3, cancelled: 3 } as const;
  const checks = [...snapshot.checks].toSorted((a, b) => order[a.state] - order[b.state]);
  return (
    <div className='flex flex-col gap-2px ps-72px pb-4px'>
      {checks.map((check, index) => {
        const elapsed = checkDuration(check);
        const failed = check.state === 'failure';
        return (
          <a
            key={index}
            className={`text-12px truncate ${failed ? 'text-[rgb(var(--danger-6))]' : 'text-t-secondary'}`}
            href={check.url ?? undefined}
            target='_blank'
            rel='noreferrer'
          >
            {check.name}
            {check.state === 'pending'
              ? ` · ${t('conversation.pullRequests.check.running')}`
              : elapsed === undefined
                ? ''
                : ` · ${formatDuration(elapsed)}`}
          </a>
        );
      })}
    </div>
  );
}

const PullRequestCard: React.FC<Props> = ({ link, expanded, onToggle, onChanged, onOpenWorktrees }) => {
  const { t, i18n } = useTranslation();
  const [busy, setBusy] = useState(false);
  const snapshot = link.snapshot;
  const tone = toneOf(snapshot);
  const label = `#${link.reference.number}`;
  const ci = snapshot ? ciSummary(snapshot) : null;
  const flag = snapshot ? flagOf(snapshot) : undefined;

  const run = async (action: () => Promise<unknown>) => {
    setBusy(true);
    try {
      await action();
    } catch (error) {
      Message.error(error instanceof Error ? error.message : t('conversation.pullRequests.actionFailed'));
    } finally {
      setBusy(false);
      onChanged();
    }
  };

  const confirmMerge = (method: MergeMethod, headSha: string) => {
    Modal.confirm({
      title: t('conversation.pullRequests.mergeTitle', { name: label, base: snapshot?.baseBranch }),
      content: t('conversation.pullRequests.mergeBody', {
        method: t(`conversation.pullRequests.mergeMethod.${method}`),
      }),
      okText: t('conversation.pullRequests.merge'),
      onOk: () =>
        run(() => ipcBridge.forge.merge.invoke({ conversation_id: link.conversationId, id: link.id, method, headSha })),
    });
  };

  const mergeMenu =
    snapshot && snapshot.mergeMethods.length > 0 ? (
      <Menu onClickMenuItem={(key) => confirmMerge(key as MergeMethod, snapshot.headSha)}>
        {snapshot.mergeMethods.map((method) => (
          <Menu.Item key={method}>{t(`conversation.pullRequests.mergeMethod.${method}`)}</Menu.Item>
        ))}
      </Menu>
    ) : null;

  const failure = link.failure
    ? t(
        `conversation.pullRequests.failure.${link.failure.code === 'too-large' ? 'unavailable' : link.failure.code === 'not-found' ? 'notFound' : link.failure.code}`
      )
    : null;

  return (
    <li className='list-none rounded-8px b-1 b-solid b-[var(--bg-3)] bg-1 p-8px' data-testid='pull-request-card'>
      <div className='flex items-center gap-6px'>
        <Tag color={TONE_COLOR[tone]} size='small'>
          {t(`conversation.pullRequests.state.${tone}`)}
        </Tag>
        <a
          className='min-w-0 flex-1 truncate text-13px text-t-primary'
          href={link.url}
          target='_blank'
          rel='noreferrer'
        >
          {snapshot?.title ?? link.url.replace(/^https?:\/\//, '')}
        </a>
        <span className='text-12px text-t-secondary flex-shrink-0'>{label}</span>
        <Tooltip content={t('conversation.pullRequests.copy')} mini>
          <Button
            type='text'
            size='mini'
            icon={<Copy theme='outline' size='14' />}
            aria-label={t('conversation.pullRequests.copy')}
            onClick={() => void navigator.clipboard.writeText(link.url)}
          />
        </Tooltip>
        <Tooltip content={t('conversation.pullRequests.dismiss')} mini>
          <Button
            type='text'
            size='mini'
            icon={<CloseSmall theme='outline' size='14' />}
            aria-label={t('conversation.pullRequests.dismiss')}
            onClick={() =>
              void run(() => ipcBridge.forge.dismiss.invoke({ conversation_id: link.conversationId, id: link.id }))
            }
          />
        </Tooltip>
        <Button
          type='text'
          size='mini'
          icon={expanded ? <Down theme='outline' size='14' /> : <Right theme='outline' size='14' />}
          aria-expanded={expanded}
          aria-label={t(expanded ? 'conversation.pullRequests.collapse' : 'conversation.pullRequests.expand')}
          onClick={onToggle}
        />
      </div>

      {failure && (
        <div className='mt-4px flex items-center gap-8px text-12px text-t-secondary'>
          <span className='flex-1'>{failure}</span>
          <Button
            size='mini'
            icon={<Refresh theme='outline' size='12' />}
            onClick={() =>
              void run(() => ipcBridge.forge.refresh.invoke({ conversation_id: link.conversationId, id: link.id }))
            }
          >
            {t('conversation.pullRequests.retry')}
          </Button>
        </div>
      )}

      {!expanded && snapshot && !failure && (
        <div className='mt-4px flex items-center gap-8px text-12px text-t-secondary'>
          {snapshot.state === 'open' && ci && ci.kind !== 'none' && (
            <span className={ci.kind === 'failed' ? 'text-[rgb(var(--danger-6))]' : undefined}>
              {t(`conversation.pullRequests.ci.${ci.kind}`, { count: 'count' in ci ? ci.count : 0 })}
            </span>
          )}
          {flag && <span>{t(`conversation.pullRequests.flag.${flag}`)}</span>}
          {snapshot.state !== 'open' && snapshot.closedAt && (
            <span>
              {t(`conversation.pullRequests.state.${snapshot.state}`)} ·{' '}
              {formatAgo(snapshot.closedAt, Date.now(), i18n.language)}
            </span>
          )}
        </div>
      )}

      {expanded && snapshot && (
        <div className='mt-6px'>
          <Row
            label={t('conversation.pullRequests.row.branch')}
            value={`${snapshot.headBranch} → ${snapshot.baseBranch}`}
          />
          {snapshot.state === 'open' && (
            <>
              <Row
                label={t('conversation.pullRequests.row.checks')}
                tone={snapshot.checksRollup === 'failure' ? 'error' : undefined}
                value={(() => {
                  const counts = checkCounts(snapshot.checks);
                  return snapshot.checks.length === 0
                    ? t('conversation.pullRequests.ci.none')
                    : `${counts.failed} ✗ · ${counts.running} … · ${counts.passed} ✓`;
                })()}
              />
              <ChecksList snapshot={snapshot} />
              <Row
                label={t('conversation.pullRequests.row.review')}
                tone={
                  snapshot.reviewDecision === 'changes-requested'
                    ? 'error'
                    : snapshot.reviewDecision === 'approved'
                      ? 'success'
                      : undefined
                }
                value={
                  t(`conversation.pullRequests.review.${snapshot.reviewDecision}`) +
                  (snapshot.unresolvedThreads > 0
                    ? ` · ${t('conversation.pullRequests.threads', { count: snapshot.unresolvedThreads })}`
                    : '')
                }
              />
              <Row
                label={t('conversation.pullRequests.row.merge')}
                tone={snapshot.mergeability === 'conflicting' ? 'error' : undefined}
                value={t(`conversation.pullRequests.mergeability.${snapshot.mergeability}`, {
                  base: snapshot.baseBranch,
                })}
              />
            </>
          )}
          <Row
            label={t('conversation.pullRequests.row.changes')}
            value={`+${snapshot.additions.toLocaleString(i18n.language)} −${snapshot.deletions.toLocaleString(i18n.language)}`}
          />
          <div className='mt-6px flex items-center gap-8px'>
            {onOpenWorktrees && (
              <Button size='mini' type='text' icon={<LinkOne theme='outline' size='12' />} onClick={onOpenWorktrees}>
                {t('conversation.pullRequests.openWorktrees')}
              </Button>
            )}
            <span className='flex-1' />
            {snapshot.state === 'open' && snapshot.draft && (
              <Button
                size='small'
                loading={busy}
                onClick={() =>
                  void run(() =>
                    ipcBridge.forge.markReady.invoke({ conversation_id: link.conversationId, id: link.id })
                  )
                }
              >
                {t('conversation.pullRequests.markReady')}
              </Button>
            )}
            {snapshot.state === 'open' && !snapshot.draft && snapshot.mergeReady && mergeMenu && (
              <Dropdown droplist={mergeMenu} trigger='click' position='tr' disabled={busy}>
                <Button size='small' type='primary' loading={busy} icon={<Check theme='outline' size='14' />}>
                  {t('conversation.pullRequests.merge')}
                </Button>
              </Dropdown>
            )}
          </div>
        </div>
      )}
    </li>
  );
};

export default PullRequestCard;
