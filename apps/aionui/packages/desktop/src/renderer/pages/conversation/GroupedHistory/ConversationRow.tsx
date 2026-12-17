/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { useAgentLogos } from '@/renderer/utils/model/agentLogo';
import ThemedLogo from '@/renderer/components/agent/ThemedLogo';
import FlexFullContainer from '@/renderer/components/layout/FlexFullContainer';
import { usePresetAssistantInfo } from '@/renderer/hooks/agent/usePresetAssistantInfo';
import { CronJobIndicator } from '@/renderer/pages/cron';
import {
  resolveConversationLeadingMark,
  resolveProjectChatLogo,
} from '@/renderer/pages/conversation/utils/conversationAssistantIdentity';
import { cleanupSiderTooltips, getSiderTooltipProps } from '@/renderer/utils/ui/siderTooltip';
import { useLayoutContext } from '@/renderer/hooks/context/LayoutContext';
import { Checkbox, Dropdown, Menu, Spin, Tooltip } from '@arco-design/web-react';
import {
  Attention,
  BranchOne,
  EditOne,
  Export,
  FolderClose,
  Inbox,
  MessageOne,
  MoreOne,
  Pushpin,
  Robot,
  Timer,
} from '@icon-park/react';
import ForkBranchIcon from '@renderer/components/base/ForkBranchIcon';
import classNames from 'classnames';
import React from 'react';
import { useTranslation } from 'react-i18next';

import ConversationScheduleHover from './components/ConversationScheduleHover';
import type { ConversationRowProps } from './types';
import { getActivityTime } from '@renderer/utils/chat/timeline';
import { chatStatus } from './utils/chatStatus';
import { selectSessionScheduleFacts } from './utils/sessionSchedule';
import { getConversationWorktreeBranch, isConversationPinned, isWorktreeConversation } from './utils/groupingHelpers';

const ConversationRow: React.FC<ConversationRowProps> = (props) => {
  const {
    conversation,
    isGenerating,
    isWaitingConfirmation,
    hasUnread,
    collapsed,
    tooltipEnabled,
    batchMode,
    checked,
    selected,
    menuVisible,
    dimIcon = false,
    dragHandle,
  } = props;
  const logos = useAgentLogos();
  const layout = useLayoutContext();
  const isMobile = layout?.isMobile ?? false;
  const {
    onToggleChecked,
    onConversationClick,
    onOpenMenu,
    onMenuVisibleChange,
    onEditStart,
    onCreateCronTask,
    onContinueOnBranch,
    onArchive,
    onExport,
    onTogglePin,
    onToggleManualUnread,
    isManualUnread,
    getJobStatus,
  } = props;
  const { t } = useTranslation();
  const { info: assistantInfo } = usePresetAssistantInfo(conversation);
  const isPinned = isConversationPinned(conversation);
  // Fork-lineage badge: present only on forked conversations (extra.fork is
  // server-minted by the fork API). Parent name resolves from the loaded
  // sidebar list; a deleted/unloaded parent degrades to the generic tip.
  const forkLineage = (conversation.extra as { fork?: { parent_conversation_id?: string } } | undefined)?.fork;
  const forkParentName = forkLineage?.parent_conversation_id
    ? props.resolveConversationName?.(forkLineage.parent_conversation_id)
    : undefined;
  const worktreeBranch = getConversationWorktreeBranch(conversation);
  const isWorktree = isWorktreeConversation(conversation);
  const cronStatus = getJobStatus(conversation.id);
  const scheduleFacts = selectSessionScheduleFacts(props.cronJobs);
  // Single priority source for the row: waiting on the user, then running, then unread completion.
  const status = chatStatus({
    pendingInteraction: props.pendingInteraction ?? (isWaitingConfirmation ? 'approval' : undefined),
    running: isGenerating,
    completed: hasUnread,
  });
  const updatedAt = getActivityTime(conversation);
  const elapsed = Math.max(0, Date.now() - updatedAt);
  const relative = new Intl.RelativeTimeFormat(undefined, { numeric: 'auto', style: 'narrow' });
  const timeLabel =
    elapsed < 60000
      ? relative.format(0, 'second')
      : elapsed < 3600000
        ? relative.format(-Math.floor(elapsed / 60000), 'minute')
        : elapsed < 86400000
          ? relative.format(-Math.floor(elapsed / 3600000), 'hour')
          : new Date(updatedAt).toLocaleDateString(undefined, { month: 'short', day: 'numeric' });
  const compact = dimIcon && !isPinned && !batchMode && !collapsed && !isMobile && cronStatus === 'none';
  const projectLogo = dimIcon ? resolveProjectChatLogo(conversation, assistantInfo, logos) : null;
  const providerIcon = projectLogo && (
    <ThemedLogo
      src={projectLogo.value}
      alt={projectLogo.label}
      title={projectLogo.label}
      className='w-16px h-16px object-contain shrink-0 rd-3px'
    />
  );
  const siderTooltipProps = getSiderTooltipProps(tooltipEnabled);
  const inlineNameTooltipEnabled = !collapsed && !isMobile && !!conversation.name;

  const renderLeadingIcon = () => {
    if (cronStatus !== 'none') {
      return (
        <CronJobIndicator
          status={cronStatus}
          size={16}
          className='flex-shrink-0'
          tooltipContent={
            scheduleFacts.hasActive ? <ConversationScheduleHover jobs={scheduleFacts.records} /> : undefined
          }
        />
      );
    }

    if (providerIcon) return providerIcon;

    // When the row is pinned, hovering reveals an overlay on the leading icon —
    // the drag handle when the row is sortable, otherwise a pushpin marker.
    // We dim the resting icon on hover so the overlay reads cleanly.
    const pinnedHoverFade = isPinned ? 'group-hover:opacity-0 transition-opacity' : '';
    const composedClass = classNames(pinnedHoverFade);

    const leadingMark = resolveConversationLeadingMark(conversation, assistantInfo, logos);
    if (leadingMark.kind === 'emoji') {
      return (
        <span className={classNames('text-16px leading-none flex-shrink-0', composedClass)}>{leadingMark.value}</span>
      );
    }
    if (leadingMark.kind === 'image') {
      return (
        <ThemedLogo
          src={leadingMark.value}
          alt={leadingMark.label}
          className={classNames('w-16px h-16px rounded-50% flex-shrink-0', composedClass)}
        />
      );
    }
    if (leadingMark.kind === 'assistant_fallback') {
      return (
        <Robot
          theme='outline'
          size='16'
          className={classNames('line-height-0 flex-shrink-0 text-t-secondary', composedClass)}
        />
      );
    }

    return (
      <MessageOne
        theme='outline'
        size='16'
        className={classNames('line-height-0 flex-shrink-0 text-t-secondary', composedClass)}
      />
    );
  };

  const handleRowClick = () => {
    cleanupSiderTooltips();
    if (batchMode) {
      onToggleChecked(conversation);
      return;
    }
    onConversationClick(conversation);
  };

  const handleRowContextMenu = (event: React.MouseEvent<HTMLDivElement>) => {
    event.preventDefault();
    event.stopPropagation();
    cleanupSiderTooltips();
    if (batchMode) {
      return;
    }
    onOpenMenu(conversation);
  };

  // Waiting on the user takes visual precedence over the generating spinner: a
  // paused turn still streams frames that mark it "generating", so without this
  // the distinct icon would never win.
  const showWaitingConfirmation = isWaitingConfirmation && !batchMode;
  const showSeparateLogo =
    compact || (!collapsed && (showWaitingConfirmation || (isGenerating && !batchMode) || cronStatus !== 'none'));

  const renderCompletionUnreadDot = () => {
    if (batchMode || !hasUnread || isGenerating || isWaitingConfirmation) {
      return null;
    }

    return (
      <span
        className='absolute end-8px top-1/2 -translate-y-1/2 flex items-center justify-center group-hover:hidden'
        role='img'
        aria-label={t(`conversation.history.status.${status.labelKey}`)}
      >
        <span className='h-8px w-8px rounded-full bg-#2C7FFF shadow-[0_0_0_2px_rgba(44,127,255,0.18)]' />
      </span>
    );
  };

  // "Waiting on you" label in the row's trailing slot: Approval / Plan review / Answer plus a
  // warning dot. It yields to the hover actions, which occupy the same slot.
  const renderWaitingLabel = () => {
    if (batchMode || collapsed || status.state !== 'warning' || !status.trailingLabelKey) {
      return null;
    }

    const label = t(`conversation.history.status.${status.trailingLabelKey}`);
    return (
      <span
        className='flex-shrink-0 flex items-center gap-4px text-12px lh-16px text-warning group-hover:invisible'
        data-testid={`conversation-waiting-label-${conversation.id}`}
        title={t(`conversation.history.status.${status.labelKey}`)}
      >
        <span className='h-6px w-6px rounded-full bg-warning' aria-hidden='true' />
        {label}
      </span>
    );
  };

  return (
    <Tooltip
      key={conversation.id}
      {...siderTooltipProps}
      content={conversation.name || t('conversation.welcome.newConversation')}
      position='right'
    >
      <div
        id={'c-' + conversation.id}
        data-project-chat={compact || undefined}
        aria-current={selected ? 'page' : undefined}
        className={classNames(
          'chat-history__item h-34px rd-8px flex items-center group cursor-pointer relative overflow-hidden shrink-0 conversation-item [&.conversation-item+&.conversation-item]:mt-2px min-w-0 transition-colors',
          collapsed ? 'justify-center px-0' : 'justify-start gap-8px pe-16px',
          // dimIcon means this row sits inside a project/cron parent — visually indent the row content while keeping the bg full-width
          !collapsed && (dimIcon ? 'ps-34px' : 'ps-10px'),
          {
            'hover:bg-fill-3': !batchMode && !selected,
            '!bg-fill-3': selected,
            'bg-[rgba(var(--primary-6),0.08)]': batchMode && checked,
          }
        )}
        onClick={handleRowClick}
        onContextMenu={handleRowContextMenu}
      >
        {batchMode && (
          <span
            className='me-8px flex-center'
            onClick={(event) => {
              event.stopPropagation();
              onToggleChecked(conversation);
            }}
          >
            <Checkbox checked={checked} />
          </span>
        )}
        {compact && status.state !== 'idle' && (
          <span
            className='workspace-state'
            data-state={status.state}
            role='img'
            aria-label={t(`conversation.history.status.${status.labelKey}`)}
            title={t(`conversation.history.status.${status.labelKey}`)}
          >
            {status.state === 'ongoing' && <Spin size={16} />}
          </span>
        )}
        {!compact && (
          <span className='size-22px flex items-center justify-center shrink-0 relative'>
            {showWaitingConfirmation ? (
              <Attention
                theme='filled'
                size='16'
                className='line-height-0 flex-shrink-0 text-warning animate-wiggle'
                data-testid={`conversation-waiting-confirmation-${conversation.id}`}
              />
            ) : isGenerating && !batchMode ? (
              <Spin size={16} />
            ) : (
              renderLeadingIcon()
            )}
            {/* Hover overlay on the leading icon: drag handle for sortable pinned rows, pushpin marker otherwise */}
            {!batchMode &&
              isPinned &&
              !isMobile &&
              !isGenerating &&
              !isWaitingConfirmation &&
              (dragHandle ?? (
                <span
                  className='absolute inset-0 flex-center text-t-secondary pointer-events-none opacity-0 group-hover:opacity-100 transition-opacity'
                  style={{ lineHeight: 0 }}
                >
                  <Pushpin theme='outline' size='14' />
                </span>
              ))}
          </span>
        )}
        {showSeparateLogo && providerIcon}
        <FlexFullContainer className='h-24px min-w-0 flex-1 collapsed-hidden'>
          <Tooltip
            content={conversation.name}
            disabled={!inlineNameTooltipEnabled}
            trigger='hover'
            popupVisible={inlineNameTooltipEnabled ? undefined : false}
            unmountOnExit
            popupHoverStay={false}
            position='top'
          >
            <div
              className={classNames(
                'chat-history__item-name overflow-hidden text-ellipsis flex items-center gap-4px w-full text-14px lh-24px whitespace-nowrap min-w-0 text-t-primary',
                isMobile ? 'font-[530]' : selected ? 'font-500' : 'font-400'
              )}
            >
              <span className='block overflow-hidden text-ellipsis whitespace-nowrap min-w-0'>{conversation.name}</span>
              {forkLineage && (
                <Tooltip
                  content={
                    forkParentName
                      ? t('conversation.history.forkedFrom', { name: forkParentName })
                      : t('conversation.history.forkedConversation')
                  }
                  position='top'
                >
                  <span className='flex-shrink-0 line-height-0 text-t-tertiary' data-testid='conversation-fork-badge'>
                    <ForkBranchIcon size={12} />
                  </span>
                </Tooltip>
              )}
              {isWorktree && (
                <Tooltip
                  content={
                    worktreeBranch
                      ? t('conversation.history.worktreeBranch', { branch: worktreeBranch })
                      : t('conversation.history.worktreeConversation')
                  }
                  position='top'
                >
                  <span
                    className='flex-shrink-0 line-height-0 text-t-tertiary'
                    data-testid='conversation-worktree-badge'
                  >
                    <BranchOne theme='outline' size='12' />
                  </span>
                </Tooltip>
              )}
            </div>
          </Tooltip>
        </FlexFullContainer>

        {compact && updatedAt > 0 && !menuVisible && (
          <time className='group-hover:invisible' dateTime={new Date(updatedAt).toISOString()}>
            {timeLabel}
          </time>
        )}
        {!compact && renderWaitingLabel()}
        {!compact && renderCompletionUnreadDot()}
        {!batchMode && (
          <div
            className={classNames(
              'absolute end-8px top-1/2 -translate-y-1/2 items-center justify-end !collapsed-hidden',
              {
                flex: isMobile || menuVisible,
                'hidden group-hover:flex': !isMobile && !menuVisible,
              }
            )}
            onClick={(event) => {
              event.stopPropagation();
            }}
          >
            <Dropdown
              droplist={
                <Menu
                  onClickMenuItem={(key) => {
                    if (key === 'pin') {
                      onTogglePin(conversation);
                      return;
                    }
                    if (key === 'toggleManualUnread') {
                      onToggleManualUnread(conversation);
                      return;
                    }
                    if (key === 'rename') {
                      onEditStart(conversation);
                      return;
                    }
                    if (key === 'createCronTask') {
                      onCreateCronTask(conversation);
                      return;
                    }
                    if (key === 'continueOnBranch') {
                      onContinueOnBranch?.(conversation);
                      return;
                    }
                    if (key === 'export') {
                      onExport?.(conversation);
                      return;
                    }
                    if (key === 'archive') {
                      onArchive(conversation);
                    }
                  }}
                >
                  <Menu.Item key='pin'>
                    <div className='flex items-center gap-8px'>
                      <Pushpin theme='outline' size='14' />
                      <span>{isPinned ? t('conversation.history.unpin') : t('conversation.history.pin')}</span>
                    </div>
                  </Menu.Item>
                  <Menu.Item key='toggleManualUnread'>
                    <div className='flex items-center gap-8px'>
                      <Inbox theme='outline' size='14' />
                      <span>
                        {isManualUnread ? t('conversation.history.markAsRead') : t('conversation.history.markAsUnread')}
                      </span>
                    </div>
                  </Menu.Item>
                  <Menu.Item key='rename'>
                    <div className='flex items-center gap-8px'>
                      <EditOne theme='outline' size='14' />
                      <span>{t('conversation.history.rename')}</span>
                    </div>
                  </Menu.Item>
                  <Menu.Item key='createCronTask'>
                    <div className='flex items-center gap-8px'>
                      <Timer theme='outline' size='14' />
                      <span>{t('conversation.history.createCronTask')}</span>
                    </div>
                  </Menu.Item>
                  {isWorktree && onContinueOnBranch && (
                    <Menu.Item key='continueOnBranch'>
                      <div className='flex items-center gap-8px'>
                        <BranchOne theme='outline' size='14' />
                        <span>{t('conversation.history.continueOnBranch')}</span>
                      </div>
                    </Menu.Item>
                  )}
                  {onExport && (
                    <Menu.Item key='export'>
                      <div className='flex items-center gap-8px'>
                        <Export theme='outline' size='14' />
                        <span>{t('conversation.history.export')}</span>
                      </div>
                    </Menu.Item>
                  )}
                  <Menu.Item key='archive'>
                    <div className='flex items-center gap-8px'>
                      <FolderClose theme='outline' size='14' />
                      <span>{t('conversation.history.archive')}</span>
                    </div>
                  </Menu.Item>
                </Menu>
              }
              trigger='click'
              position='br'
              popupVisible={menuVisible}
              onVisibleChange={(visible) => onMenuVisibleChange(conversation.id, visible)}
              getPopupContainer={() => document.body}
              unmountOnExit={false}
            >
              <span
                data-testid={`conversation-row-menu-${conversation.id}`}
                className={classNames(
                  'flex-center cursor-pointer transition-colors text-t-secondary hover:text-t-primary size-20px rd-4px sider-action-btn',
                  {
                    flex: isMobile || menuVisible,
                    'hidden group-hover:flex': !isMobile && !menuVisible,
                  }
                )}
                onClick={(event) => {
                  event.stopPropagation();
                  onOpenMenu(conversation);
                }}
              >
                <MoreOne theme='outline' size='14' fill='currentColor' className='block leading-none' />
              </span>
            </Dropdown>
          </div>
        )}
      </div>
    </Tooltip>
  );
};

export default ConversationRow;
