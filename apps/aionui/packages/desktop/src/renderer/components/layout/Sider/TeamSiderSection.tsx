/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { EditOne, FolderClose, Peoples, Plus, Pushpin, Right } from '@icon-park/react';
import { Input, Message, Modal, Spin, Tooltip } from '@arco-design/web-react';
import type { DragEndEvent } from '@dnd-kit/core';
import { DndContext, PointerSensor, closestCenter, useSensor, useSensors } from '@dnd-kit/core';
import { SortableContext, verticalListSortingStrategy } from '@dnd-kit/sortable';
import classNames from 'classnames';
import React, { useCallback, useEffect, useMemo, useState } from 'react';
import { useTranslation } from 'react-i18next';
import { useNavigate } from 'react-router-dom';
import { useSWRConfig } from 'swr';
import { useLayoutContext } from '@renderer/hooks/context/LayoutContext';
import { restrictToVerticalAxis } from '@renderer/utils/ui/dndModifiers';
import { cleanupSiderTooltips } from '@renderer/utils/ui/siderTooltip';
import { blurActiveElement } from '@renderer/utils/ui/focus';
import { useTeamList } from '@renderer/pages/team/hooks/useTeamList';
import { useSiderTeamBadges } from '@renderer/pages/team/hooks/useSiderTeamBadges';
import TeamCreateModal from '@renderer/pages/team/components/TeamCreateModal';
import { ipcBridge } from '@/common';
import { orderTeamFamilies } from '@/common/adapter/teamMapper';
import type { TTeam } from '@/common/types/team/teamTypes';
import { teamProjectWorkspace, useProjectWorkspaces } from '@renderer/hooks/context/ProjectWorkspacesContext';
import { confirmArchiveRunningWork } from '@renderer/pages/conversation/GroupedHistory/components/confirmArchiveRunningWork';
import { teamArchiveActivity } from '@renderer/pages/conversation/GroupedHistory/utils/archiveActivity';
import SiderItem from './SiderItem';
import type { SiderMenuItem } from './SiderItem';
import SortableSiderEntry from './SortableSiderEntry';
import { placeVisibleSiderOrder, readStoredSiderOrder, reorderSiderIds, writeStoredSiderOrder } from './siderOrder';
import { useSiderTeamRunning } from './useSiderTeamRunning';

const TEAM_PINNED_KEY = 'team-pinned-ids';
const TEAM_ORDER_KEY = 'team-sider-order';

type SiderTooltipProps = React.ComponentProps<typeof Tooltip>;

interface TeamSiderSectionProps {
  createTeamRequest?: number;
  collapsed: boolean;
  pathname: string;
  siderTooltipProps: Partial<SiderTooltipProps>;
  onSessionClick?: () => void;
  /**
   * Render only this project's Teams, nested under its sidebar row (no section
   * header). Without it, the section lists Teams that belong to no project.
   */
  projectTeams?: TTeam[];
}

const TeamSiderSection: React.FC<TeamSiderSectionProps> = ({
  collapsed,
  pathname,
  siderTooltipProps,
  onSessionClick,
  projectTeams,
  createTeamRequest,
}) => {
  const { t } = useTranslation();
  const navigate = useNavigate();
  const { teams: allTeams, mutate: refreshTeams } = useTeamList();
  const projectWorkspaces = useProjectWorkspaces();
  const nested = projectTeams !== undefined;
  const teams = useMemo(() => {
    // The collapsed rail keeps every Team as an icon; project nesting is a list view.
    if (collapsed) return allTeams;
    if (projectTeams) return projectTeams;
    if (!projectWorkspaces) return allTeams;
    return allTeams.filter((team) => {
      const workspace = teamProjectWorkspace(team, allTeams);
      return !workspace || !projectWorkspaces.has(workspace);
    });
  }, [allTeams, collapsed, projectTeams, projectWorkspaces]);
  const teamBadgeCounts = useSiderTeamBadges(teams);
  const isTeamRunning = useSiderTeamRunning(teams);
  const { mutate: globalMutate } = useSWRConfig();

  const [createTeamVisible, setCreateTeamVisible] = useState(false);
  const lastRequest = React.useRef(createTeamRequest);
  useEffect(() => {
    if (createTeamRequest && lastRequest.current !== createTeamRequest) setCreateTeamVisible(true);
    lastRequest.current = createTeamRequest;
  }, [createTeamRequest]);
  const [expanded, setExpanded] = useState<boolean>(() => localStorage.getItem('team-section-expanded') === 'true');
  useEffect(() => {
    localStorage.setItem('team-section-expanded', String(expanded));
  }, [expanded]);

  const [pinnedIds, setPinnedIds] = useState<string[]>(() => {
    try {
      return JSON.parse(localStorage.getItem(TEAM_PINNED_KEY) ?? '[]') as string[];
    } catch {
      return [];
    }
  });

  const togglePin = useCallback((id: string) => {
    setPinnedIds((prev) => {
      const next = prev.includes(id) ? prev.filter((x) => x !== id) : [...prev, id];
      localStorage.setItem(TEAM_PINNED_KEY, JSON.stringify(next));
      return next;
    });
  }, []);

  const [renameVisible, setRenameVisible] = useState(false);
  const [renameId, setRenameId] = useState<string | null>(null);
  const [renameName, setRenameName] = useState('');
  const [renameLoading, setRenameLoading] = useState(false);

  const handleRenameConfirm = useCallback(async () => {
    if (!renameId || !renameName.trim()) return;
    setRenameLoading(true);
    try {
      await ipcBridge.team.renameTeam.invoke({ id: renameId, name: renameName.trim() });
      await refreshTeams();
      await globalMutate(`team/${renameId}`);
      Message.success(t('team.sider.renameSuccess'));
      setRenameVisible(false);
      setRenameId(null);
      setRenameName('');
    } catch (err) {
      console.error('Failed to rename team:', err);
      Message.error(t('team.sider.rename'));
    } finally {
      setRenameLoading(false);
    }
  }, [globalMutate, refreshTeams, renameId, renameName, t]);

  const [teamOrder, setTeamOrder] = useState<string[]>(() => readStoredSiderOrder(TEAM_ORDER_KEY));

  const sortedTeams = useMemo(() => {
    return orderTeamFamilies(teams, pinnedIds, teamOrder);
  }, [teams, pinnedIds, teamOrder]);

  // A family is a top-level Team plus the subteams listed under it; families drag as one row.
  const teamFamilies = useMemo(() => {
    const ids = new Set(teams.map((team) => team.id));
    const families: TTeam[][] = [];
    for (const team of sortedTeams) {
      const isChild = Boolean(team.subteam && ids.has(team.subteam.parent_team_id));
      if (isChild && families.length > 0) families[families.length - 1].push(team);
      else families.push([team]);
    }
    return families;
  }, [sortedTeams, teams]);
  const familyIds = useMemo(() => teamFamilies.map((family) => family[0].id), [teamFamilies]);

  const layout = useLayoutContext();
  const isDragEnabled = !collapsed && !(layout?.isMobile ?? false);
  const sensors = useSensors(useSensor(PointerSensor, { activationConstraint: { distance: 8 } }));

  const handleDragEnd = useCallback(
    (event: DragEndEvent) => {
      const { active, over } = event;
      if (!over || active.id === over.id) return;
      const activeId = String(active.id);
      const overId = String(over.id);
      // Pinned Teams stay above the rest; reorder only within the same group.
      if (pinnedIds.includes(activeId) !== pinnedIds.includes(overId)) return;
      const next = reorderSiderIds(familyIds, activeId, overId);
      if (next === familyIds) return;
      setTeamOrder((previous) => {
        const updated = placeVisibleSiderOrder(previous, next);
        writeStoredSiderOrder(TEAM_ORDER_KEY, updated);
        return updated;
      });
    },
    [familyIds, pinnedIds]
  );

  const handleTeamClick = useCallback(
    (team_id: string, newSubteam = false) => {
      cleanupSiderTooltips();
      blurActiveElement();
      const search = newSubteam ? `?newSubteam=${encodeURIComponent(team_id)}` : '';
      Promise.resolve(navigate(`/team/${team_id}${search}`)).catch(console.error);
      if (onSessionClick) onSessionClick();
    },
    [navigate, onSessionClick]
  );

  // Archive-first: teams are archived (not hard-deleted) from the sider. The
  // backend team list excludes archived rows, so the refresh drops it here;
  // the archive page in Settings picks it up for restore or permanent delete.
  const archiveTeamNow = useCallback(
    async (team_id: string) => {
      try {
        await ipcBridge.sidebar.archive.invoke({ item_type: 'team', item_id: team_id });
        await refreshTeams();
        Message.success(t('team.sider.archiveSuccess'));
        if (window.location.hash.includes(`/team/${team_id}`)) {
          window.location.hash = '#/';
        }
      } catch (err) {
        console.error('Failed to archive team:', err);
        Message.error(t('team.sider.archiveFailed'));
      }
    },
    [refreshTeams, t]
  );

  // Archiving a team tears down its run and member agents, so a team with active work asks first.
  const handleArchiveTeam = useCallback(
    async (team_id: string) => {
      const team = teams.find((candidate) => candidate.id === team_id);
      const activity = teamArchiveActivity({
        running: isTeamRunning(team_id),
        pendingConfirmations: teamBadgeCounts.get(team_id) ?? 0,
        members: (team?.assistants ?? []).map((assistant) => ({
          id: assistant.conversation_id || assistant.slot_id,
          label: assistant.assistant_name,
        })),
      });
      if (team && activity.length > 0) {
        confirmArchiveRunningWork({
          name: team.name,
          activity,
          t,
          onConfirm: () => archiveTeamNow(team_id),
        });
        return;
      }
      await archiveTeamNow(team_id);
    },
    [archiveTeamNow, isTeamRunning, teamBadgeCounts, teams, t]
  );

  if (nested && teams.length === 0) return null;

  return (
    <>
      {collapsed ? (
        sortedTeams.length > 0 && (
          <div className='shrink-0 flex flex-col gap-2px'>
            {sortedTeams.map((team) => {
              const isActive = pathname.startsWith(`/team/${team.id}`);
              const isRunning = isTeamRunning(team.id);
              return (
                <Tooltip key={team.id} {...siderTooltipProps} content={team.name} position='right'>
                  <div
                    data-testid={`collapsed-team-item-${team.id}`}
                    className={classNames(
                      'relative w-full h-40px flex items-center justify-center cursor-pointer transition-colors rd-8px',
                      isActive ? '!bg-active' : 'hover:bg-fill-3 active:bg-fill-4'
                    )}
                    onClick={() => handleTeamClick(team.id)}
                  >
                    {isRunning ? (
                      <span
                        data-testid={`collapsed-team-spinner-${team.id}`}
                        className='flex items-center justify-center'
                      >
                        <Spin size={16} />
                      </span>
                    ) : (
                      <Peoples
                        data-testid={`collapsed-team-icon-${team.id}`}
                        theme='filled'
                        size='16'
                        fill='rgb(var(--blue-6))'
                        style={{ lineHeight: 0 }}
                      />
                    )}
                    {(teamBadgeCounts.get(team.id) ?? 0) > 0 && (
                      <span
                        className='absolute top-4px end-4px w-18px h-18px rounded-full text-10px font-bold flex items-center justify-center leading-none bg-danger-6 text-white'
                        style={{ lineHeight: 1 }}
                      >
                        {(teamBadgeCounts.get(team.id) ?? 0) > 99 ? '99+' : teamBadgeCounts.get(team.id)}
                      </span>
                    )}
                  </div>
                </Tooltip>
              );
            })}
          </div>
        )
      ) : (
        <div className='shrink-0 flex flex-col gap-2px'>
          {!nested && (
            <div
              className='group/label sider-section-label flex items-center px-12px h-28px select-none sticky top-0 z-10 mt-8px cursor-pointer'
              data-testid='team-section-toggle'
              data-empty-team={teams.length === 0 || undefined}
              onClick={() => setExpanded((v) => !v)}
            >
              <span className='text-14px text-t-tertiary sider-section-title group-hover/label:text-t-primary transition-colors font-[500] leading-none'>
                {t('team.sider.title')}
              </span>
              <span className='ms-2px flex items-center justify-center opacity-0 group-hover/label:opacity-100 transition-opacity text-t-tertiary shrink-0'>
                <Right
                  theme='outline'
                  size={12}
                  className={classNames('transition-transform duration-150', { 'rotate-90': expanded })}
                />
              </span>
              {/* [E2E SYNC] data-testid="team-create-btn" 是 E2E 测试的入口 selector，不得删除或重命名。
                如需修改，必须同步更新 tests/e2e/cases/teams/team-create.e2e.ts。 */}
              <Tooltip content={t('team.sider.createTeam')} position='top'>
                <div
                  data-testid='team-create-btn'
                  className='ms-auto -me-4px size-20px rd-4px flex items-center justify-center hover:bg-fill-4 transition-all shrink-0 cursor-pointer text-t-secondary hover:text-t-primary'
                  onClick={(e) => {
                    e.stopPropagation();
                    setCreateTeamVisible(true);
                  }}
                >
                  <Plus
                    theme='outline'
                    size='14'
                    fill='currentColor'
                    className='block leading-none'
                    style={{ lineHeight: 0 }}
                  />
                </div>
              </Tooltip>
            </div>
          )}
          {(expanded || nested) && teamFamilies.length > 0 && (
            <DndContext
              sensors={sensors}
              collisionDetection={closestCenter}
              modifiers={[restrictToVerticalAxis]}
              onDragEnd={handleDragEnd}
            >
              <SortableContext items={familyIds} strategy={verticalListSortingStrategy}>
                {teamFamilies.map((family) => (
                  <SortableSiderEntry
                    key={family[0].id}
                    id={family[0].id}
                    disabled={!isDragEnabled}
                    testId={`team-family-${family[0].id}`}
                    className='flex flex-col gap-2px'
                  >
                    {family.map((team) => {
                      const isPinned = pinnedIds.includes(team.id);
                      const menuItems: SiderMenuItem[] = [
                        {
                          key: 'pin',
                          icon: <Pushpin theme='outline' size='14' />,
                          label: isPinned ? t('team.sider.unpin') : t('team.sider.pin'),
                        },
                        {
                          key: 'rename',
                          icon: <EditOne theme='outline' size='14' />,
                          label: t('team.sider.rename'),
                        },
                        {
                          key: 'archive',
                          icon: <FolderClose theme='outline' size='14' />,
                          label: t('team.sider.archive'),
                        },
                      ];
                      if (team.workspace_mode === 'isolated' && !team.subteam) {
                        menuItems.push({
                          key: 'new-subteam',
                          icon: <Plus theme='outline' size='14' />,
                          label: t('team.subteams.newSubteam'),
                        });
                      }
                      const teamBadge = teamBadgeCounts.get(team.id) ?? 0;
                      const isRunning = isTeamRunning(team.id);
                      return (
                        <div
                          key={team.id}
                          className={classNames('relative group', {
                            'ml-16px border-l border-border-2': Boolean(
                              team.subteam && teams.some((parent) => parent.id === team.subteam?.parent_team_id)
                            ),
                          })}
                        >
                          <SiderItem
                            icon={
                              isRunning ? (
                                <span
                                  data-testid={`team-spinner-${team.id}`}
                                  className='flex items-center justify-center'
                                >
                                  <Spin size={16} />
                                </span>
                              ) : (
                                <Peoples
                                  data-testid={`team-icon-${team.id}`}
                                  theme='filled'
                                  size='16'
                                  fill='rgb(var(--blue-6))'
                                  style={{ lineHeight: 0 }}
                                />
                              )
                            }
                            name={team.name}
                            selected={pathname.startsWith(`/team/${team.id}`)}
                            pinned={isPinned && !isRunning}
                            menuItems={menuItems}
                            onMenuAction={(key) => {
                              if (key === 'pin') {
                                togglePin(team.id);
                              } else if (key === 'rename') {
                                setRenameId(team.id);
                                setRenameName(team.name);
                                setRenameVisible(true);
                              } else if (key === 'archive') {
                                void handleArchiveTeam(team.id);
                              } else if (key === 'new-subteam') {
                                handleTeamClick(team.id, true);
                              }
                            }}
                            onClick={() => handleTeamClick(team.id)}
                          />
                          {teamBadge > 0 && (
                            <span
                              className='absolute end-11px top-1/2 -translate-y-1/2 w-18px h-18px rounded-full text-10px font-bold flex items-center justify-center pointer-events-none z-10 group-hover:hidden bg-danger-6 text-white'
                              style={{ lineHeight: 1 }}
                            >
                              {teamBadge > 99 ? '99+' : teamBadge}
                            </span>
                          )}
                        </div>
                      );
                    })}
                  </SortableSiderEntry>
                ))}
              </SortableContext>
            </DndContext>
          )}
        </div>
      )}
      {!nested && (
        <TeamCreateModal
          visible={createTeamVisible}
          onClose={() => setCreateTeamVisible(false)}
          onCreated={(team) => {
            void refreshTeams();
            Promise.resolve(navigate(`/team/${team.id}`)).catch(console.error);
          }}
        />
      )}
      <Modal
        title={t('team.sider.renameTitle')}
        visible={renameVisible}
        onOk={() => void handleRenameConfirm()}
        onCancel={() => {
          setRenameVisible(false);
          setRenameId(null);
          setRenameName('');
        }}
        okText={t('team.sider.renameOk')}
        cancelText={t('team.sider.renameCancel')}
        confirmLoading={renameLoading}
        okButtonProps={{ disabled: !renameName.trim() }}
        style={{ borderRadius: '12px' }}
        alignCenter
        getPopupContainer={() => document.body}
      >
        <Input
          autoFocus
          value={renameName}
          onChange={setRenameName}
          onPressEnter={() => void handleRenameConfirm()}
          placeholder={t('team.sider.renamePlaceholder')}
          allowClear
        />
      </Modal>
    </>
  );
};

export default TeamSiderSection;
