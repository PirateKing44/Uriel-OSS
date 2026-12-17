import { describe, expect, it } from 'vitest';
import {
  defaultProfile,
  hermesNewThreadPath,
  hermesThreadPath,
  parseHermesPath,
  phoneLandingPath,
} from '@renderer/pages/hermes/logic/routes';
import type { HermesAgent } from '@renderer/pages/hermes/logic/types';

const agent = (profile: string, up: boolean): HermesAgent => ({
  profile,
  state: up ? 'ready' : 'absent',
  attachable: up,
  connected: up,
  updateFenced: false,
  codeSkew: false,
  canStart: !up,
});
const agents = [agent('sleepy', false), agent('robin', true), agent('boundary', true)];

describe('Hermes phone routes', () => {
  it('has a new-thread route per agent that parses back', () => {
    expect(hermesNewThreadPath('north star')).toBe('/hermes/north%20star');
    expect(parseHermesPath('/hermes/north%20star')).toEqual({ profile: 'north star', sessionId: undefined });
    expect(parseHermesPath(hermesThreadPath('robin', 's/1'))).toEqual({ profile: 'robin', sessionId: 's/1' });
  });

  it('lands on the last thread of the last agent', () => {
    expect(phoneLandingPath(agents, 'robin', { profile: 'robin', sessionId: 's9' })).toBe('/hermes/robin/s9');
  });

  it('opens a new thread with the last agent when its last thread belongs to another agent', () => {
    expect(phoneLandingPath(agents, 'boundary', { profile: 'robin', sessionId: 's9' })).toBe('/hermes/boundary');
  });

  it('trusts the remembered thread before the agent list arrives, and drops agents that are gone', () => {
    expect(phoneLandingPath(undefined, 'robin', { profile: 'robin', sessionId: 's9' })).toBe('/hermes/robin/s9');
    expect(phoneLandingPath(undefined, undefined, undefined)).toBeUndefined();
    expect(phoneLandingPath(agents, 'gone', { profile: 'gone', sessionId: 's1' })).toBe('/hermes/robin');
  });

  it('falls back to the first agent that is up, then to none', () => {
    expect(phoneLandingPath(agents, undefined, undefined)).toBe('/hermes/robin');
    expect(phoneLandingPath([], undefined, undefined)).toBeUndefined();
    expect(defaultProfile(agents, 'boundary')).toBe('boundary');
  });
});
