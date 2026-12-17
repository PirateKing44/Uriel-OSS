/**
 * @vitest-environment node
 */

import { describe, expect, it } from 'vitest';
import {
  baseName,
  breadcrumbSegments,
  expandHome,
  filterEntriesByPrefix,
  filterFromQuery,
  matchesFilters,
  moveCursor,
  samePath,
  splitPathQuery,
  toDisplayPath,
  toQueryText,
  trimTrailingSeparators,
} from '@/renderer/components/workspace/WebFsPicker/webFsPickerUtils';

const HOME = '/Users/sample';

describe('trimTrailingSeparators / samePath / baseName', () => {
  it.each([
    ['/data/app/', '/data/app'],
    ['/data/app///', '/data/app'],
    ['/', '/'],
    ['///', '/'],
    ['', ''],
  ])('trims %s to %s', (input, expected) => {
    expect(trimTrailingSeparators(input)).toBe(expected);
  });

  it('treats a trailing separator as the same folder', () => {
    expect(samePath('/data/app/', '/data/app')).toBe(true);
    expect(samePath('/data/app', '/data/apps')).toBe(false);
  });

  it.each([
    ['/data/app', 'app'],
    ['/data/app/', 'app'],
    ['/', '/'],
  ])('names %s as %s', (input, expected) => {
    expect(baseName(input)).toBe(expected);
  });
});

describe('home-relative display', () => {
  it('abbreviates home and folders under it with ~', () => {
    expect(toDisplayPath(HOME, HOME)).toBe('~');
    expect(toDisplayPath(`${HOME}/code/x`, HOME)).toBe('~/code/x');
  });

  it('leaves siblings that merely share a prefix with home untouched', () => {
    expect(toDisplayPath('/Users/sample-old/code', HOME)).toBe('/Users/sample-old/code');
    expect(toDisplayPath('/Volumes/data', HOME)).toBe('/Volumes/data');
  });

  it('does not abbreviate when home is unknown or the root', () => {
    expect(toDisplayPath('/etc', '')).toBe('/etc');
    expect(toDisplayPath('/etc', '/')).toBe('/etc');
  });

  it('expands ~ and ~/ but not ~user or plain paths', () => {
    expect(expandHome('~', HOME)).toBe(HOME);
    expect(expandHome('~/', HOME)).toBe(`${HOME}/`);
    expect(expandHome('~/code', HOME)).toBe(`${HOME}/code`);
    expect(expandHome('~bob/code', HOME)).toBe('~bob/code');
    expect(expandHome('/etc', HOME)).toBe('/etc');
  });

  it('renders the path box text with a trailing separator', () => {
    expect(toQueryText(`${HOME}/code`, HOME)).toBe('~/code/');
    expect(toQueryText(HOME, HOME)).toBe('~/');
    expect(toQueryText('/', HOME)).toBe('/');
  });
});

describe('typed-path filtering', () => {
  it('splits the folder part from the leaf being typed', () => {
    expect(splitPathQuery('~/Doc')).toEqual({ dir: '~/', leaf: 'Doc' });
    expect(splitPathQuery('/Users/')).toEqual({ dir: '/Users/', leaf: '' });
    expect(splitPathQuery('Doc')).toEqual({ dir: null, leaf: 'Doc' });
  });

  it('filters by the leaf only while the folder part names the current folder', () => {
    expect(filterFromQuery('~/code/pro', `${HOME}/code`, HOME)).toBe('pro');
    expect(filterFromQuery(`${HOME}/code/pro`, `${HOME}/code`, HOME)).toBe('pro');
    expect(filterFromQuery('/etc/pro', `${HOME}/code`, HOME)).toBe('');
    expect(filterFromQuery('pro', `${HOME}/code`, HOME)).toBe('pro');
    expect(filterFromQuery('~', `${HOME}/code`, HOME)).toBe('');
  });

  it('matches names by prefix, case-insensitively, keeping order', () => {
    const entries = [{ name: 'Documents' }, { name: 'docs' }, { name: 'Desktop' }, { name: 'my-docs' }];
    expect(filterEntriesByPrefix(entries, 'DOC').map((e) => e.name)).toEqual(['Documents', 'docs']);
    expect(filterEntriesByPrefix(entries, '')).toBe(entries);
  });
});

describe('breadcrumbSegments', () => {
  it('starts at ~ for folders under home', () => {
    expect(breadcrumbSegments(`${HOME}/code/uriel`, HOME)).toEqual([
      { label: '~', path: HOME },
      { label: 'code', path: `${HOME}/code` },
      { label: 'uriel', path: `${HOME}/code/uriel` },
    ]);
  });

  it('starts at the filesystem root elsewhere', () => {
    expect(breadcrumbSegments('/Volumes/External SSD', HOME)).toEqual([
      { label: '/', path: '/' },
      { label: 'Volumes', path: '/Volumes' },
      { label: 'External SSD', path: '/Volumes/External SSD' },
    ]);
    expect(breadcrumbSegments('/', HOME)).toEqual([{ label: '/', path: '/' }]);
  });
});

describe('moveCursor', () => {
  const paths = ['/a', '/b', '/c'];

  it('enters from the top going down and from the bottom going up', () => {
    expect(moveCursor(paths, null, 1)).toBe('/a');
    expect(moveCursor(paths, null, -1)).toBe('/c');
  });

  it('moves and clamps at both ends', () => {
    expect(moveCursor(paths, '/a', 1)).toBe('/b');
    expect(moveCursor(paths, '/c', 1)).toBe('/c');
    expect(moveCursor(paths, '/a', -1)).toBe('/a');
  });

  it('returns null for an empty list and restarts when the cursor vanished', () => {
    expect(moveCursor([], '/a', 1)).toBeNull();
    expect(moveCursor(paths, '/gone', 1)).toBe('/a');
  });
});

describe('matchesFilters', () => {
  it('accepts everything when no filter is supplied', () => {
    expect(matchesFilters('anything.bin', undefined)).toBe(true);
    expect(matchesFilters('anything.bin', [])).toBe(true);
  });

  it('matches on extension case-insensitively', () => {
    const filters = [{ name: 'Images', extensions: ['png', 'jpg'] }];
    expect(matchesFilters('logo.png', filters)).toBe(true);
    expect(matchesFilters('LOGO.PNG', filters)).toBe(true);
    expect(matchesFilters('notes.md', filters)).toBe(false);
  });

  it('treats a wildcard filter as "show everything"', () => {
    expect(matchesFilters('notes.md', [{ name: 'All', extensions: ['*'] }])).toBe(true);
  });

  it('does not hide every candidate when a filter carries no usable extension', () => {
    expect(matchesFilters('notes.md', [{ name: 'Broken', extensions: [] }])).toBe(true);
  });

  it('combines extensions across multiple filter groups', () => {
    const filters = [
      { name: 'Archives', extensions: ['zip'] },
      { name: 'Docs', extensions: ['md'] },
    ];
    expect(matchesFilters('skill.zip', filters)).toBe(true);
    expect(matchesFilters('readme.md', filters)).toBe(true);
    expect(matchesFilters('image.png', filters)).toBe(false);
  });

  it('requires a dot separator so suffix lookalikes do not match', () => {
    expect(matchesFilters('notzip', [{ name: 'Archives', extensions: ['zip'] }])).toBe(false);
  });
});
