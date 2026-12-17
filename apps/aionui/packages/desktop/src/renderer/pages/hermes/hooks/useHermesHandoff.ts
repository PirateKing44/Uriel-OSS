/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { useCallback, useEffect, useRef, useState } from 'react';
import { hermesApi } from '../api';
import { hermesErrorInfo, type HermesErrorInfo } from '../logic/format';
import type { HermesHandoffState } from '../logic/types';

/** A handoff replays the whole session through a real agent turn in a new Telegram topic: minutes on long threads. */
const POLL_MS = 2000;
const POLL_BUDGET_MS = 15 * 60_000;
const SLOW_AFTER_MS = 10_000;

const inFlight = (state: string) => state === 'pending' || state === 'running';

/** "Continue in Telegram": request the handoff, then poll its state every 2 s for up to 15 minutes. */
export function useHermesHandoff(profile: string, sessionId: string) {
  const [handoff, setHandoff] = useState<HermesHandoffState | null>(null);
  const [error, setError] = useState<HermesErrorInfo | null>(null);
  const [timedOut, setTimedOut] = useState(false);
  const [slow, setSlow] = useState(false);
  const timerRef = useRef<ReturnType<typeof setTimeout> | null>(null);
  const generationRef = useRef(0);

  const stop = useCallback(() => {
    generationRef.current += 1;
    if (timerRef.current) clearTimeout(timerRef.current);
    timerRef.current = null;
  }, []);

  const poll = useCallback(
    (startedAt: number) => {
      const generation = generationRef.current;
      const tick = async () => {
        if (generationRef.current !== generation) return;
        try {
          const state = await hermesApi.handoffState.invoke({ profile, sessionId });
          if (generationRef.current !== generation) return;
          setHandoff(state);
          if (!inFlight(state.state)) {
            setSlow(false);
            return;
          }
          if (Date.now() - startedAt >= SLOW_AFTER_MS) setSlow(true);
        } catch (err) {
          if (generationRef.current !== generation) return;
          setError(hermesErrorInfo(err));
          return;
        }
        if (Date.now() - startedAt >= POLL_BUDGET_MS) {
          setTimedOut(true);
          return;
        }
        timerRef.current = setTimeout(() => void tick(), POLL_MS);
      };
      timerRef.current = setTimeout(() => void tick(), POLL_MS);
    },
    [profile, sessionId]
  );

  // Reset (and resume, if one is already running) when the thread changes.
  useEffect(() => {
    stop();
    setHandoff(null);
    setError(null);
    setTimedOut(false);
    setSlow(false);
    const generation = generationRef.current;
    void hermesApi.handoffState
      .invoke({ profile, sessionId })
      .then((state) => {
        if (generationRef.current !== generation) return;
        setHandoff(state);
        if (inFlight(state.state)) poll(Date.now());
      })
      .catch((): void => undefined);
    return stop;
  }, [profile, sessionId, stop, poll]);

  const request = useCallback(async () => {
    stop();
    setError(null);
    setTimedOut(false);
    setSlow(false);
    try {
      const state = await hermesApi.requestHandoff.invoke({ profile, sessionId, platform: 'telegram' });
      setHandoff(state);
      if (inFlight(state.state)) poll(Date.now());
    } catch (err) {
      setError(hermesErrorInfo(err));
    }
  }, [profile, sessionId, stop, poll]);

  return { handoff, error, timedOut, slow, request, active: Boolean(handoff && inFlight(handoff.state)) };
}
