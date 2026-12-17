import classNames from 'classnames';
import React, { Suspense, useCallback, useEffect, useRef, useState } from 'react';
import { useLocation, useNavigate } from 'react-router-dom';
import { usePreviewContext } from '@renderer/pages/conversation/Preview/context/PreviewContext';
import { cleanupSiderTooltips, getSiderTooltipProps } from '@renderer/utils/ui/siderTooltip';
import { useAuth } from '@renderer/hooks/context/AuthContext';
import { useLayoutContext } from '@renderer/hooks/context/LayoutContext';
import { blurActiveElement } from '@renderer/utils/ui/focus';
import { useThemeContext } from '@renderer/hooks/context/ThemeContext';
import { SiderToolbar, SiderSearchEntry } from './SiderNav';
import { WorkspaceNav } from './SiderNav/WorkspaceNav';
import SiderFooter from './SiderFooter';
import SidebarTabs, { SIDEBAR_TABS, resolveSidebarTab, type SidebarTab } from './SidebarTabs';
import { hermesTabMark, useHermesActivity, useHermesStatus } from '@renderer/pages/hermes/hooks/useHermes';
import { useIntegrations } from '@renderer/hooks/integrations/useIntegrations';
import {
  rememberProjectsPath,
  useFallbackToProjects,
  visibleSidebarTabs,
} from '@renderer/hooks/integrations/visibleSidebarTabs';
import TeamSiderSection from './TeamSiderSection';
import siderStyles from './Sider.module.css';

const WorkspaceGroupedHistory = React.lazy(() => import('@renderer/pages/conversation/GroupedHistory'));
const SettingsSider = React.lazy(() => import('@renderer/pages/settings/components/SettingsSider'));
const GrokBotSider = React.lazy(() => import('@renderer/components/grokbot/GrokBotSider'));
const HermesSider = React.lazy(() => import('@renderer/components/hermes/HermesSider'));

interface SiderProps {
  onSessionClick?: () => void;
  collapsed?: boolean;
}

const Sider: React.FC<SiderProps> = ({ onSessionClick, collapsed = false }) => {
  const layout = useLayoutContext();
  const isMobile = layout?.isMobile ?? false;
  const location = useLocation();
  const { pathname, search, hash } = location;

  const navigate = useNavigate();
  const { closePreview, clearPreviewForScope } = usePreviewContext();
  const { logout, status } = useAuth();
  const { theme, setTheme } = useThemeContext();
  const [createTeamRequest, requestTeam] = useState(0);
  const [isBatchMode, setIsBatchMode] = useState(false);
  const isSettings = pathname.startsWith('/settings');
  const activeTab = resolveSidebarTab(pathname);
  const isGrokBots = activeTab === 'grokbots';
  const isHermes = activeTab === 'hermes';
  const useProjectsRail = activeTab === 'projects' || pathname === '/hermes';
  const {
    settings: integrations,
    grokBotAvailable: grokBotEnabled,
    hermesAvailable: hermesEnabled,
  } = useIntegrations();
  // Grok Bots and Hermes are opt-in per host and the host owner's alone: a tab shows only
  // while its switch is on and the user owns the host, and an unavailable app loads
  // nothing and listens to nothing.
  const { data: hermesStatus } = useHermesStatus(hermesEnabled);
  // Even with the switch on, Hermes is hidden when the host has it off (or does not answer), unless the user is already on it.
  const hermesVisible = hermesEnabled && ((hermesStatus !== undefined && hermesStatus.mode !== 'off') || isHermes);
  const sidebarTabs: SidebarTab[] = visibleSidebarTabs(integrations).filter((tab) => tab !== 'hermes' || hermesVisible);
  // A dot on the Hermes tab when a thread waits on the user or a job finished unseen.
  const { data: hermesActivity } = useHermesActivity(
    hermesEnabled && hermesStatus !== undefined && hermesStatus.mode !== 'off'
  );
  const hermesMark = hermesVisible ? hermesTabMark(hermesActivity) : undefined;
  const lastNonSettingsPathRef = useRef('/guid');
  // Grok Bots and Hermes are sibling apps, not projects. Remember where the user was in
  // Projects so the tab switch is reversible, and only mount a mirror once first opened.
  const lastProjectsPathRef = useRef('/guid');
  const [grokBotsMounted, setGrokBotsMounted] = useState(
    () => resolveSidebarTab(window.location.pathname) === 'grokbots'
  );
  const [hermesMounted, setHermesMounted] = useState(() => resolveSidebarTab(window.location.pathname) === 'hermes');
  const showLogout =
    typeof window !== 'undefined' && !(window as { electronAPI?: unknown }).electronAPI && status === 'authenticated';

  useEffect(() => {
    if (!pathname.startsWith('/settings')) {
      lastNonSettingsPathRef.current = `${pathname}${search}${hash}`;
    }
  }, [pathname, search, hash]);

  // The open tab was just switched off: land back in Projects, where the user last was.
  useFallbackToProjects(activeTab, integrations, () => {
    setGrokBotsMounted(false);
    setHermesMounted(false);
    Promise.resolve(navigate(lastProjectsPathRef.current || '/guid', { replace: true })).catch((error) => {
      console.error('Navigation failed:', error);
    });
  });

  useEffect(() => {
    if (isGrokBots) setGrokBotsMounted(true);
    else if (isHermes) setHermesMounted(true);
    else if (pathname === '/guid' || pathname.startsWith('/conversation/') || pathname.startsWith('/team/')) {
      lastProjectsPathRef.current = `${pathname}${search}${hash}`;
      rememberProjectsPath(lastProjectsPathRef.current);
    }
  }, [isGrokBots, isHermes, pathname, search, hash]);

  const handleNewChat = () => {
    cleanupSiderTooltips();
    blurActiveElement();
    closePreview();
    setIsBatchMode(false);
    Promise.resolve(navigate('/guid', { state: { resetAssistant: true } })).catch((error) => {
      console.error('Navigation failed:', error);
    });
    if (onSessionClick) {
      onSessionClick();
    }
  };

  const handleSettingsClick = () => {
    cleanupSiderTooltips();
    blurActiveElement();
    if (isSettings) {
      const target = lastNonSettingsPathRef.current || '/guid';
      Promise.resolve(navigate(target)).catch((error) => {
        console.error('Navigation failed:', error);
      });
    } else {
      Promise.resolve(navigate('/settings/agent')).catch((error) => {
        console.error('Navigation failed:', error);
      });
    }
    if (onSessionClick) {
      onSessionClick();
    }
  };

  const handleConversationSelect = () => {
    cleanupSiderTooltips();
    blurActiveElement();
    // Do NOT call closePreview() here. conversation/index.tsx calls
    // closePreviewIfScopeChanged() once the conversation data loads, which
    // keeps the preview open when switching between conversations of the same
    // scope and closes it only when the scope (today = workspace) actually changes.
    setIsBatchMode(false);
  };

  const handleScheduledClick = () => {
    cleanupSiderTooltips();
    blurActiveElement();
    closePreview();
    setIsBatchMode(false);
    Promise.resolve(navigate('/scheduled')).catch((error) => {
      console.error('Navigation failed:', error);
    });
    if (onSessionClick) {
      onSessionClick();
    }
  };

  const handleUsageClick = () => {
    cleanupSiderTooltips();
    blurActiveElement();
    closePreview();
    setIsBatchMode(false);
    Promise.resolve(navigate('/usage')).catch((error) => {
      console.error('Navigation failed:', error);
    });
    if (onSessionClick) {
      onSessionClick();
    }
  };

  const handleAssistantClick = () => {
    cleanupSiderTooltips();
    blurActiveElement();
    closePreview();
    setIsBatchMode(false);
    Promise.resolve(navigate('/assistants')).catch((error) => {
      console.error('Navigation failed:', error);
    });
    if (onSessionClick) {
      onSessionClick();
    }
  };

  const handleTabSelect = (tab: SidebarTab) => {
    const target = SIDEBAR_TABS[tab].root ?? (lastProjectsPathRef.current || '/guid');
    cleanupSiderTooltips();
    blurActiveElement();
    closePreview();
    setIsBatchMode(false);
    Promise.resolve(navigate(target)).catch((error) => {
      console.error('Navigation failed:', error);
    });
    if (onSessionClick) {
      onSessionClick();
    }
  };

  const handleQuickThemeToggle = () => {
    void setTheme(theme === 'dark' ? 'light' : 'dark');
  };

  const handleLogout = useCallback(async () => {
    cleanupSiderTooltips();
    blurActiveElement();
    // Hide the panel now so the UI responds immediately; the tabs themselves are
    // discarded after logout resolves, below.
    closePreview();
    try {
      await logout();
    } catch (error) {
      console.error('Logout failed:', error);
      return; // logout 失败时不执行后续操作
    }
    // Discard this account's tabs from memory.
    //
    // `clearAuthCache` (inside logout) already deletes the stored `preview-ui:`
    // keys, but PreviewProvider is mounted at the app root and does not unmount on
    // logout, so its state survives. The persist effect depends on [tabs,
    // activeTabId, isOpen] and is still live — so the next change of any of those
    // would write this account's tabs straight back to disk, undoing the very
    // cleanup that ran moments earlier and showing them to whoever logs in next.
    //
    // Done after `await logout()` rather than before: discarding first would throw
    // the tabs away even on a path that left the user signed in.
    clearPreviewForScope();
    if (onSessionClick) {
      onSessionClick();
    }
  }, [closePreview, clearPreviewForScope, logout, onSessionClick]);

  useEffect(() => {
    if (!showLogout) return;

    const handleKeyDown = (event: KeyboardEvent) => {
      if ((event.metaKey || event.ctrlKey) && event.shiftKey && event.key.toLowerCase() === 'l') {
        event.preventDefault();
        handleLogout();
      }
    };

    window.addEventListener('keydown', handleKeyDown);
    return () => {
      window.removeEventListener('keydown', handleKeyDown);
    };
  }, [handleLogout, showLogout]);

  const tooltipEnabled = collapsed && !isMobile;
  const siderTooltipProps = getSiderTooltipProps(tooltipEnabled);

  const workspaceHistoryProps = {
    collapsed,
    tooltipEnabled,
    onSessionClick,
    batchMode: isBatchMode,
    onBatchModeChange: setIsBatchMode,
  };

  return (
    <div className='size-full flex flex-col relative'>
      {/* Main content area */}
      <div className='flex-1 min-h-0 overflow-hidden'>
        {isSettings ? (
          <Suspense fallback={<div className='size-full' />}>
            <SettingsSider collapsed={collapsed} tooltipEnabled={tooltipEnabled} />
          </Suspense>
        ) : (
          <div className='size-full flex flex-col gap-2px'>
            {!useProjectsRail && (
              <SidebarTabs
                active={activeTab}
                tabs={sidebarTabs}
                marks={{ hermes: hermesMark }}
                onSelect={handleTabSelect}
              />
            )}
            {/* Projects stays mounted (merely hidden) so its scroll position and
                expansion state survive a round-trip through the other tab. */}
            <div className={classNames('flex-1 min-h-0', !useProjectsRail && 'hidden')}>
              <div className='size-full flex flex-col gap-2px'>
                <SiderToolbar
                  isMobile={isMobile}
                  isBatchMode={isBatchMode}
                  collapsed={collapsed}
                  siderTooltipProps={siderTooltipProps}
                  onNewChat={handleNewChat}
                  onToggleBatchMode={() => setIsBatchMode((prev) => !prev)}
                />
                <SiderSearchEntry
                  isMobile={isMobile}
                  collapsed={collapsed}
                  siderTooltipProps={siderTooltipProps}
                  onConversationSelect={handleConversationSelect}
                  onSessionClick={onSessionClick}
                />
                <WorkspaceNav
                  isHermes={isHermes}
                  createTeam={() => requestTeam((value) => value + 1)}
                  openActivity={() => {
                    cleanupSiderTooltips();
                    blurActiveElement();
                    closePreview();
                    setIsBatchMode(false);
                    void navigate('/activity');
                    onSessionClick?.();
                  }}
                  openHermes={hermesVisible ? () => handleTabSelect('hermes') : undefined}
                  hermesMark={hermesMark}
                  openBots={grokBotEnabled ? () => handleTabSelect('grokbots') : undefined}
                  assistants={handleAssistantClick}
                  scheduled={handleScheduledClick}
                  usage={handleUsageClick}
                />
                <div className='h-16px shrink-0' />
                {/* Scrollable content: pinned → team (slot) → projects → conversations */}
                <div className={classNames('flex-1 min-h-0 overflow-y-auto', siderStyles.scrollArea)}>
                  <Suspense fallback={<div className='min-h-200px' />}>
                    <WorkspaceGroupedHistory
                      {...workspaceHistoryProps}
                      afterPinnedContent={
                        <>
                          <TeamSiderSection
                            createTeamRequest={createTeamRequest}
                            collapsed={collapsed}
                            pathname={pathname}
                            siderTooltipProps={siderTooltipProps}
                            onSessionClick={onSessionClick}
                          />
                        </>
                      }
                    />
                  </Suspense>
                </div>
              </div>
            </div>
            {grokBotEnabled && grokBotsMounted && (
              <div className={classNames('flex-1 min-h-0', !isGrokBots && 'hidden')}>
                <Suspense fallback={<div className='size-full' />}>
                  <GrokBotSider collapsed={collapsed} onSessionClick={onSessionClick} />
                </Suspense>
              </div>
            )}
            {hermesEnabled && hermesMounted && !useProjectsRail && (
              <div className={classNames('flex-1 min-h-0', !isHermes && 'hidden')}>
                <Suspense fallback={<div className='size-full' />}>
                  <HermesSider collapsed={collapsed} onSessionClick={onSessionClick} />
                </Suspense>
              </div>
            )}
          </div>
        )}
      </div>
      {/* Footer */}
      <SiderFooter
        isMobile={isMobile}
        isSettings={isSettings}
        collapsed={collapsed}
        theme={theme}
        siderTooltipProps={siderTooltipProps}
        onSettingsClick={handleSettingsClick}
        onThemeToggle={handleQuickThemeToggle}
        showLogout={showLogout}
        onLogoutClick={handleLogout}
      />
    </div>
  );
};

export default Sider;
