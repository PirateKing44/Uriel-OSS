/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import type { HermesMedia } from './types';

/**
 * Files in Hermes text. The host replaces every `MEDIA:` delivery tag in stored
 * and completed assistant text with `![name](media:N)` (image) or `[name](media:N)`
 * (any other file), `N` indexing the row's `media` list. The thread view renders
 * those references in place, so this module splits text into Markdown runs and
 * runs of files, and hides raw tags while a reply is still streaming.
 */

/** One `media:N` reference, resolved against the row's media list. */
export type HermesMediaRef = {
  index: number;
  /** Label as written (unescaped); the file name when the list has no entry. */
  label: string;
  /** Written as an image reference (`![…](…)`). */
  image: boolean;
  /** Missing when `N` is out of range. */
  media?: HermesMedia;
};

export type HermesTextSegment = { kind: 'markdown'; text: string } | { kind: 'media'; refs: HermesMediaRef[] };

/** `![label](media:N)` or `[label](media:N)`; labels escape `\`, `[` and `]`. */
const REF_PATTERN = /(!?)\[((?:\\.|[^\]\\\n])*)\]\(media:(\d+)\)/g;
const FENCE_PATTERN = /^ {0,3}(`{3,}|~{3,})/;

export function unescapeLabel(label: string): string {
  return label.replace(/\\(.)/g, '$1');
}

function escapeLabel(name: string): string {
  return name.replace(/\\/g, '\\\\').replace(/\[/g, '\\[').replace(/\]/g, '\\]');
}

/** Character ranges inside fenced code blocks, where references are literal text. */
function fencedRanges(text: string): Array<[number, number]> {
  const ranges: Array<[number, number]> = [];
  let offset = 0;
  let open: { start: number; marker: string } | null = null;
  for (const line of text.split('\n')) {
    const fence = FENCE_PATTERN.exec(line);
    if (fence) {
      if (!open) open = { start: offset, marker: fence[1] };
      else if (fence[1][0] === open.marker[0] && fence[1].length >= open.marker.length) {
        ranges.push([open.start, offset + line.length]);
        open = null;
      }
    }
    offset += line.length + 1;
  }
  if (open) ranges.push([open.start, text.length]);
  return ranges;
}

/**
 * Split text into Markdown runs and file runs. References separated only by
 * whitespace form one run, so consecutive images render as one grid.
 */
export function parseMediaSegments(text: string, media: HermesMedia[] = []): HermesTextSegment[] {
  if (!text.includes('](media:')) return text.trim() ? [{ kind: 'markdown', text }] : [];
  const fenced = fencedRanges(text);
  const inFence = (index: number) => fenced.some(([start, end]) => index >= start && index < end);
  const segments: HermesTextSegment[] = [];
  let cursor = 0;
  const pushMarkdown = (chunk: string) => {
    if (!chunk.trim()) return;
    segments.push({ kind: 'markdown', text: chunk });
  };
  for (const match of text.matchAll(REF_PATTERN)) {
    const at = match.index ?? 0;
    if (inFence(at)) continue;
    const between = text.slice(cursor, at);
    const index = Number(match[3]);
    const ref: HermesMediaRef = {
      index,
      label: unescapeLabel(match[2]) || media[index]?.name || '',
      image: match[1] === '!',
      media: media[index],
    };
    const last = segments[segments.length - 1];
    if (last?.kind === 'media' && !between.trim()) {
      last.refs.push(ref);
    } else {
      pushMarkdown(between);
      segments.push({ kind: 'media', refs: [ref] });
    }
    cursor = at + match[0].length;
  }
  pushMarkdown(text.slice(cursor));
  return segments;
}

/**
 * While a reply streams, its deltas still carry the raw `MEDIA:/path` tags the
 * host has not rendered yet. Hide each tag (and the rest of its line), drop lines
 * left empty, and hide a trailing partial `MEDIA` still arriving.
 */
export function hideStreamingMediaTags(text: string): string {
  if (!text.includes('M')) return text;
  const kept: string[] = [];
  for (const line of text.split('\n')) {
    const at = line.indexOf('MEDIA:');
    if (at < 0) {
      kept.push(line);
      continue;
    }
    const cut = at > 0 && '`"\''.includes(line[at - 1]) ? at - 1 : at;
    const before = line.slice(0, cut).replace(/\s+$/, '');
    if (before.trim()) kept.push(before);
  }
  return kept.join('\n').replace(/(^|[\s`"'])M(?:E(?:D(?:I(?:A)?)?)?)?$/, '$1');
}

function mediaReference(media: HermesMedia, index: number): string {
  const label = escapeLabel(media.name);
  return media.kind === 'image' ? `![${label}](media:${index})` : `[${label}](media:${index})`;
}

/**
 * Render the `MEDIA:` tags in a streamed bubble as references, using the files
 * the host resolved for the completed turn. Used when the completed text is not
 * the bubble's own text (a turn split into segments), so the host's `urielText`
 * cannot simply replace it. Tags whose path is not in `media` are left as written.
 */
export function replaceMediaTags(raw: string, media: HermesMedia[]): string {
  if (media.length === 0 || !raw.includes('MEDIA:')) return raw;
  const candidates = media
    .map((entry, index) => ({ entry, index }))
    .sort((a, b) => b.entry.path.length - a.entry.path.length);
  let out = '';
  let rest = raw;
  for (let at = rest.indexOf('MEDIA:'); at >= 0; at = rest.indexOf('MEDIA:')) {
    const opener = at > 0 && '`"\''.includes(rest[at - 1]) ? rest[at - 1] : '';
    let pos = at + 'MEDIA:'.length;
    while (rest[pos] === ' ' || rest[pos] === '\t') pos += 1;
    const inner = '`"\''.includes(rest[pos] ?? '') ? rest[pos] : '';
    if (inner) pos += 1;
    const hit = candidates.find(({ entry }) => rest.startsWith(entry.path, pos));
    if (!hit) {
      out += rest.slice(0, at + 'MEDIA:'.length);
      rest = rest.slice(at + 'MEDIA:'.length);
      continue;
    }
    let end = pos + hit.entry.path.length;
    // `MEDIA:"…"` closes its own quote; a quote before the tag (`"MEDIA:…"`) wraps it.
    const wrapped = !inner && opener !== '';
    const closer = inner || opener;
    if (closer && rest[end] === closer) end += 1;
    out += rest.slice(0, wrapped ? at - 1 : at) + mediaReference(hit.entry, hit.index);
    rest = rest.slice(end);
  }
  return out + rest;
}

/** Plain text for the clipboard: each reference becomes the file's name. */
export function mediaPlainText(text: string, media: HermesMedia[] = []): string {
  return text.replace(REF_PATTERN, (_whole, _bang: string, label: string, index: string) => {
    return media[Number(index)]?.name || unescapeLabel(label);
  });
}

/** The same URL with `download=1`, which makes the host send it as an attachment. */
export function withDownload(url: string): string {
  return `${url}${url.includes('?') ? '&' : '?'}download=1`;
}

/** A file the user attached, as the host spelled it into the message for the agent. */
export type HermesAttachedFileNote = { path: string; name: string; mime: string; size: number };

const ATTACHED_NOTE = /\n*\[Attached file: (.+?) \(([^,()\n]+), (\d+) bytes\)\. Read it from that path\.\]/g;
/** What the host sends when the user attached files without typing anything. */
const ATTACHED_ONLY_TEXT = 'See the attached file(s).';

/**
 * Split the host's "[Attached file: …]" notes out of a stored user message, so
 * the bubble shows the user's words and the files as chips, not the model-facing
 * instructions.
 */
export function splitAttachedFileNotes(text: string): { text: string; files: HermesAttachedFileNote[] } {
  if (!text.includes('[Attached file: ')) return { text, files: [] };
  const files: HermesAttachedFileNote[] = [];
  const rest = text.replace(ATTACHED_NOTE, (_whole, path: string, mime: string, size: string) => {
    const name = path.split(/[\\/]/).filter(Boolean).pop() ?? path;
    files.push({ path, name, mime, size: Number(size) });
    return '';
  });
  const trimmed = rest.trim();
  return { text: files.length > 0 && trimmed === ATTACHED_ONLY_TEXT ? '' : trimmed, files };
}

/** Kind of a file by its name, for icons where the host gave no kind. */
export function mediaKindForName(name: string): HermesMedia['kind'] {
  const ext = name.split('.').pop()?.toLowerCase() ?? '';
  if (['png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp', 'tiff', 'svg', 'heic'].includes(ext)) return 'image';
  if (['mp4', 'mov', 'avi', 'mkv', 'webm', '3gp'].includes(ext)) return 'video';
  if (['mp3', 'm2a', 'wav', 'ogg', 'opus', 'm4a', 'flac'].includes(ext)) return 'audio';
  if (ext === 'pdf') return 'pdf';
  return 'file';
}

/** `1.2 MB`-style size. */
export function formatBytes(bytes: number): string {
  if (!Number.isFinite(bytes) || bytes < 0) return '';
  if (bytes < 1024) return `${bytes} B`;
  const units = ['KB', 'MB', 'GB'];
  let value = bytes / 1024;
  let unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit += 1;
  }
  return `${value >= 10 ? Math.round(value) : value.toFixed(1)} ${units[unit]}`;
}
