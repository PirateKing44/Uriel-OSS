/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import type { TChatConversation } from '@/common/config/storage';
import AionModal from '@/renderer/components/base/AionModal';
import { useLayoutContext } from '@/renderer/hooks/context/LayoutContext';
import { useCronJobsMap } from '@/renderer/pages/cron';
import { restrictToVerticalAxis } from '@/renderer/utils/ui/dndModifiers';
import type { DragEndEvent } from '@dnd-kit/core';
import { DndContext, closestCenter } from '@dnd-kit/core';
import { SortableContext, verticalListSortingStrategy } from '@dnd-kit/sortable';
import { Button, Empty, Input, Message, Modal, Tooltip } from '@arco-design/web-react';
import { Plus, Right } from '@icon-park/react';
import classNames from 'classnames';
import React, { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { useTranslation } from 'react-i18next';
import { useLocation, useNavigate, useParams } from 'react-router-dom';
import { reorderSiderIds } from '@renderer/components/layout/Sider/siderOrder';
import {
  ProjectWorkspacesProvider,
  normalizeWorkspacePath,
  teamProjectWorkspace,
} from '@renderer/hooks/context/ProjectWorkspacesContext';
import TeamCreateModal from '@renderer/pages/team/components/TeamCreateModal';
import { useTeamList } from '@renderer/pages/team/hooks/useTeamList';

import ConversationRow from './ConversationRow';
import ProjectFolder from './ProjectFolder';
import SortableConversationRow from './SortableConversationRow';
import { useBatchSelection } from './hooks/useBatchSelection';
import { useConversationActions } from './hooks/useConversationActions';
import { useConversations } from './hooks/useConversations';
import { useDragAndDrop } from './hooks/useDragAndDrop';
import { useProjectNames } from './hooks/useProjectNames';
import {
  placeNewProjects,
  savePinnedProjectOrder,
  saveProjectOrder,
  setProjectPinned,
  useProjectLayout,
} from './hooks/useProjectLayout';
import { unregisterProject, useProjectRegistry } from './hooks/useProjectRegistry';
import NewProjectModal from './NewProjectModal';
import type { ConversationRowProps, WorkspaceGroupedHistoryProps } from './types';
import { conversationArchiveActivity } from './utils/archiveActivity';
import { findUnplacedProjects, orderProjects } from './utils/projectOrder';

type ProjectGroup = {
  workspace: string;
  displayName: string;
  conversations: TChatConversation[];
  /** When the project first appeared: its oldest listed chat, or when it was added from the "+". */
  createdAt: number;
};

const WorkspaceGroupedHistory: React.FC<WorkspaceGroupedHistoryProps> = ({
  onSessionClick,
  collapsed = false,
  tooltipEnabled = false,
  batchMode = false,
  onBatchModeChange,
  afterPinnedContent,
}) => {
  const { id } = useParams();
  const { t } = useTranslation();
  const navigate = useNavigate();
  const layout = useLayoutContext();
  const isMobile = layout?.isMobile ?? false;
  const projectNames = useProjectNames();
  const { projects: registeredProjects, loaded: registryLoaded } = useProjectRegistry();
  const {
    pinnedProjects,
    projectOrder,
    loaded: projectLayoutLoaded,
    settled: projectLayoutSettled,
  } = useProjectLayout();
  const { pathname } = useLocation();
  const { teams, mutate: refreshTeams } = useTeamList();
  const [newProjectVisible, setNewProjectVisible] = useState(false);
  // Workspace a Team is being created in from a project row (null = dialog closed).
  const [teamWorkspace, setTeamWorkspace] = useState<string | null>(null);
  const { getJobStatus, getJobsForConversation, markAsRead, setActiveConversation } = useCronJobsMap();

  const {
    conversations,
    isConversationGenerating,
    isConversationWaitingConfirmation,
    getPendingInteraction,
    hasCompletionUnread,
    isManualUnread,
    markManualUnread,
    clearManualUnread,
    expandedWorkspaces,
    fullHistoryWorkspaces,
    toggleFullHistory,
    pinnedConversations,
    timelineSections,
    handleToggleWorkspace,
    collapsedSections,
    toggleSection,
  } = useConversations();

  const SectionLabel = useCallback(
    ({ sectionKey, label, trailing }: { sectionKey: string; label: string; trailing?: React.ReactNode }) => {
      const isCollapsed = collapsedSections.has(sectionKey);
      return (
        <div
          className='group/label sider-section-label flex items-center px-12px h-28px select-none sticky top-0 z-10 mt-8px cursor-pointer'
          onClick={() => toggleSection(sectionKey)}
        >
          <span className='text-14px text-t-tertiary sider-section-title group-hover/label:text-t-primary transition-colors font-[620] leading-none'>
            {label}
          </span>
          <span className='ms-2px flex items-center justify-center opacity-0 group-hover/label:opacity-100 transition-opacity text-t-tertiary shrink-0'>
            <Right
              theme='outline'
              size={12}
              className={classNames('transition-transform duration-150', { 'rotate-90': !isCollapsed })}
            />
          </span>
          {trailing && (
            <div className='ms-auto' onClick={(e) => e.stopPropagation()}>
              {trailing}
            </div>
          )}
        </div>
      );
    },
    [collapsedSections, toggleSection]
  );

  // Sync active conversation ref when route changes (for URL navigation)
  // This doesn't trigger state update, avoiding double render
  useEffect(() => {
    if (id) {
      setActiveConversation(id);
    }
  }, [id, setActiveConversation]);

  const {
    selectedConversationIds,
    setSelectedConversationIds,
    selectedCount,
    allSelected,
    toggleSelectedConversation,
    handleToggleSelectAll,
  } = useBatchSelection(batchMode, conversations);

  const getArchiveActivity = useCallback(
    (conversation_id: string) =>
      conversationArchiveActivity({
        running: isConversationGenerating(conversation_id),
        waiting: isConversationWaitingConfirmation(conversation_id),
      }),
    [isConversationGenerating, isConversationWaitingConfirmation]
  );

  const {
    renameModalVisible,
    renameModalName,
    setRenameModalName,
    renameLoading,
    dropdownVisibleId,
    handleConversationClick,
    handleArchive,
    handleBatchArchive,
    handleEditStart,
    handleRenameConfirm,
    handleRenameCancel,
    handleTogglePin,
    handleMenuVisibleChange,
    handleOpenMenu,
    handleToggleManualUnread,
    handleCreateCronTask,
    handleContinueOnBranch,
    handleArchiveProject,
    archiveProjectTarget,
    archiveProjectLoading,
    handleArchiveProjectCancel,
    handleArchiveProjectConfirm,
  } = useConversationActions({
    batchMode,
    onSessionClick,
    onBatchModeChange,
    selectedConversationIds,
    setSelectedConversationIds,
    toggleSelectedConversation,
    markAsRead,
    markManualUnread,
    clearManualUnread,
    isManualUnread,
    getArchiveActivity,
  });

  const { sensors, handleDragEnd, isDragEnabled } = useDragAndDrop({
    pinnedConversations,
    batchMode,
    collapsed,
  });

  // Fork-lineage badge support: resolve a parent conversation's display name
  // from the already-loaded sidebar list (no extra fetch; unresolved = the
  // parent was deleted or not loaded → the badge falls back to a generic tip).
  const conversationNameById = useMemo(() => {
    const map = new Map<string, string>();
    for (const conversation of conversations) {
      map.set(conversation.id, conversation.name);
    }
    return map;
  }, [conversations]);
  const resolveConversationName = useCallback(
    (conversationId: string) => conversationNameById.get(conversationId),
    [conversationNameById]
  );

  const getConversationRowProps = useCallback(
    (conversation: TChatConversation): ConversationRowProps => ({
      conversation,
      isGenerating: isConversationGenerating(conversation.id),
      isWaitingConfirmation: isConversationWaitingConfirmation(conversation.id),
      pendingInteraction: isConversationWaitingConfirmation(conversation.id)
        ? (getPendingInteraction(conversation.id) ?? 'approval')
        : undefined,
      cronJobs: getJobsForConversation(conversation.id),
      hasUnread: hasCompletionUnread(conversation.id) || isManualUnread(conversation.id),
      isManualUnread: isManualUnread(conversation.id),
      collapsed,
      tooltipEnabled,
      batchMode,
      checked: selectedConversationIds.has(conversation.id),
      selected: id === conversation.id,
      menuVisible: dropdownVisibleId !== null && dropdownVisibleId === conversation.id,
      onToggleChecked: toggleSelectedConversation,
      onConversationClick: handleConversationClick,
      onOpenMenu: handleOpenMenu,
      onMenuVisibleChange: handleMenuVisibleChange,
      onEditStart: handleEditStart,
      onCreateCronTask: handleCreateCronTask,
      onContinueOnBranch: handleContinueOnBranch,
      onArchive: handleArchive,
      onTogglePin: handleTogglePin,
      onToggleManualUnread: handleToggleManualUnread,
      getJobStatus,
      resolveConversationName,
    }),
    [
      collapsed,
      tooltipEnabled,
      batchMode,
      isConversationGenerating,
      isConversationWaitingConfirmation,
      getPendingInteraction,
      getJobsForConversation,
      hasCompletionUnread,
      isManualUnread,
      selectedConversationIds,
      id,
      dropdownVisibleId,
      toggleSelectedConversation,
      handleConversationClick,
      handleOpenMenu,
      handleMenuVisibleChange,
      handleEditStart,
      handleCreateCronTask,
      handleContinueOnBranch,
      handleArchive,
      handleTogglePin,
      handleToggleManualUnread,
      getJobStatus,
      resolveConversationName,
    ]
  );

  const renderConversation = (conversation: TChatConversation, dimIcon = false) => {
    const rowProps = getConversationRowProps(conversation);
    return <ConversationRow key={conversation.id} {...rowProps} dimIcon={dimIcon} />;
  };

  // Collect all sortable IDs for the pinned section
  const pinnedIds = useMemo(() => pinnedConversations.map((c) => c.id), [pinnedConversations]);

  // Codex-style split: project folders (workspaces) on top, free conversations below.
  // Projects section: collect all workspace groups across timeline sections.
  const projectGroups = useMemo(() => {
    const addedAt = new Map(
      registeredProjects.map((entry) => [normalizeWorkspacePath(entry.workspace), entry.added_at] as const)
    );
    const seen = new Set<string>();
    const groups: ProjectGroup[] = [];
    for (const section of timelineSections) {
      for (const item of section.items) {
        if (item.type === 'workspace' && item.workspaceGroup && !seen.has(item.workspaceGroup.workspace)) {
          const { workspace, display_name, conversations: groupConversations } = item.workspaceGroup;
          seen.add(workspace);
          groups.push({
            workspace,
            displayName: display_name,
            conversations: groupConversations,
            createdAt: Math.min(
              addedAt.get(normalizeWorkspacePath(workspace)) ?? Number.MAX_SAFE_INTEGER,
              ...groupConversations.map((conversation) => conversation.created_at ?? Number.MAX_SAFE_INTEGER)
            ),
          });
        }
      }
    }
    // Projects added from the "+" that have no chats yet.
    const known = new Set(groups.map((group) => normalizeWorkspacePath(group.workspace)));
    const added = registeredProjects
      .filter((entry) => !known.has(normalizeWorkspacePath(entry.workspace)))
      .map((entry) => ({
        workspace: entry.workspace,
        displayName: entry.workspace.split(/[\\/]/).filter(Boolean).pop() ?? entry.workspace,
        conversations: [] as TChatConversation[],
        createdAt: entry.added_at,
      }));
    return [...added, ...groups];
  }, [timelineSections, registeredProjects]);

  // Static order: chat activity never moves a project. Pinned projects sit under
  // Pinned in their pinned order; the rest keep their saved order, with projects
  // that have no saved place yet on top (newest first). Both lists can be dragged.
  const projectKey = useCallback((group: ProjectGroup) => normalizeWorkspacePath(group.workspace), []);
  const projectCreatedAt = useCallback((group: ProjectGroup) => group.createdAt, []);
  const pinnedProjectGroups = useMemo(() => {
    if (!projectLayoutSettled) return [];
    const byKey = new Map(projectGroups.map((group) => [projectKey(group), group]));
    return pinnedProjects.flatMap((key): ProjectGroup[] => {
      const group = byKey.get(key);
      return group ? [group] : [];
    });
  }, [projectLayoutSettled, projectGroups, pinnedProjects, projectKey]);
  const unpinnedProjectGroups = useMemo(() => {
    if (!projectLayoutSettled) return [];
    const pinned = new Set(pinnedProjects);
    return orderProjects(
      projectGroups.filter((group) => !pinned.has(projectKey(group))),
      projectOrder,
      projectKey,
      projectCreatedAt
    );
  }, [projectLayoutSettled, projectGroups, pinnedProjects, projectOrder, projectKey, projectCreatedAt]);
  const pinnedProjectKeys = useMemo(() => pinnedProjectGroups.map(projectKey), [pinnedProjectGroups, projectKey]);
  const unpinnedProjectKeys = useMemo(() => unpinnedProjectGroups.map(projectKey), [unpinnedProjectGroups, projectKey]);

  // Give every project a saved place as soon as the full list is known, so
  // later activity (or an archived chat changing its age) cannot move it.
  const placementAttemptRef = useRef('');
  useEffect(() => {
    if (!projectLayoutLoaded || !registryLoaded || conversations.length === 0) return;
    const unplaced = findUnplacedProjects(
      projectGroups.map((group) => ({ key: projectKey(group), createdAt: group.createdAt })),
      projectOrder
    );
    const signature = unplaced.join('\n');
    if (unplaced.length === 0 || placementAttemptRef.current === signature) return;
    placementAttemptRef.current = signature;
    placeNewProjects(unplaced).catch((error: unknown) => {
      console.error('[GroupedHistory] Failed to save project order:', error);
    });
  }, [projectLayoutLoaded, registryLoaded, conversations.length, projectGroups, projectOrder, projectKey]);

  const handleTogglePinProject = useCallback(
    (workspace: string, pinned: boolean) => {
      setProjectPinned(workspace, !pinned).catch(() => {
        Message.error(t('conversation.history.pinFailed'));
      });
    },
    [t]
  );

  const makeProjectDragEnd = useCallback(
    (orderedKeys: string[], save: (visibleOrder: string[]) => Promise<void>) => (event: DragEndEvent) => {
      const { active, over } = event;
      if (!over || active.id === over.id) return;
      const next = reorderSiderIds(orderedKeys, String(active.id), String(over.id));
      if (next === orderedKeys) return;
      save(next).catch(() => {
        Message.error(t('conversation.history.reorderProjectFailed'));
      });
    },
    [t]
  );
  const handlePinnedProjectDragEnd = useMemo(
    () => makeProjectDragEnd(pinnedProjectKeys, savePinnedProjectOrder),
    [makeProjectDragEnd, pinnedProjectKeys]
  );
  const handleProjectDragEnd = useMemo(
    () => makeProjectDragEnd(unpinnedProjectKeys, saveProjectOrder),
    [makeProjectDragEnd, unpinnedProjectKeys]
  );

  const projectWorkspaces = useMemo(
    () => new Set(projectGroups.map((group) => normalizeWorkspacePath(group.workspace))),
    [projectGroups]
  );

  const teamsByWorkspace = useMemo(() => {
    const grouped = new Map<string, typeof teams>();
    for (const team of teams) {
      const workspace = teamProjectWorkspace(team, teams);
      if (!workspace) continue;
      const group = grouped.get(workspace) ?? [];
      group.push(team);
      grouped.set(workspace, group);
    }
    for (const group of grouped.values()) {
      group.sort((a, b) => (b.updated_at || b.created_at) - (a.updated_at || a.created_at));
    }
    return grouped;
  }, [teams]);

  const startChatInProject = useCallback(
    (workspace: string) => {
      void navigate('/guid', { state: { workspace, workspaceMode: 'shared' } });
      onSessionClick?.();
    },
    [navigate, onSessionClick]
  );

  const renderProjectFolder = (group: ProjectGroup, pinned: boolean) => {
    const displayName = projectNames.displayName(group.workspace, group.displayName);
    return (
      <ProjectFolder
        key={group.workspace}
        sortId={projectKey(group)}
        workspace={group.workspace}
        displayName={displayName}
        conversations={group.conversations}
        teams={teamsByWorkspace.get(projectKey(group)) ?? []}
        showAll={fullHistoryWorkspaces.has(group.workspace)}
        onToggleHistory={() => toggleFullHistory(group.workspace)}
        pinned={pinned}
        draggable={isDragEnabled}
        expanded={expandedWorkspaces.includes(group.workspace)}
        siderCollapsed={collapsed}
        isMobile={isMobile}
        pathname={pathname}
        onToggle={() => handleToggleWorkspace(group.workspace)}
        onSessionClick={onSessionClick}
        onStartChat={() => startChatInProject(group.workspace)}
        onStartTeam={() => setTeamWorkspace(group.workspace)}
        onRename={() => projectNames.startRename(group.workspace, displayName)}
        onArchive={() => {
          if (group.conversations.length === 0) void unregisterProject(group.workspace);
          else handleArchiveProject(displayName, group.conversations, group.workspace);
        }}
        onTogglePin={() => handleTogglePinProject(group.workspace, pinned)}
        renderConversation={(conversation) => renderConversation(conversation, true)}
      />
    );
  };

  const projectDialogs = (
    <>
      <NewProjectModal
        visible={newProjectVisible}
        onClose={() => setNewProjectVisible(false)}
        onCreated={(workspace, start) => {
          setNewProjectVisible(false);
          if (start === 'team') setTeamWorkspace(workspace);
          else startChatInProject(workspace);
        }}
      />
      <TeamCreateModal
        visible={teamWorkspace !== null}
        initialWorkspace={teamWorkspace ?? undefined}
        onClose={() => setTeamWorkspace(null)}
        onCreated={(team) => {
          void refreshTeams();
          void navigate(`/team/${team.id}`);
        }}
      />
    </>
  );

  const addProjectButton = (
    <Tooltip content={t('conversation.history.newProject.title')} position='top'>
      <Button
        type='text'
        size='mini'
        aria-label={t('conversation.history.newProject.title')}
        data-testid='project-create-btn'
        className='!p-0 !w-20px !h-20px flex-center cursor-pointer transition-colors text-t-secondary hover:text-t-primary hover:!bg-fill-4 rd-4px -me-4px'
        onClick={() => setNewProjectVisible(true)}
      >
        <Plus theme='outline' size='14' fill='currentColor' className='block leading-none' />
      </Button>
    </Tooltip>
  );

  // Conversations section: keep timeline grouping (today/yesterday/...) but only show non-workspace conversations.
  const conversationOnlySections = useMemo(
    () =>
      timelineSections
        .map((section) => ({
          ...section,
          items: section.items.filter((item) => item.type === 'conversation' && item.conversation),
        }))
        .filter((section) => section.items.length > 0),
    [timelineSections]
  );

  if (timelineSections.length === 0 && pinnedConversations.length === 0 && projectGroups.length === 0) {
    return (
      <ProjectWorkspacesProvider value={projectWorkspaces}>
        {afterPinnedContent}
        {!collapsed && (
          <SectionLabel
            sectionKey='projects'
            label={t('conversation.history.projectsSection')}
            trailing={addProjectButton}
          />
        )}
        <div className='py-48px flex-center'>
          <Empty description={t('conversation.history.noHistory')} />
        </div>
        {projectDialogs}
      </ProjectWorkspacesProvider>
    );
  }

  return (
    <ProjectWorkspacesProvider value={projectWorkspaces}>
      {projectDialogs}
      <Modal
        title={t('conversation.history.renameProject')}
        visible={projectNames.target !== null}
        onOk={projectNames.confirmRename}
        onCancel={projectNames.cancelRename}
        okText={t('common.save')}
        cancelText={t('common.cancel')}
        confirmLoading={projectNames.saving}
        okButtonProps={{ disabled: !projectNames.name.trim() }}
        cancelButtonProps={{ disabled: projectNames.saving }}
        closable={!projectNames.saving}
        maskClosable={!projectNames.saving}
        escToExit={!projectNames.saving}
        unmountOnExit
        alignCenter
        getPopupContainer={() => document.body}
      >
        <Input
          autoFocus
          aria-label={t('common.name')}
          value={projectNames.name}
          onChange={projectNames.setName}
          onFocus={(event) => event.target.select()}
          onPressEnter={(event) => {
            if (!event.nativeEvent.isComposing) void projectNames.confirmRename();
          }}
          disabled={projectNames.saving}
          placeholder={t('conversation.history.renamePlaceholder')}
          allowClear
        />
      </Modal>
      <Modal
        title={t('conversation.history.renameTitle')}
        visible={renameModalVisible}
        onOk={handleRenameConfirm}
        onCancel={handleRenameCancel}
        okText={t('conversation.history.saveName')}
        cancelText={t('conversation.history.cancelEdit')}
        confirmLoading={renameLoading}
        okButtonProps={{ disabled: !renameModalName.trim() }}
        style={{ borderRadius: '12px' }}
        alignCenter
        getPopupContainer={() => document.body}
      >
        <Input
          autoFocus
          value={renameModalName}
          onChange={setRenameModalName}
          onPressEnter={handleRenameConfirm}
          placeholder={t('conversation.history.renamePlaceholder')}
          allowClear
        />
      </Modal>

      {batchMode && !collapsed && (
        <div className='px-12px pb-8px pt-2px sticky top-0 z-20 bg-[var(--bg-2)]'>
          <div className='rd-8px bg-fill-1 p-10px flex flex-col gap-8px border border-solid border-[rgba(var(--primary-6),0.08)]'>
            <div className='text-12px leading-18px text-t-secondary'>
              {t('conversation.history.selectedCount', { count: selectedCount })}
            </div>
            <div className='grid grid-cols-2 gap-6px'>
              <Button
                className='!w-full !justify-center !min-w-0 !h-30px !px-8px !text-12px whitespace-nowrap'
                size='mini'
                type='secondary'
                onClick={handleToggleSelectAll}
              >
                {allSelected ? t('common.cancel') : t('conversation.history.selectAll')}
              </Button>
              <Button
                className='!w-full !justify-center !min-w-0 !h-30px !px-8px !text-12px whitespace-nowrap'
                size='mini'
                type='primary'
                onClick={handleBatchArchive}
              >
                {t('conversation.history.batchArchive')}
              </Button>
            </div>
          </div>
        </div>
      )}

      {/* 归档项目确认弹窗 — 使用项目自家 AionModal + 圆角线框按钮（归档为非危险态，用主色） */}
      <AionModal
        visible={archiveProjectTarget !== null}
        style={{ width: '400px' }}
        header={{
          title: t('conversation.history.archiveProjectTitle'),
          showClose: true,
          style: { borderBottom: 'none' },
        }}
        onCancel={handleArchiveProjectCancel}
        footer={
          <div className='flex justify-end gap-12px pt-16px'>
            <button
              type='button'
              className='px-24px py-8px rounded-20px text-14px font-medium transition-all'
              style={{
                border: '1px solid var(--color-border-2)',
                backgroundColor: 'var(--color-fill-2)',
                color: 'var(--color-text-1)',
                cursor: archiveProjectLoading ? 'not-allowed' : 'pointer',
                opacity: archiveProjectLoading ? 0.55 : 1,
              }}
              onMouseEnter={(event) => {
                if (!archiveProjectLoading) event.currentTarget.style.backgroundColor = 'var(--color-fill-3)';
              }}
              onMouseLeave={(event) => {
                if (!archiveProjectLoading) event.currentTarget.style.backgroundColor = 'var(--color-fill-2)';
              }}
              onClick={handleArchiveProjectCancel}
              disabled={archiveProjectLoading}
            >
              {t('common.cancel')}
            </button>
            <button
              type='button'
              className='px-24px py-8px rounded-20px text-14px font-medium transition-all'
              style={{
                border: '1px solid rgb(var(--primary-6))',
                backgroundColor: 'transparent',
                color: 'rgb(var(--primary-6))',
                cursor: archiveProjectLoading ? 'not-allowed' : 'pointer',
                opacity: archiveProjectLoading ? 0.55 : 1,
              }}
              onMouseEnter={(event) => {
                if (!archiveProjectLoading) {
                  event.currentTarget.style.backgroundColor = 'rgba(var(--primary-6), 0.08)';
                }
              }}
              onMouseLeave={(event) => {
                if (!archiveProjectLoading) event.currentTarget.style.backgroundColor = 'transparent';
              }}
              onClick={() => void handleArchiveProjectConfirm()}
              disabled={archiveProjectLoading}
            >
              {archiveProjectLoading ? t('conversation.history.archiving') : t('conversation.history.archiveProject')}
            </button>
          </div>
        }
      >
        <div className='text-14px leading-22px text-t-secondary'>
          {t('conversation.history.archiveProjectConfirm', {
            name: archiveProjectTarget?.name ?? '',
            count: archiveProjectTarget?.conversations.length ?? 0,
          })}
        </div>
      </AionModal>

      <div>
        {/* L1: Pinned section — pinned projects, then pinned chats; each list drags to reorder */}
        {(pinnedProjectGroups.length > 0 || pinnedConversations.length > 0) && (
          <div className='min-w-0'>
            {!collapsed && <SectionLabel sectionKey='pinned' label={t('conversation.history.pinnedSection')} />}
            {!collapsedSections.has('pinned') && (
              <>
                <DndContext
                  sensors={sensors}
                  collisionDetection={closestCenter}
                  modifiers={[restrictToVerticalAxis]}
                  onDragEnd={handlePinnedProjectDragEnd}
                >
                  <SortableContext items={pinnedProjectKeys} strategy={verticalListSortingStrategy}>
                    {pinnedProjectGroups.map((group) => renderProjectFolder(group, true))}
                  </SortableContext>
                </DndContext>
                <DndContext
                  sensors={sensors}
                  collisionDetection={closestCenter}
                  modifiers={[restrictToVerticalAxis]}
                  onDragEnd={handleDragEnd}
                >
                  <SortableContext items={pinnedIds} strategy={verticalListSortingStrategy}>
                    <div className='min-w-0'>
                      {pinnedConversations.map((conversation) => {
                        const props = getConversationRowProps(conversation);
                        return isDragEnabled ? (
                          <SortableConversationRow key={conversation.id} {...props} />
                        ) : (
                          <ConversationRow key={conversation.id} {...props} />
                        );
                      })}
                    </div>
                  </SortableContext>
                </DndContext>
              </>
            )}
          </div>
        )}

        {/* Slot 由父级（Sider）填入：例如 Team / CronJob sections，位于「置顶」之后、「项目」之前 */}
        {afterPinnedContent}

        {/* L1: Projects section — workspace folders in a fixed order the user can drag */}
        {(unpinnedProjectGroups.length > 0 || !collapsed) && (
          <div className='min-w-0'>
            {!collapsed && (
              <SectionLabel
                sectionKey='projects'
                label={t('conversation.history.projectsSection')}
                trailing={addProjectButton}
              />
            )}
            {!collapsedSections.has('projects') && (
              <DndContext
                sensors={sensors}
                collisionDetection={closestCenter}
                modifiers={[restrictToVerticalAxis]}
                onDragEnd={handleProjectDragEnd}
              >
                <SortableContext items={unpinnedProjectKeys} strategy={verticalListSortingStrategy}>
                  {unpinnedProjectGroups.map((group) => renderProjectFolder(group, false))}
                </SortableContext>
              </DndContext>
            )}
          </div>
        )}

        {/* L1: Conversations section — peer to projects, internally split by timeline */}
        {conversationOnlySections.length > 0 && (
          <div className='min-w-0'>
            {!collapsed && (
              <SectionLabel sectionKey='conversations' label={t('conversation.history.conversationsSection')} />
            )}
            {!collapsedSections.has('conversations') &&
              conversationOnlySections.map((section) => (
                <div key={section.timeline} className='min-w-0'>
                  {!collapsed && conversationOnlySections.length > 1 && (
                    <div className='flex items-center px-16px h-24px select-none'>
                      <span className='text-12px text-t-secondary font-[500] leading-none'>{section.timeline}</span>
                    </div>
                  )}
                  {section.items.map((item) =>
                    item.type === 'conversation' && item.conversation ? renderConversation(item.conversation) : null
                  )}
                </div>
              ))}
          </div>
        )}
      </div>
    </ProjectWorkspacesProvider>
  );
};

export default WorkspaceGroupedHistory;
