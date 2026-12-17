import { describe, expect, it } from 'vitest';
import {
  buildUrielSlashCommands,
  findPermissionMode,
  findPlanMode,
  parseUrielCommand,
  urielCommandNeedsArgument,
} from '@/common/chat/slash/urielCommands';

const none = new Set<string>();

describe('parseUrielCommand', () => {
  it('recognises /goal, /plan and /permission with their arguments', () => {
    expect(parseUrielCommand('/goal ship the thing', none)).toEqual({ name: 'goal', args: 'ship the thing' });
    expect(parseUrielCommand('  /goal  ', none)).toEqual({ name: 'goal', args: '' });
    expect(parseUrielCommand('/plan refactor the parser\nand test it', none)).toEqual({
      name: 'plan',
      args: 'refactor the parser\nand test it',
    });
    expect(parseUrielCommand('/Permission acceptEdits', none)).toEqual({ name: 'permission', args: 'acceptEdits' });
  });

  it('ignores ordinary text, other commands and look-alikes', () => {
    for (const input of ['hello', '/model opus', '/goalpost x', '/usr/bin/env', 'say /goal', '']) {
      expect(parseUrielCommand(input, none), input).toBeUndefined();
    }
  });

  it('leaves a name the agent also provides to the agent', () => {
    expect(parseUrielCommand('/plan do it', new Set(['plan']))).toBeUndefined();
    expect(parseUrielCommand('/goal x', new Set(['plan']))).toEqual({ name: 'goal', args: 'x' });
  });
});

describe('command metadata and mode matching', () => {
  it('offers insert-style commands so arguments can be typed', () => {
    const items = buildUrielSlashCommands({ goal: 'g', plan: 'p', permission: 'x' });
    expect(items.map((i) => `${i.source}:${i.name}:${i.selectionBehavior}`)).toEqual([
      'uriel:goal:insert',
      'uriel:plan:insert',
      'uriel:permission:insert',
    ]);
  });

  it('knows which commands need an argument', () => {
    expect(urielCommandNeedsArgument('goal')).toBe(false);
    expect(urielCommandNeedsArgument('plan')).toBe(true);
    expect(urielCommandNeedsArgument('permission')).toBe(true);
  });

  it('finds the plan mode by value or label and the permission mode by value or label', () => {
    const modes = [
      { value: 'default', label: 'Default' },
      { value: 'acceptEdits', label: 'Accept Edits' },
      { value: 'plan', label: 'Plan Mode' },
    ];
    expect(findPlanMode(modes)?.value).toBe('plan');
    expect(findPlanMode([{ value: 'x', label: 'Plan first' }])?.value).toBe('x');
    expect(findPlanMode([{ value: 'default' }])).toBeUndefined();
    expect(findPermissionMode(modes, 'ACCEPTEDITS')?.value).toBe('acceptEdits');
    expect(findPermissionMode(modes, 'accept edits')?.value).toBe('acceptEdits');
    expect(findPermissionMode(modes, 'bogus')).toBeUndefined();
    expect(findPermissionMode(modes, '  ')).toBeUndefined();
  });
});
