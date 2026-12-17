/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import React, { useEffect, useRef, useState } from 'react';
import { createPortal } from 'react-dom';
import styles from './HermesMobile.module.css';

/** Drag distance (or a quick flick) that dismisses a sheet. */
const DISMISS_PX = 90;
const FLICK_PX_PER_MS = 0.6;
const EXIT_MS = 240;

type HermesSheetProps = {
  open: boolean;
  onClose: () => void;
  /** Heading; also the dialog's accessible name. */
  title?: React.ReactNode;
  label?: string;
  children: React.ReactNode;
  testId?: string;
};

/**
 * A phone bottom sheet in the iOS manner: slides up over a scrim, closes on a tap
 * outside, Escape, or a downward swipe from its handle (or anywhere while its
 * list is scrolled to the top). Sits above the safe area. Animations stop under
 * `prefers-reduced-motion`.
 */
const HermesSheet: React.FC<HermesSheetProps> = ({ open, onClose, title, label, children, testId }) => {
  const [mounted, setMounted] = useState(open);
  const [visible, setVisible] = useState(false);
  const [drag, setDrag] = useState(0);
  const sheetRef = useRef<HTMLDivElement>(null);
  const bodyRef = useRef<HTMLDivElement>(null);
  const gesture = useRef<{ y: number; t: number; active: boolean } | null>(null);
  const onCloseRef = useRef(onClose);
  onCloseRef.current = onClose;

  useEffect(() => {
    if (open) {
      setMounted(true);
      setDrag(0);
      const raf = requestAnimationFrame(() => requestAnimationFrame(() => setVisible(true)));
      return () => cancelAnimationFrame(raf);
    }
    setVisible(false);
    const timer = setTimeout(() => setMounted(false), EXIT_MS);
    return () => clearTimeout(timer);
  }, [open]);

  useEffect(() => {
    if (!open) return undefined;
    const onKey = (event: KeyboardEvent) => {
      if (event.key === 'Escape') onCloseRef.current();
    };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  }, [open]);

  if (!mounted || typeof document === 'undefined') return null;

  const onTouchStart = (event: React.TouchEvent) => {
    if (event.touches.length !== 1) return;
    const fromHandle = (event.target as HTMLElement).closest('[data-sheet-grip]') !== null;
    const atTop = (bodyRef.current?.scrollTop ?? 0) <= 0;
    gesture.current = { y: event.touches[0].clientY, t: Date.now(), active: fromHandle || atTop };
  };
  const onTouchMove = (event: React.TouchEvent) => {
    const g = gesture.current;
    if (!g?.active) return;
    const dy = event.touches[0].clientY - g.y;
    setDrag(Math.max(0, dy));
  };
  const onTouchEnd = () => {
    const g = gesture.current;
    gesture.current = null;
    if (!g?.active) return;
    const elapsed = Math.max(1, Date.now() - g.t);
    if (drag > DISMISS_PX || (drag > 24 && drag / elapsed > FLICK_PX_PER_MS)) onCloseRef.current();
    else setDrag(0);
  };

  return createPortal(
    <>
      <div className={styles.sheetScrim} data-visible={visible ? '' : undefined} onClick={onClose} aria-hidden />
      <div
        ref={sheetRef}
        className={styles.sheet}
        data-hermes-ui=''
        data-visible={visible ? '' : undefined}
        data-dragging={drag > 0 ? '' : undefined}
        style={drag > 0 ? { transform: `translateY(${drag}px)` } : undefined}
        role='dialog'
        aria-modal='true'
        aria-label={label ?? (typeof title === 'string' ? title : undefined)}
        data-testid={testId}
        onTouchStart={onTouchStart}
        onTouchMove={onTouchMove}
        onTouchEnd={onTouchEnd}
        onTouchCancel={onTouchEnd}
      >
        <div className={styles.sheetGrip} data-sheet-grip=''>
          <span className={styles.sheetHandle} />
          {title && <div className={styles.sheetTitle}>{title}</div>}
        </div>
        <div ref={bodyRef} className={styles.sheetBody}>
          {children}
        </div>
      </div>
    </>,
    document.body
  );
};

type SheetRowProps = {
  icon?: React.ReactNode;
  label: React.ReactNode;
  description?: React.ReactNode;
  trailing?: React.ReactNode;
  selected?: boolean;
  disabled?: boolean;
  danger?: boolean;
  testId?: string;
  onClick?: () => void;
};

/** One 52px row in a sheet: icon, label (and a hint), trailing content. */
export const SheetRow: React.FC<SheetRowProps> = ({
  icon,
  label,
  description,
  trailing,
  selected,
  disabled,
  danger,
  testId,
  onClick,
}) => (
  <div
    className={styles.sheetRow}
    role='button'
    tabIndex={disabled ? -1 : 0}
    aria-disabled={disabled || undefined}
    aria-current={selected || undefined}
    data-danger={danger ? '' : undefined}
    data-testid={testId}
    onClick={() => {
      if (!disabled) onClick?.();
    }}
    onKeyDown={(event) => {
      if (!disabled && (event.key === 'Enter' || event.key === ' ')) {
        event.preventDefault();
        onClick?.();
      }
    }}
  >
    {icon && <span className={styles.sheetRowIcon}>{icon}</span>}
    <span className={styles.sheetRowText}>
      <span className={styles.sheetRowLabel}>{label}</span>
      {description && <span className={styles.sheetRowHint}>{description}</span>}
    </span>
    {trailing && <span className={styles.sheetRowTrailing}>{trailing}</span>}
  </div>
);

export default HermesSheet;
