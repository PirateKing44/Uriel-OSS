import { describe, expect, it } from 'vitest';
import {
  isPushLive,
  parseControlChanged,
  parseRosterChanged,
  parseTranscriptChanged,
  pollInterval,
  transcriptNeedsRefetch,
  withControl,
} from '@renderer/pages/grokbot/logic/events';
import type { GrokBotControl, GrokBotStatus } from '@renderer/pages/grokbot/logic/types';

const control: GrokBotControl = { appRunning: true, controllable: false, windowPresent: false, remedy: 'open_window' };
const status: GrokBotStatus = {
  storePresent: true,
  storeDir: '/x',
  control: { appRunning: true, controllable: true, windowPresent: true },
  checkedAtMs: 1,
  pushEvents: true,
};

describe('grokbot push parsing', () => {
  it('reads the roster out of roster_changed and rejects other shapes', () => {
    const roster = { sections: [], agents: [], unreadTotal: 0, fingerprint: 'a@1', live: true };
    expect(parseRosterChanged({ roster })).toBe(roster);
    expect(parseRosterChanged({ roster: { agents: [] } })).toBeNull();
    expect(parseRosterChanged(null)).toBeNull();
  });

  it('reads agentId and fingerprint from transcript_changed', () => {
    expect(parseTranscriptChanged({ agentId: 'a', fingerprint: 'f', extra: 1 })).toEqual({
      agentId: 'a',
      fingerprint: 'f',
    });
    expect(parseTranscriptChanged({ agentId: 'a' })).toBeNull();
  });

  it('reads control from control_changed', () => {
    expect(parseControlChanged({ control })).toBe(control);
    expect(parseControlChanged({ control: { appRunning: 'yes' } })).toBeNull();
  });
});

describe('grokbot push-or-poll rules', () => {
  it('is live only with the socket open and pushEvents exactly true', () => {
    expect(isPushLive(true, status)).toBe(true);
    expect(isPushLive(false, status)).toBe(false);
    expect(isPushLive(true, { pushEvents: false })).toBe(false);
    expect(isPushLive(true, {})).toBe(false);
    expect(isPushLive(true, undefined)).toBe(false);
  });

  it('stops the timer only while live', () => {
    expect(pollInterval(true, 2500)).toBe(0);
    expect(pollInterval(false, 2500)).toBe(2500);
  });

  it('refetches a transcript only when the fingerprint differs', () => {
    expect(transcriptNeedsRefetch({ fingerprint: 'a' }, 'a')).toBe(false);
    expect(transcriptNeedsRefetch({ fingerprint: 'a' }, 'b')).toBe(true);
    expect(transcriptNeedsRefetch(undefined, 'a')).toBe(true);
  });

  it('folds pushed control into the cached status, and ignores it without one', () => {
    expect(withControl(status, control)?.control).toBe(control);
    expect(withControl(status, control)?.storeDir).toBe('/x');
    expect(withControl(undefined, control)).toBeUndefined();
  });
});
