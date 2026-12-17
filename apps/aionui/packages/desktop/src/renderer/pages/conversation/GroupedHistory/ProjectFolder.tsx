/**
 * @license
 * Copyright 2026 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import type { TChatConversation } from '@/common/config/storage';
import type { TTeam } from '@/common/types/team/teamTypes';
import { Button, Dropdown, Menu } from '@arco-design/web-react';
import { useSortable } from '@dnd-kit/sortable';
import { CSS } from '@dnd-kit/utilities';
import { CommentOne, Down, Edit, FolderClose, MoreOne, Peoples, Plus, Pushpin } from '@icon-park/react';
import TeamSiderSection from '@renderer/components/layout/Sider/TeamSiderSection';
import { cleanupSiderTooltips } from '@renderer/utils/ui/siderTooltip';
import classNames from 'classnames';
import React, { useMemo, useState } from 'react';
import { useTranslation } from 'react-i18next';

import WorkspaceCollapse from '../components/WorkspaceCollapse';
import { PROJECT_PREVIEW_LIMIT, projectPreview } from './utils/visibleConversationOrder';

type ProjectFolderProps = {
  /** Id within the surrounding sortable list (the normalized workspace path). */
  sortId: string;
  workspace: string;
  displayName: string;
  conversations: TChatConversation[];
  teams: TTeam[];
  showAll: boolean;
  onToggleHistory: () => void;
  pinned: boolean;
  /** Whether the header can be dragged to reorder this project within its list. */
  draggable: boolean;
  expanded: boolean;
  siderCollapsed: boolean;
  isMobile: boolean;
  pathname: string;
  onToggle: () => void;
  onSessionClick?: () => void;
  onStartChat: () => void;
  onStartTeam: () => void;
  onRename: () => void;
  onArchive: () => void;
  onTogglePin: () => void;
  renderConversation: (conversation: TChatConversation) => React.ReactNode;
};

/** One project in the sidebar: a collapsible folder with its Teams and chats. */
const ProjectFolder: React.FC<ProjectFolderProps> = ({
  sortId,
  workspace,
  displayName,
  conversations,
  teams,
  showAll,
  onToggleHistory,
  pinned,
  draggable,
  expanded,
  siderCollapsed,
  isMobile,
  pathname,
  onToggle,
  onSessionClick,
  onStartChat,
  onStartTeam,
  onRename,
  onArchive,
  onTogglePin,
  renderConversation,
}) => {
  const { t } = useTranslation();
  const visibleTeams = useMemo(() => projectPreview(teams, showAll), [teams, showAll]);
  const hasMore = conversations.length > PROJECT_PREVIEW_LIMIT || teams.length > PROJECT_PREVIEW_LIMIT;
  const [menuVisible, setMenuVisible] = useState(false);
  const [createVisible, setCreateVisible] = useState(false);
  const { attributes, listeners, setNodeRef, setActivatorNodeRef, transform, transition, isDragging } = useSortable({
    id: sortId,
    disabled: !draggable,
  });

  const style: React.CSSProperties = {
    transform: CSS.Transform.toString(transform),
    transition,
    opacity: isDragging ? 0.72 : undefined,
    position: 'relative',
    zIndex: isDragging ? 11 : undefined,
  };

  const openMenuFromContextMenu = (event: React.MouseEvent<HTMLDivElement>) => {
    event.preventDefault();
    event.stopPropagation();
    cleanupSiderTooltips();
    setMenuVisible(true);
  };

  const actionButtonClass = classNames(
    '!p-0 flex-center cursor-pointer transition-colors text-t-secondary hover:text-t-primary rd-4px sider-action-btn',
    isMobile ? '!w-30px !h-30px' : '!w-24px !h-24px'
  );

  const projectMenu = (
    <Menu
      onClickMenuItem={(key) => {
        setMenuVisible(false);
        if (key === 'pin') onTogglePin();
        else if (key === 'rename') onRename();
        else if (key === 'archive') onArchive();
      }}
    >
      <Menu.Item key='pin'>
        <span className='flex items-center gap-8px'>
          <Pushpin theme='outline' size='14' />
          {pinned ? t('conversation.history.unpinProject') : t('conversation.history.pinProject')}
        </span>
      </Menu.Item>
      <Menu.Item key='rename'>
        <span className='flex items-center gap-8px'>
          <Edit theme='outline' size='14' />
          {t('conversation.history.renameProject')}
        </span>
      </Menu.Item>
      <Menu.Item key='archive'>
        <span className='flex items-center gap-8px'>
          <FolderClose theme='outline' size='14' />
          {t('conversation.history.archiveProject')}
        </span>
      </Menu.Item>
    </Menu>
  );

  return (
    <div
      ref={setNodeRef}
      style={style}
      className='min-w-0'
      data-project-open={expanded}
      data-testid={`project-folder-${workspace}`}
    >
      <WorkspaceCollapse
        expanded={expanded}
        onToggle={onToggle}
        siderCollapsed={siderCollapsed}
        stickyHeader={!isDragging}
        stickyTop={28}
        headerRef={draggable ? setActivatorNodeRef : undefined}
        headerProps={{
          ...(draggable ? { ...attributes, ...listeners } : {}),
          onContextMenu: openMenuFromContextMenu,
        }}
        header={<span className='text-14px font-[610] truncate flex-1 text-t-primary min-w-0'>{displayName}</span>}
        trailing={
          <span className='flex items-center gap-2px' onPointerDown={(event) => event.stopPropagation()}>
            <Dropdown
              droplist={
                <Menu
                  onClickMenuItem={(key) => {
                    setCreateVisible(false);
                    if (key === 'team') onStartTeam();
                    else if (key === 'chat') onStartChat();
                  }}
                >
                  <Menu.Item key='chat'>
                    <span className='flex items-center gap-8px'>
                      <CommentOne theme='outline' size='14' />
                      {t('conversation.history.newProject.startChat')}
                    </span>
                  </Menu.Item>
                  <Menu.Item key='team'>
                    <span className='flex items-center gap-8px'>
                      <Peoples theme='outline' size='14' />
                      {t('conversation.history.newProject.startTeam')}
                    </span>
                  </Menu.Item>
                </Menu>
              }
              trigger='click'
              position='br'
              popupVisible={createVisible}
              onVisibleChange={setCreateVisible}
              getPopupContainer={() => document.body}
            >
              <Button
                type='text'
                size='mini'
                aria-label={t('conversation.history.newConversationInProject')}
                aria-haspopup='menu'
                aria-expanded={createVisible}
                title={`${t('conversation.history.newProject.startChat')} / ${t('conversation.history.newProject.startTeam')}`}
                data-testid='project-new-menu-btn'
                className={actionButtonClass}
                onClick={(e) => e.stopPropagation()}
              >
                <Plus theme='outline' size='16' fill='currentColor' className='block leading-none' />
              </Button>
            </Dropdown>
            <Dropdown
              droplist={projectMenu}
              trigger='click'
              position='br'
              popupVisible={menuVisible}
              onVisibleChange={setMenuVisible}
              getPopupContainer={() => document.body}
              unmountOnExit={false}
            >
              <Button
                type='text'
                size='mini'
                aria-label={t('conversation.history.projectActions')}
                aria-haspopup='menu'
                aria-expanded={menuVisible}
                className={actionButtonClass}
                onClick={(e) => e.stopPropagation()}
              >
                <MoreOne theme='outline' size='14' fill='currentColor' className='block leading-none' />
              </Button>
            </Dropdown>
          </span>
        }
      >
        <div className={classNames('flex flex-col min-w-0', { 'mt-1px': !siderCollapsed })}>
          {!siderCollapsed && teams.length > 0 && (
            <TeamSiderSection
              collapsed={false}
              pathname={pathname}
              siderTooltipProps={{}}
              onSessionClick={onSessionClick}
              projectTeams={visibleTeams}
            />
          )}
          {projectPreview(conversations, siderCollapsed || showAll).map(renderConversation)}
          {!siderCollapsed && hasMore && (
            <Button
              type='text'
              size='small'
              aria-expanded={showAll}
              onClick={onToggleHistory}
              className='!flex items-center !justify-start gap-8px !ps-34px !h-28px !rd-8px !text-t-secondary hover:!text-t-primary'
            >
              <Down
                size={14}
                aria-hidden
                className={classNames('flex-center transition-transform', { 'rotate-180': showAll })}
              />
              {showAll ? t('conversation.history.showLess') : t('conversation.history.showMore')}
            </Button>
          )}
        </div>
      </WorkspaceCollapse>
    </div>
  );
};

export default ProjectFolder;
