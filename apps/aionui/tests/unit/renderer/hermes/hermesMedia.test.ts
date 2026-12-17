import { describe, expect, it } from 'vitest';
import {
  formatBytes,
  hideStreamingMediaTags,
  mediaKindForName,
  mediaPlainText,
  parseMediaSegments,
  replaceMediaTags,
  splitAttachedFileNotes,
  unescapeLabel,
  withDownload,
} from '@renderer/pages/hermes/logic/media';
import { parseMediaList, type HermesMedia } from '@renderer/pages/hermes/logic/types';

const png: HermesMedia = { path: '/tmp/a.png', name: 'a.png', kind: 'image', url: '/m?path=a' };
const jpg: HermesMedia = { path: '/tmp/b.jpg', name: 'b.jpg', kind: 'image', url: '/m?path=b' };
const pdf: HermesMedia = { path: '/tmp/r.pdf', name: 'r.pdf', kind: 'pdf', url: '/m?path=r' };

describe('parseMediaSegments', () => {
  it('returns plain text as one markdown run and nothing for blank text', () => {
    expect(parseMediaSegments('Hello **there**')).toEqual([{ kind: 'markdown', text: 'Hello **there**' }]);
    expect(parseMediaSegments('  \n ')).toEqual([]);
  });

  it('splits text around references and resolves them against the media list', () => {
    const segments = parseMediaSegments('Here:\n![a.png](media:0)\nand the report [r.pdf](media:1) done', [png, pdf]);
    expect(segments).toEqual([
      { kind: 'markdown', text: 'Here:\n' },
      { kind: 'media', refs: [{ index: 0, label: 'a.png', image: true, media: png }] },
      { kind: 'markdown', text: '\nand the report ' },
      { kind: 'media', refs: [{ index: 1, label: 'r.pdf', image: false, media: pdf }] },
      { kind: 'markdown', text: ' done' },
    ]);
  });

  it('groups references separated only by whitespace into one run (an image grid)', () => {
    const segments = parseMediaSegments('![a.png](media:0)\n\n![b.jpg](media:1) [r.pdf](media:2)', [png, jpg, pdf]);
    expect(segments).toHaveLength(1);
    expect(segments[0]).toMatchObject({ kind: 'media', refs: [{ index: 0 }, { index: 1 }, { index: 2 }] });
  });

  it('keeps an out-of-range reference with its label so it renders as a chip', () => {
    const [segment] = parseMediaSegments('[lost.zip](media:7)', [png]);
    expect(segment).toEqual({ kind: 'media', refs: [{ index: 7, label: 'lost.zip', image: false, media: undefined }] });
  });

  it('unescapes labels the host escaped', () => {
    const [segment] = parseMediaSegments('![a \\[1\\].png](media:0)', [png]);
    expect(segment.kind === 'media' && segment.refs[0].label).toBe('a [1].png');
    expect(unescapeLabel('x\\\\y\\]')).toBe('x\\y]');
  });

  it('leaves references inside fenced code blocks as literal text', () => {
    const text = 'Example:\n```md\n![a.png](media:0)\n```\nreal: ![a.png](media:0)';
    const segments = parseMediaSegments(text, [png]);
    expect(segments).toHaveLength(2);
    expect(segments[0]).toEqual({ kind: 'markdown', text: 'Example:\n```md\n![a.png](media:0)\n```\nreal: ' });
    expect(segments[1].kind).toBe('media');
  });
});

describe('hideStreamingMediaTags', () => {
  it('drops whole MEDIA lines while streaming', () => {
    expect(hideStreamingMediaTags('Here is the chart:\nMEDIA:/Volumes/x/chart.png\nDone')).toBe(
      'Here is the chart:\nDone'
    );
  });

  it('cuts an inline tag (and its quote) from the rest of its line', () => {
    expect(hideStreamingMediaTags('See "MEDIA:/tmp/a b.png" there')).toBe('See');
    expect(hideStreamingMediaTags('Chart: MEDIA:/tmp/a.png')).toBe('Chart:');
  });

  it('hides a trailing partial tag that is still arriving', () => {
    expect(hideStreamingMediaTags('Line one\nMED')).toBe('Line one\n');
    expect(hideStreamingMediaTags('Look M')).toBe('Look ');
    expect(hideStreamingMediaTags('Plain text')).toBe('Plain text');
  });
});

describe('replaceMediaTags', () => {
  it('renders tags whose path the host resolved, quoted or not, and leaves others', () => {
    expect(replaceMediaTags('A\nMEDIA:/tmp/a.png\nB `MEDIA:/tmp/r.pdf` MEDIA:/tmp/zzz.png', [png, pdf])).toBe(
      'A\n![a.png](media:0)\nB [r.pdf](media:1) MEDIA:/tmp/zzz.png'
    );
    expect(replaceMediaTags('MEDIA: "/tmp/a.png"', [png])).toBe('![a.png](media:0)');
    expect(replaceMediaTags('no tags', [png])).toBe('no tags');
  });
});

describe('media helpers', () => {
  it('copies references as file names', () => {
    expect(mediaPlainText('See ![x](media:0) and [y](media:1)', [png])).toBe('See a.png and y');
  });

  it('adds download=1 to the host URL', () => {
    expect(withDownload('/api/m?path=%2Fa')).toBe('/api/m?path=%2Fa&download=1');
    expect(withDownload('/api/m')).toBe('/api/m?download=1');
  });

  it('splits the host attachment notes out of a stored user message', () => {
    const text =
      'Summarise this\n\n[Attached file: /h/cache/uriel-1.pdf (application/pdf, 2048 bytes). Read it from that path.]';
    expect(splitAttachedFileNotes(text)).toEqual({
      text: 'Summarise this',
      files: [{ path: '/h/cache/uriel-1.pdf', name: 'uriel-1.pdf', mime: 'application/pdf', size: 2048 }],
    });
    const only = splitAttachedFileNotes(
      'See the attached file(s).\n\n[Attached file: /x/a.csv (text/csv, 5 bytes). Read it from that path.]'
    );
    expect(only.text).toBe('');
    expect(only.files).toHaveLength(1);
    expect(splitAttachedFileNotes('hello')).toEqual({ text: 'hello', files: [] });
  });

  it('names kinds and sizes', () => {
    expect(mediaKindForName('A.PNG')).toBe('image');
    expect(mediaKindForName('clip.mov')).toBe('video');
    expect(mediaKindForName('x.pdf')).toBe('pdf');
    expect(mediaKindForName('notes')).toBe('file');
    expect(formatBytes(512)).toBe('512 B');
    expect(formatBytes(1536)).toBe('1.5 KB');
    expect(formatBytes(20 * 1024 * 1024)).toBe('20 MB');
  });

  it('parses urielMedia defensively', () => {
    expect(
      parseMediaList([{ path: '/a.png', name: 'a.png', kind: 'image', url: '/u' }, { name: 'no path' }, 'junk', null])
    ).toEqual([{ path: '/a.png', name: 'a.png', kind: 'image', url: '/u' }]);
    expect(parseMediaList([{ path: '/rel' }])).toEqual([{ path: '/rel', name: '/rel', kind: 'file' }]);
    expect(parseMediaList(undefined)).toEqual([]);
  });
});
