/**
 * @license
 * Copyright 2026 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

// Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
// fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159:
// packages/client/ui-subagent/src/client/SubagentHeaderLineage.tsx
// (CatalogDropdown "count" variant: hover opens after 150 ms, leaving closes
// after 120 ms with grace to cross into the portaled menu, a click pins it,
// outside pointer or Escape dismisses; CatalogRows row layout).
// Not ported: the nested child-session tree, "open child" and sidebar actions.
// Claude Code's helpers are inline steps of the same chat, not sessions.

import { Button, Tag, Tooltip } from '@arco-design/web-react';
import { Peoples } from '@icon-park/react';
import React, { useCallback, useEffect, useRef, useState } from 'react';
import { createPortal } from 'react-dom';
import { useTranslation } from 'react-i18next';
import {
  formatDuration,
  formatTokens,
  helperDurationMs,
  type HelperAgent,
  type HelperAgentStatus,
} from './helperAgents';
import { useHelperAgents } from './helperAgentsStore';

export const HOVER_OPEN_DELAY_MS = 150;
export const HOVER_CLOSE_DELAY_MS = 120;
const MENU_WIDTH = 360;

const STATUS_COLOR: Record<HelperAgentStatus, string> = {
  running: 'arcoblue',
  completed: 'green',
  failed: 'red',
  stopped: 'gray',
};

const STATUS_LABEL_KEYS = {
  running: 'conversation.helperAgents.status.running',
  completed: 'conversation.helperAgents.status.completed',
  failed: 'conversation.helperAgents.status.failed',
  stopped: 'conversation.helperAgents.status.stopped',
} as const;

const HelperRow: React.FC<{ agent: HelperAgent; now: number }> = ({ agent, now }) => {
  const { t } = useTranslation();
  const durationMs = helperDurationMs(agent, now);
  const metrics = [
    agent.tokens === null ? null : t('conversation.helperAgents.tokens', { value: formatTokens(agent.tokens) }),
    durationMs === null ? null : formatDuration(durationMs),
  ].filter(Boolean);
  const subtitle = agent.activity ?? agent.subagentType;
  return (
    <div className='flex flex-col gap-2px rounded-8px px-10px py-8px hover:bg-fill-2' data-testid='helper-agent-row'>
      <div className='flex items-center gap-8px'>
        <Tag size='small' color={STATUS_COLOR[agent.status]}>
          {t(STATUS_LABEL_KEYS[agent.status])}
        </Tag>
        <span className='min-w-0 flex-1 truncate text-14px font-500 text-t-primary'>
          {agent.task || t('conversation.helperAgents.untitled')}
        </span>
        {metrics.length > 0 ? (
          <span className='shrink-0 whitespace-nowrap text-12px text-t-secondary'>{metrics.join(' · ')}</span>
        ) : null}
      </div>
      {subtitle ? <span className='truncate pl-2px text-12px text-t-tertiary'>{subtitle}</span> : null}
    </div>
  );
};

/**
 * Header control for the current turn's helper agents: a people icon with the
 * count. Hover (after 150 ms) opens the list, a click pins it open.
 */
const HelperAgentsMenu: React.FC<{ conversationId: string }> = ({ conversationId }) => {
  const { t } = useTranslation();
  const agents = useHelperAgents(conversationId);
  const [open, setOpen] = useState(false);
  const [now, setNow] = useState(() => Date.now());
  const [anchor, setAnchor] = useState<{ top: number; left: number } | null>(null);
  const triggerRef = useRef<HTMLDivElement>(null);
  const menuRef = useRef<HTMLDivElement>(null);
  const openTimer = useRef<ReturnType<typeof setTimeout> | undefined>(undefined);
  const closeTimer = useRef<ReturnType<typeof setTimeout> | undefined>(undefined);
  // A click-opened (pinned) menu ignores hover-out; only explicit dismissal closes it.
  const pinned = useRef(false);

  const cancelOpen = useCallback(() => {
    clearTimeout(openTimer.current);
    openTimer.current = undefined;
  }, []);
  const cancelClose = useCallback(() => {
    clearTimeout(closeTimer.current);
    closeTimer.current = undefined;
  }, []);

  const changeOpen = useCallback(
    (next: boolean) => {
      cancelOpen();
      cancelClose();
      if (next) {
        const rect = triggerRef.current?.getBoundingClientRect();
        if (rect) {
          setAnchor({
            top: rect.bottom + 6,
            left: Math.max(16, Math.min(rect.left, window.innerWidth - MENU_WIDTH - 16)),
          });
        }
        setNow(Date.now());
      } else {
        pinned.current = false;
      }
      setOpen(next);
    },
    [cancelClose, cancelOpen]
  );

  const scheduleHoverOpen = () => {
    cancelOpen();
    cancelClose();
    if (open) return;
    openTimer.current = setTimeout(() => {
      openTimer.current = undefined;
      changeOpen(true);
    }, HOVER_OPEN_DELAY_MS);
  };

  const scheduleHoverClose = () => {
    cancelOpen();
    cancelClose();
    if (pinned.current) return;
    closeTimer.current = setTimeout(() => {
      closeTimer.current = undefined;
      changeOpen(false);
    }, HOVER_CLOSE_DELAY_MS);
  };

  const running = agents.some((agent) => agent.status === 'running');
  useEffect(() => {
    if (!open || !running) return;
    const timer = setInterval(() => setNow(Date.now()), 1_000);
    return () => clearInterval(timer);
  }, [open, running]);

  useEffect(() => {
    if (!open) return;
    const closeOutside = (event: PointerEvent) => {
      const target = event.target;
      if (target instanceof Node && !triggerRef.current?.contains(target) && !menuRef.current?.contains(target)) {
        changeOpen(false);
      }
    };
    const dismiss = (event: KeyboardEvent) => {
      if (event.key === 'Escape') changeOpen(false);
    };
    document.addEventListener('pointerdown', closeOutside);
    document.addEventListener('keydown', dismiss);
    return () => {
      document.removeEventListener('pointerdown', closeOutside);
      document.removeEventListener('keydown', dismiss);
    };
  }, [open, changeOpen]);

  useEffect(
    () => () => {
      clearTimeout(openTimer.current);
      clearTimeout(closeTimer.current);
    },
    []
  );

  // The turn moved on and no helper is left: drop a menu that would be empty.
  useEffect(() => {
    if (agents.length === 0 && open) changeOpen(false);
  }, [agents.length, open, changeOpen]);

  if (agents.length === 0) return null;

  const runningCount = agents.filter((agent) => agent.status === 'running').length;
  const label = t('conversation.helperAgents.count', { count: agents.length });

  return (
    <div ref={triggerRef} className='relative inline-flex shrink-0 items-center' onPointerLeave={scheduleHoverClose}>
      <Tooltip content={label} disabled={open} mini>
        <Button
          type='text'
          size='small'
          aria-label={label}
          aria-haspopup='dialog'
          aria-expanded={open}
          data-testid='helper-agents-trigger'
          icon={<Peoples theme='outline' size={16} className={runningCount > 0 ? 'text-primary' : undefined} />}
          onPointerEnter={(event) => {
            if (event.pointerType !== 'touch') scheduleHoverOpen();
          }}
          onClick={() => {
            cancelOpen();
            cancelClose();
            if (open && pinned.current) {
              changeOpen(false);
              return;
            }
            pinned.current = true;
            if (!open) changeOpen(true);
          }}
        >
          <span className='text-12px tabular-nums'>{agents.length}</span>
        </Button>
      </Tooltip>
      {open && anchor
        ? createPortal(
            <div
              ref={menuRef}
              role='dialog'
              aria-label={t('conversation.helperAgents.listLabel')}
              data-testid='helper-agents-menu'
              className='fixed flex max-h-[min(24rem,60vh)] flex-col gap-2px overflow-y-auto rounded-12px border border-solid border-border-2 bg-bg-1 p-6px shadow-lg'
              style={{ top: anchor.top, left: anchor.left, width: MENU_WIDTH, zIndex: 1000 }}
              onPointerEnter={(event) => {
                if (event.pointerType !== 'touch') cancelClose();
              }}
              onPointerLeave={scheduleHoverClose}
            >
              {agents.map((agent) => (
                <HelperRow key={agent.id} agent={agent} now={now} />
              ))}
            </div>,
            document.body
          )
        : null}
    </div>
  );
};

export default HelperAgentsMenu;
