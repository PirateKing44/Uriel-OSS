/**
 * @license
 * Copyright 2026 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

/**
 * Projects never placed in the saved order, newest-created first. These go
 * above the saved ones, so a brand-new project appears at the top once and
 * then stays where it is.
 */
export const findUnplacedProjects = (
  projects: Array<{ key: string; createdAt: number }>,
  savedOrder: string[]
): string[] => {
  const saved = new Set(savedOrder);
  return projects
    .filter((project) => !saved.has(project.key))
    .toSorted((left, right) => right.createdAt - left.createdAt)
    .map((project) => project.key);
};

/**
 * Static sidebar order: unplaced projects first (newest-created first), then
 * the saved order. Chat activity never moves a project.
 */
export const orderProjects = <T>(
  items: T[],
  savedOrder: string[],
  getKey: (item: T) => string,
  getCreatedAt: (item: T) => number
): T[] => {
  const unplaced = findUnplacedProjects(
    items.map((item) => ({ key: getKey(item), createdAt: getCreatedAt(item) })),
    savedOrder
  );
  const rank = new Map([...unplaced, ...savedOrder].map((key, index) => [key, index]));
  return items.toSorted(
    (left, right) =>
      (rank.get(getKey(left)) ?? Number.MAX_SAFE_INTEGER) - (rank.get(getKey(right)) ?? Number.MAX_SAFE_INTEGER)
  );
};

/**
 * Write a new order for the visible projects back into the full saved list.
 * Saved entries this client does not show (archived, other devices) keep their
 * slots; visible ones missing from the list are added at the top first.
 */
export const placeVisibleOrder = (savedOrder: string[], visibleOrder: string[]): string[] => {
  const saved = new Set(savedOrder);
  const visible = new Set(visibleOrder);
  const base = [...visibleOrder.filter((key) => !saved.has(key)), ...savedOrder];
  const queue = [...visibleOrder];
  return base.map((key) => (visible.has(key) ? (queue.shift() ?? key) : key));
};
