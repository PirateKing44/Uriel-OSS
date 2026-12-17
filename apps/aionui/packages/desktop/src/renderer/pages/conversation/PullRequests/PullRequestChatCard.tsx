/**
 * Compact pull request strip pinned above the send box: one line per open or
 * recently finished pull request linked to the chat. Renders nothing, and
 * reserves no space, until the chat has one. Details and actions live in the
 * Pull requests tab of the right panel.
 */

import { Tag } from '@arco-design/web-react';
import { getChatSurfaceWidthClass } from '@renderer/pages/conversation/utils/chatSurfaceWidth';
import React from 'react';
import { useTranslation } from 'react-i18next';
import { ciSummary, toneOf } from './status';
import { usePullRequests } from './usePullRequests';

const COLOR = {
  open: 'green',
  blocked: 'red',
  draft: 'gray',
  merged: 'purple',
  closed: 'red',
  unknown: 'gray',
} as const;

const PullRequestChatCard: React.FC<{ conversation_id: string }> = ({ conversation_id }) => {
  const { t } = useTranslation();
  const { pullRequests } = usePullRequests(conversation_id);
  if (pullRequests.length === 0) return null;
  return (
    <div
      data-testid='pull-request-chat-card'
      className={`${getChatSurfaceWidthClass()} shrink-0 flex flex-col gap-2px px-8px py-4px`}
    >
      {pullRequests.map((link) => {
        const snapshot = link.snapshot;
        const tone = toneOf(snapshot);
        const ci = snapshot?.state === 'open' ? ciSummary(snapshot) : null;
        return (
          <div key={link.id} className='flex items-center gap-8px text-12px'>
            <Tag color={COLOR[tone]} size='small'>
              {t(`conversation.pullRequests.state.${tone}`)}
            </Tag>
            <a className='min-w-0 flex-1 truncate text-t-primary' href={link.url} target='_blank' rel='noreferrer'>
              {`#${link.reference.number} ${snapshot?.title ?? ''}`}
            </a>
            {ci && ci.kind !== 'none' && (
              <span className={ci.kind === 'failed' ? 'text-[rgb(var(--danger-6))]' : 'text-t-secondary'}>
                {t(`conversation.pullRequests.ci.${ci.kind}`, { count: 'count' in ci ? ci.count : 0 })}
              </span>
            )}
          </div>
        );
      })}
    </div>
  );
};

export default PullRequestChatCard;
