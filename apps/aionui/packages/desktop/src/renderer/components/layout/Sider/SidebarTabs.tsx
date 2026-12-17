/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import React from 'react';
import { useTranslation } from 'react-i18next';
import classNames from 'classnames';

export type SidebarTab = 'projects' | 'grokbots' | 'hermes';

type SidebarTabConfig = {
  labelKey: string;
  /** Route the tab opens, and the prefix that marks it active. `undefined`: the Projects fallback. */
  root?: string;
};

/** Order here is the order on screen. */
export const SIDEBAR_TABS: Record<SidebarTab, SidebarTabConfig> = {
  projects: { labelKey: 'grokbot.tabs.projects' },
  grokbots: { labelKey: 'grokbot.tabs.bots', root: '/grok-bots' },
  hermes: { labelKey: 'hermes.tabs.hermes', root: '/hermes' },
};

const TAB_ORDER = Object.keys(SIDEBAR_TABS) as SidebarTab[];

/** Which tab a pathname belongs to; anything outside the sibling apps is Projects. */
export function resolveSidebarTab(pathname: string): SidebarTab {
  for (const tab of TAB_ORDER) {
    const root = SIDEBAR_TABS[tab].root;
    if (root && (pathname === root || pathname.startsWith(`${root}/`))) return tab;
  }
  return 'projects';
}

interface SidebarTabsProps {
  active: SidebarTab;
  onSelect: (tab: SidebarTab) => void;
  /** Tabs to show; defaults to all. Hermes is hidden when the host has it off. */
  tabs?: SidebarTab[];
  /** `touch`: 40px segments for phone drawers (the Hermes phone drawer). */
  size?: 'default' | 'touch';
  /** A dot after a tab's label: `waiting` (something needs the user) or `done` (a job finished unseen). */
  marks?: Partial<Record<SidebarTab, 'waiting' | 'done' | undefined>>;
}

/**
 * Segmented switch at the head of the sidebar.
 *
 * Grok Bots and Hermes are mirrors of different apps, so each gets its own tab rather
 * than being folded into the project list; the switch is deliberately plain because no
 * side is "more real" than the others.
 */
const SidebarTabs: React.FC<SidebarTabsProps> = ({ active, onSelect, tabs = TAB_ORDER, size = 'default', marks }) => {
  const { t } = useTranslation();

  return (
    <div
      role='tablist'
      className={classNames(
        'shrink-0 mx-8px flex gap-2px p-2px bg-fill-2',
        size === 'touch' ? 'rounded-12px' : 'rounded-8px'
      )}
    >
      {tabs.map((tab) => (
        <button
          key={tab}
          role='tab'
          type='button'
          aria-selected={active === tab}
          className={classNames(
            'flex-1 min-w-0 cursor-pointer transition-colors truncate border-none',
            size === 'touch' ? 'h-40px rounded-10px text-14px' : 'h-24px rounded-6px text-12px',
            active === tab
              ? 'bg-[var(--color-bg-1)] text-t-primary font-[500] shadow-sm'
              : 'bg-transparent text-t-secondary hover:text-t-primary'
          )}
          onClick={() => onSelect(tab)}
        >
          {t(SIDEBAR_TABS[tab].labelKey)}
          {marks?.[tab] && (
            <span
              role='img'
              aria-label={t(`hermes.tabs.mark.${marks[tab]}`)}
              title={t(`hermes.tabs.mark.${marks[tab]}`)}
              data-testid={`sidebar-tab-mark-${tab}`}
              data-mark={marks[tab]}
              className={classNames(
                'inline-block align-middle ms-4px mb-2px w-6px h-6px rounded-full',
                marks[tab] === 'waiting' ? 'bg-warning' : 'bg-primary-6'
              )}
            />
          )}
        </button>
      ))}
    </div>
  );
};

export default SidebarTabs;
