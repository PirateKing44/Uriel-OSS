/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 *
 * Adapted from DeepSeek Harness (https://github.com/deepseek-ai/deepseek-harness)
 * at commit fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159.
 * Upstream: packages/client/ui-user-questions/src/client/PlanReviewPanel.tsx
 * (summary = first line + first paragraph of the plan's plain text).
 * MIT, © 2026 DeepSeek.
 */

const stripInlineMarkdown = (text: string): string =>
  text
    .replace(/^\s{0,3}(?:#{1,6}|[-*+]|\d+[.)]|>)\s+/, '')
    .replace(/!?\[([^\]]*)\]\([^)]*\)/g, '$1')
    .replace(/(\*\*|__|\*|_|`)/g, '')
    .trim();

/**
 * Title (first non-empty line) and description (first following paragraph) of a
 * plan's Markdown, as plain text. The description is empty when it would only
 * repeat the title.
 */
export function summarizePlan(markdown: string): { title: string; description: string } {
  const lines = markdown.replace(/\r\n/g, '\n').split('\n');
  const start = lines.findIndex((line) => stripInlineMarkdown(line) !== '');
  if (start === -1) return { title: '', description: '' };
  const title = stripInlineMarkdown(lines[start]);
  const paragraph: string[] = [];
  for (const line of lines.slice(start + 1)) {
    const text = stripInlineMarkdown(line);
    if (text === '') {
      if (paragraph.length > 0) break;
      continue;
    }
    paragraph.push(text);
  }
  const description = paragraph.join(' ');
  return { title, description: description === title ? '' : description };
}
