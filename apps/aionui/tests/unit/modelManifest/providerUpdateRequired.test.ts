import { describe, expect, it } from 'vitest';
import {
  manifestDriverForBackend,
  summarizeUpdateRequired,
  type UpdateRequiredModel,
} from '@renderer/utils/model/providerUpdateRequired';

const model = (slug: string, name: string, minVersion: string): UpdateRequiredModel => ({
  slug,
  name,
  minVersion,
  badgeNew: false,
});

describe('summarizeUpdateRequired', () => {
  const models = [model('a', 'Alpha', '0.153.0'), model('b', 'Beta', '0.155.0'), model('c', 'Gamma', '0.99.0')];

  it('picks the highest required version and lists every name', () => {
    expect(summarizeUpdateRequired('codex', models)).toEqual({
      driver: 'codex',
      version: 'v0.155.0',
      names: 'Alpha, Beta, and Gamma',
    });
  });

  it('formats one and two names without commas', () => {
    expect(summarizeUpdateRequired('codex', models.slice(0, 1))?.names).toBe('Alpha');
    expect(summarizeUpdateRequired('codex', models.slice(0, 2))?.names).toBe('Alpha and Beta');
  });

  it('filters by the search query on name or slug and returns null when nothing matches', () => {
    expect(summarizeUpdateRequired('codex', models, 'bet')).toMatchObject({ names: 'Beta', version: 'v0.155.0' });
    expect(summarizeUpdateRequired('codex', models, 'C')?.names).toBe('Gamma');
    expect(summarizeUpdateRequired('codex', models, 'zzz')).toBeNull();
    expect(summarizeUpdateRequired('codex', [])).toBeNull();
  });

  it('does not double a v prefix', () => {
    expect(summarizeUpdateRequired('claudeAgent', [model('a', 'A', 'v2.1.0')])?.version).toBe('v2.1.0');
  });
});

describe('manifestDriverForBackend', () => {
  it('maps the two covered agents and nothing else', () => {
    expect(manifestDriverForBackend('claude')).toBe('claudeAgent');
    expect(manifestDriverForBackend('codex')).toBe('codex');
    expect(manifestDriverForBackend('gemini')).toBeUndefined();
    expect(manifestDriverForBackend(undefined)).toBeUndefined();
  });
});
