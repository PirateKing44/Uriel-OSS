/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import React, { useEffect, useRef } from 'react';
import { useTranslation } from 'react-i18next';
import { useNavigate } from 'react-router-dom';
import SidebarTabs, { SIDEBAR_TABS, type SidebarTab } from '@renderer/components/layout/Sider/SidebarTabs';
import { useDrawerSwipe } from '@renderer/hooks/mobile/useDrawerSwipe';
import { hermesTabMark, useHermesActivity } from '@renderer/pages/hermes/hooks/useHermes';
import { useIntegrations } from '@renderer/hooks/integrations/useIntegrations';
import { visibleSidebarTabs } from '@renderer/hooks/integrations/visibleSidebarTabs';
import HermesSider from '../HermesSider';
import styles from './HermesMobile.module.css';

type MobileDrawerProps = {
  open: boolean;
  onOpen: () => void;
  onClose: () => void;
};

/**
 * The Hermes phone drawer, ChatGPT's left drawer: Uriel's app tabs (so you can
 * leave Hermes), the current agent, "New thread", search, and the agent's threads
 * by date. Slides over a scrim; tap the scrim, swipe left, or pick something to
 * close it; swipe right from the left edge to open it (the app shell's own
 * drawer gesture, `useDrawerSwipe`).
 */
const MobileDrawer: React.FC<MobileDrawerProps> = ({ open, onOpen, onClose }) => {
  const { t } = useTranslation();
  const navigate = useNavigate();
  const { data: activity } = useHermesActivity();
  const tabMark = hermesTabMark(activity);
  const { settings } = useIntegrations();
  const panelRef = useRef<HTMLDivElement>(null);

  useDrawerSwipe({ enabled: true, open, onOpen, onClose });

  useEffect(() => {
    if (!open) return undefined;
    const onKey = (event: KeyboardEvent) => {
      if (event.key === 'Escape') onClose();
    };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  }, [open, onClose]);

  const selectTab = (tab: SidebarTab) => {
    onClose();
    // The active Hermes tab is a useful Home affordance from a deep thread route.
    if (tab === 'hermes') {
      void navigate('/hermes');
      return;
    }
    void navigate(SIDEBAR_TABS[tab].root ?? '/guid');
  };

  return (
    <>
      <div
        className={styles.drawerScrim}
        data-open={open ? '' : undefined}
        onClick={onClose}
        aria-hidden
        data-testid='hermes-drawer-scrim'
      />
      <nav
        ref={panelRef}
        className={styles.drawer}
        data-open={open ? '' : undefined}
        aria-label={t('hermes.title')}
        aria-hidden={!open}
        inert={!open || undefined}
        data-testid='hermes-drawer'
      >
        <div className={styles.drawerTabs}>
          <SidebarTabs
            active='hermes'
            tabs={visibleSidebarTabs(settings)}
            marks={{ hermes: tabMark }}
            onSelect={selectTab}
            size='touch'
          />
        </div>
        <div className={styles.drawerBody}>
          <HermesSider variant='phone' onSessionClick={onClose} />
        </div>
      </nav>
    </>
  );
};

export default MobileDrawer;
