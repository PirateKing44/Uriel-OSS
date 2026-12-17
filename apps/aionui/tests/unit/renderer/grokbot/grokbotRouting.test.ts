import { execFileSync } from 'node:child_process';
import path from 'node:path';
import { describe, expect, it } from 'vitest';

const rendererRoot = path.resolve(__dirname, '../../../../packages/desktop/src');

/** Files under `src` that mention one of the three Grok push event names. */
function filesNaming(pattern: string): string[] {
  try {
    return execFileSync('grep', ['-rlE', pattern, rendererRoot, '--include=*.ts', '--include=*.tsx'], {
      encoding: 'utf8',
    })
      .split('\n')
      .filter(Boolean)
      .map((file) => path.relative(rendererRoot, file));
  } catch {
    return [];
  }
}

describe('grokbot event routing', () => {
  it('names the grokbot push events only in the grokbot page module', () => {
    expect(filesNaming("'grokbot\\.[a-z]+_changed'")).toEqual(['renderer/pages/grokbot/api.ts']);
  });

  it('is subscribed to only by the grokbot hooks, never by the sidebar, Projects or Hermes code', () => {
    expect(filesNaming('grokbotEvents').toSorted()).toEqual([
      'renderer/pages/grokbot/api.ts',
      'renderer/pages/grokbot/logic/useGrokBot.ts',
    ]);
  });
});
