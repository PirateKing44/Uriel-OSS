/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { useCallback, useEffect, useLayoutEffect, useRef, useState } from 'react';
import { ScrollFollow, scrollMetrics } from '../logic/scrollFollow';

/** Distance from the floor that still counts as "at the bottom". */
const FOLLOW_THRESHOLD_PX = 48;

/**
 * Bottom-follow for the thread: stay pinned to the newest content while the reader
 * is at the bottom, let go the moment they scroll up, and offer a scroll-to-bottom
 * pill meanwhile. Content growth (streaming, images loading) is observed with a
 * ResizeObserver on the content, so the follow never jumps a frame late.
 */
export function useThreadScroll(resetKey: string) {
  const [follow] = useState(() => new ScrollFollow(true, FOLLOW_THRESHOLD_PX));
  const scrollerRef = useRef<HTMLDivElement | null>(null);
  const contentRef = useRef<HTMLDivElement | null>(null);
  const [atBottom, setAtBottom] = useState(true);

  const stickIfFollowing = useCallback(() => {
    const node = scrollerRef.current;
    if (!node || !follow.active) return;
    follow.toBottom(node, scrollMetrics(node), 'instant');
  }, [follow]);

  // A new thread opens at its newest message.
  useLayoutEffect(() => {
    follow.setFollowing(true);
    setAtBottom(true);
    const node = scrollerRef.current;
    if (node) follow.jump(node, scrollMetrics(node), Number.MAX_SAFE_INTEGER);
  }, [follow, resetKey]);

  useEffect(() => {
    const content = contentRef.current;
    const scroller = scrollerRef.current;
    if (!content || !scroller || typeof ResizeObserver === 'undefined') return undefined;
    const observer = new ResizeObserver(() => stickIfFollowing());
    observer.observe(content);
    observer.observe(scroller);
    return () => observer.disconnect();
  }, [stickIfFollowing]);

  const onScroll = useCallback(() => {
    const node = scrollerRef.current;
    if (!node) return;
    const metrics = scrollMetrics(node);
    follow.sample(metrics);
    setAtBottom(follow.nearBottom(metrics));
  }, [follow]);

  /** A wheel or touch gesture cancels a smooth follow in flight. */
  const onUserGesture = useCallback(() => {
    const node = scrollerRef.current;
    if (node) follow.interrupt(node, scrollMetrics(node));
  }, [follow]);

  const scrollToBottom = useCallback(() => {
    const node = scrollerRef.current;
    if (!node) return;
    follow.toBottom(node, scrollMetrics(node), 'smooth');
    setAtBottom(true);
  }, [follow]);

  /** Re-pin after the user sends: their own message should always be in view. */
  const pin = useCallback(() => {
    const node = scrollerRef.current;
    follow.setFollowing(true);
    if (node) follow.toBottom(node, scrollMetrics(node), 'instant');
    setAtBottom(true);
  }, [follow]);

  return { scrollerRef, contentRef, atBottom, onScroll, onUserGesture, scrollToBottom, pin, stickIfFollowing };
}
