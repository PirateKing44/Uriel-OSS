/**
 * The "Pull requests" tab of the conversation's right panel: every pull request
 * linked to the chat, plus a field to add one by URL.
 *
 * Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
 * fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159:
 * `packages/experimental/client-ui-forge/src/client/ForgeTab.tsx` (the
 * change request list; the checkout and local-changes sections are not taken).
 */

import { Button, Input, Message } from '@arco-design/web-react';
import { ipcBridge } from '@/common';
import React, { useState } from 'react';
import { useTranslation } from 'react-i18next';
import PullRequestCard from './PullRequestCard';
import { usePullRequests } from './usePullRequests';

type Props = { conversationId: string | undefined; onOpenWorktrees?: () => void };

const PullRequestPanel: React.FC<Props> = ({ conversationId, onOpenWorktrees }) => {
  const { t } = useTranslation();
  const { pullRequests, reload } = usePullRequests(conversationId);
  // `null` until the user toggles a card: then the only open pull request starts expanded.
  const [chosen, setChosen] = useState<Set<string> | null>(null);
  const [url, setUrl] = useState('');
  const [adding, setAdding] = useState(false);

  const open = pullRequests.filter((entry) => entry.snapshot?.state === 'open');
  const expanded = chosen ?? new Set(open.length === 1 ? [open[0]!.id] : []);
  const toggle = (id: string) => {
    const next = new Set(expanded);
    if (!next.delete(id)) next.add(id);
    setChosen(next);
  };

  const add = async () => {
    if (!conversationId || !url.trim()) return;
    setAdding(true);
    try {
      await ipcBridge.forge.track.invoke({ conversation_id: conversationId, url: url.trim() });
      setUrl('');
      await reload();
    } catch (error) {
      Message.error(error instanceof Error ? error.message : t('conversation.pullRequests.addFailed'));
    } finally {
      setAdding(false);
    }
  };

  return (
    <div className='h-full flex flex-col min-h-0' data-testid='pull-request-panel'>
      <div className='flex items-center gap-6px px-12px py-8px flex-shrink-0'>
        <Input
          size='small'
          value={url}
          onChange={setUrl}
          onPressEnter={() => void add()}
          placeholder={t('conversation.pullRequests.addPlaceholder')}
        />
        <Button size='small' loading={adding} onClick={() => void add()}>
          {t('conversation.pullRequests.add')}
        </Button>
      </div>
      <div className='flex-1 min-h-0 overflow-y-auto px-12px pb-12px'>
        {pullRequests.length === 0 ? (
          <div className='py-24px text-center text-12px text-t-secondary'>{t('conversation.pullRequests.empty')}</div>
        ) : (
          <ul className='m-0 p-0 flex flex-col gap-8px'>
            {pullRequests.map((link) => (
              <PullRequestCard
                key={link.id}
                link={link}
                expanded={expanded.has(link.id)}
                onToggle={() => toggle(link.id)}
                onChanged={() => void reload()}
                onOpenWorktrees={onOpenWorktrees}
              />
            ))}
          </ul>
        )}
      </div>
    </div>
  );
};

export default PullRequestPanel;
