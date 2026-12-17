/**
 * @license
 * Copyright 2026 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { describe, expect, it } from 'vitest';
import { placeVisibleSiderOrder } from '@/renderer/components/layout/Sider/siderOrder';
import {
  findUnplacedProjects,
  orderProjects,
  placeVisibleOrder,
} from '@/renderer/pages/conversation/GroupedHistory/utils/projectOrder';

type Project = { key: string; createdAt: number };
const project = (key: string, createdAt: number): Project => ({ key, createdAt });
const keys = (projects: Project[]) => projects.map((entry) => entry.key);

describe('project order', () => {
  it('keeps the saved order regardless of input (activity) order', () => {
    const items = [project('/c', 3), project('/a', 1), project('/b', 2)];
    const ordered = orderProjects(
      items,
      ['/a', '/b', '/c'],
      (entry) => entry.key,
      (entry) => entry.createdAt
    );
    expect(keys(ordered)).toEqual(['/a', '/b', '/c']);
  });

  it('puts projects without a saved place on top, newest-created first', () => {
    const items = [project('/old', 1), project('/new', 9), project('/newer', 10), project('/saved', 5)];
    expect(findUnplacedProjects(items, ['/saved'])).toEqual(['/newer', '/new', '/old']);
    expect(
      keys(
        orderProjects(
          items,
          ['/saved'],
          (entry) => entry.key,
          (entry) => entry.createdAt
        )
      )
    ).toEqual(['/newer', '/new', '/old', '/saved']);
  });

  it('writes a drag result into the saved list without moving hidden entries', () => {
    // '/hidden' is saved (e.g. archived or pinned) but not shown in this list.
    expect(placeVisibleOrder(['/a', '/hidden', '/b', '/c'], ['/c', '/a', '/b'])).toEqual(['/c', '/hidden', '/a', '/b']);
  });

  it('adds shown projects missing from the saved list at the top', () => {
    expect(placeVisibleOrder(['/a', '/b'], ['/b', '/new', '/a'])).toEqual(['/b', '/new', '/a']);
  });
});

describe('sider order', () => {
  it('appends never-stored ids and keeps ids from other lists in place', () => {
    expect(placeVisibleSiderOrder(['x', 'other', 'y'], ['y', 'z', 'x'])).toEqual(['y', 'other', 'z', 'x']);
  });
});
