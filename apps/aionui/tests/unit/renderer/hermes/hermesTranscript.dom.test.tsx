import React from 'react';
import { cleanup, fireEvent, render, screen } from '@testing-library/react';
import { afterEach, describe, expect, it, vi } from 'vitest';
import type { HermesItem } from '@renderer/pages/hermes/logic/eventReducer';
import type { HermesMedia } from '@renderer/pages/hermes/logic/types';

vi.mock('react-i18next', () => ({
  useTranslation: () => ({
    t: (key: string, params?: Record<string, unknown>) => (params ? `${key} ${JSON.stringify(params)}` : key),
  }),
}));
// The real renderer draws into a shadow root; the transcript only decides what text it gets.
vi.mock('@renderer/components/Markdown', () => ({
  default: ({ children }: { children: string }) => <div data-testid='md'>{children}</div>,
}));
vi.mock('@renderer/utils/platform', () => ({
  resolveBackendAssetUrl: (url: string) => `http://host${url}`,
  openExternalUrl: vi.fn(async () => undefined),
  isElectronDesktop: () => false,
}));

import HermesTranscript from '@renderer/components/hermes/HermesTranscript';
import {
  HermesMessageActionsProvider,
  markdownFileName,
  type HermesMessageActionsApi,
} from '@renderer/components/hermes/HermesTranscript/MessageToolbar';
import { mediaParts } from '@renderer/components/hermes/HermesMedia';
import { parseMediaSegments } from '@renderer/pages/hermes/logic/media';
import { openExternalUrl } from '@renderer/utils/platform';

afterEach(cleanup);

const media: HermesMedia[] = [
  { path: '/a.png', name: 'a.png', kind: 'image', url: '/api/m?path=a' },
  { path: '/b.png', name: 'b.png', kind: 'image', url: '/api/m?path=b' },
  { path: '/c.mp4', name: 'c.mp4', kind: 'video', url: '/api/m?path=c' },
  { path: '/d.mp3', name: 'd.mp3', kind: 'audio', url: '/api/m?path=d' },
  { path: '/e.pdf', name: 'e.pdf', kind: 'pdf', url: '/api/m?path=e' },
  { path: 'rel/f.zip', name: 'f.zip', kind: 'file' },
];

const assistant = (text: string, extra: Partial<Extract<HermesItem, { kind: 'message' }>> = {}): HermesItem => ({
  kind: 'message',
  id: `m-${text.length}`,
  role: 'assistant',
  text,
  streaming: false,
  ...extra,
});

describe('media rendering mapping', () => {
  it('maps a run: images join one gallery, video and audio get players, the rest file cards', () => {
    const [segment] = parseMediaSegments(
      '![a](media:0) ![b](media:1) ![c](media:2) [d](media:3) [e](media:4) [f](media:5)',
      media
    );
    if (segment.kind !== 'media') throw new Error('expected media');
    expect(mediaParts(segment.refs)).toEqual([
      {
        kind: 'images',
        images: [
          { src: 'http://host/api/m?path=a', name: 'a.png', downloadUrl: '/api/m?path=a' },
          { src: 'http://host/api/m?path=b', name: 'b.png', downloadUrl: '/api/m?path=b' },
        ],
      },
      { kind: 'video', src: 'http://host/api/m?path=c', name: 'c.mp4' },
      { kind: 'audio', src: 'http://host/api/m?path=d', name: 'd.mp3' },
      { kind: 'file', name: 'e.pdf', fileKind: 'pdf', url: '/api/m?path=e' },
      { kind: 'file', name: 'f.zip', fileKind: 'file', url: undefined },
    ]);
  });

  it('renders files in place inside the reply', () => {
    const { container } = render(
      <HermesTranscript
        running={false}
        items={[
          assistant('Charts:\n![a](media:0)\n![b](media:1)\nVideo:\n![c](media:2)\n[e](media:4) and [f](media:5)', {
            media,
          }),
        ]}
      />
    );
    const texts = screen.getAllByTestId('md').map((node) => node.textContent);
    expect(texts).toEqual(['Charts:\n', '\nVideo:\n', ' and ']);
    expect([...container.querySelectorAll('img')].map((img) => img.getAttribute('src'))).toEqual([
      'http://host/api/m?path=a',
      'http://host/api/m?path=b',
    ]);
    expect(container.querySelector('video')?.getAttribute('src')).toBe('http://host/api/m?path=c');
    // A PDF opens in a new tab / the system viewer.
    fireEvent.click(screen.getByLabelText('hermes.media.openNamed {"name":"e.pdf"}'));
    expect(openExternalUrl).toHaveBeenCalledWith('http://host/api/m?path=e');
    // No URL: a plain chip, not a link.
    expect(screen.getByText('f.zip').closest('[role="button"]')).toBeNull();
  });

  it('hides raw MEDIA lines while the reply streams', () => {
    render(
      <HermesTranscript
        running
        items={[assistant('Here it is:\nMEDIA:/Volumes/x/chart.png\nMore', { streaming: true })]}
      />
    );
    expect(screen.getByTestId('md').textContent).toBe('Here it is:\nMore');
  });

  it("shows the user bubble with its attachments, and folds the turn's work under its header", () => {
    const items: HermesItem[] = [
      {
        kind: 'message',
        id: 'u',
        role: 'user',
        text: 'look',
        streaming: false,
        atMs: 1_000,
        attachments: [
          { name: 'p.png', kind: 'image', previewUrl: 'blob:p' },
          { name: 'sent.jpg', kind: 'image', previewUrl: '/api/m?path=sent' },
          { name: 'notes.txt', kind: 'file', size: 2048 },
        ],
      },
      { kind: 'tool', id: 't1', toolId: 't1', name: 'terminal', context: 'ls', status: 'done', durationS: 1 },
      { kind: 'tool', id: 't2', toolId: 't2', name: 'read_file', status: 'done', durationS: 0.5 },
      assistant('done', { atMs: 73_000 }),
    ];
    const { container } = render(<HermesTranscript running={false} items={items} />);
    const images = [...container.querySelectorAll('img')].map((img) => img.getAttribute('src'));
    // A picked preview is used as is; a stored one is fetched from the host.
    expect(images).toEqual(['blob:p', 'http://host/api/m?path=sent']);
    expect(screen.getByText('notes.txt')).toBeTruthy();
    expect(screen.getByText('look')).toBeTruthy();
    const header = screen.getByTestId('hermes-turn-header');
    expect(header.textContent).toContain('hermes.transcript.turn.completedIn {"duration":"1m 12s"}');
    expect(header.getAttribute('aria-expanded')).toBe('false');
    expect(screen.queryByText('hermes.transcript.tool.used {"name":"terminal"}')).toBeNull();
    // The answer is always visible; the work opens on demand.
    expect(screen.getByText('done')).toBeTruthy();
    fireEvent.click(header);
    expect(screen.getByText('hermes.transcript.tool.used {"name":"terminal"}')).toBeTruthy();
    expect(screen.getByText('hermes.transcript.tool.used {"name":"read_file"}')).toBeTruthy();
  });

  it('keeps the work open and shows a live status while the turn runs, with a timed thought', () => {
    render(
      <HermesTranscript
        running
        status='Searching…'
        items={[
          { kind: 'message', id: 'u', role: 'user', text: 'q', streaming: false },
          {
            kind: 'thinking',
            id: 'th',
            text: 'step one\nstep two',
            streaming: false,
            startedAtMs: 1000,
            endedAtMs: 5200,
          },
        ]}
      />
    );
    expect(screen.getByText('hermes.transcript.thoughtFor {"seconds":4}')).toBeTruthy();
    expect(screen.queryByTestId('hermes-turn-header')).toBeNull();
    expect(screen.getByTestId('hermes-running').textContent).toBe('Searching…');
  });

  it('counts the elapsed time of a running turn from its start', () => {
    vi.useFakeTimers();
    vi.setSystemTime(100_000);
    try {
      render(
        <HermesTranscript
          running
          turnStartedAtMs={88_000}
          items={[{ kind: 'message', id: 'u', role: 'user', text: 'q', streaming: false }]}
        />
      );
      expect(screen.getByTestId('hermes-running').textContent).toBe(
        'hermes.transcript.turn.workingFor {"duration":"12s"}'
      );
    } finally {
      vi.useRealTimers();
    }
  });

  it('shows a background result as a notice with its files, never as a user bubble', () => {
    const items: HermesItem[] = [
      { kind: 'message', id: 'u', role: 'user', text: 'make the proofs', streaming: false },
      assistant('The revisions are in progress.'),
      {
        kind: 'notice',
        id: 'n',
        notice: {
          kind: 'internal_notification',
          category: 'delegation',
          count: 3,
          detail: '#### ✓ Task 1 of 3\n\nBuilt `/x/a.png`.',
        },
        label: '3 background agents finished',
        atMs: 5_000,
        media: [
          { path: '/x/a.png', name: 'a.png', kind: 'image', url: '/api/m?path=a' },
          { path: '/x/pack.zip', name: 'pack.zip', kind: 'file', url: '/api/m?path=zip' },
        ],
      },
      { kind: 'tool', id: 't1', toolId: 't1', name: 'terminal', status: 'done' },
      { kind: 'notice', id: 's', notice: { kind: 'silent', category: 'silent' }, label: '', atMs: 19_000 },
    ];
    const { container } = render(<HermesTranscript running={false} items={items} />);
    const card = screen.getByTestId('hermes-notice');
    expect(card.textContent).toContain('hermes.transcript.notice.delegationMany {"count":3}');
    // The files show without opening the card; the body opens on demand.
    expect(card.querySelector('img')?.getAttribute('src')).toBe('http://host/api/m?path=a');
    expect(card.textContent).toContain('pack.zip');
    expect(card.textContent).not.toContain('Task 1 of 3');
    fireEvent.click(card.querySelector('[role="button"]') as HTMLElement);
    expect(card.textContent).toContain('Task 1 of 3');
    // Only the user's own message is a bubble, and the marker itself is never printed.
    expect(container.textContent).not.toContain('[SILENT]');
    expect(screen.getByTestId('hermes-no-reply').textContent).toBe('hermes.transcript.turn.noReply');
    expect(screen.getAllByTestId('hermes-turn')).toHaveLength(2);
    expect(screen.getByTestId('hermes-turn-header').textContent).toContain('{"duration":"14s"}');
  });

  it('does not print a streaming reply that may still be the no-reply marker', () => {
    const { container, rerender } = render(
      <HermesTranscript
        running
        items={[
          { kind: 'message', id: 'u', role: 'user', text: 'q', streaming: false },
          assistant('[SIL', { streaming: true }),
        ]}
      />
    );
    expect(container.textContent).not.toContain('[SIL');
    rerender(
      <HermesTranscript
        running
        items={[
          { kind: 'message', id: 'u', role: 'user', text: 'q', streaming: false },
          assistant('No problem, here it is', { streaming: true }),
        ]}
      />
    );
    expect(screen.getByText('No problem, here it is')).toBeTruthy();
  });
});

const userMessage = (text: string): HermesItem => ({
  kind: 'message',
  id: 'r-1',
  role: 'user',
  text,
  streaming: false,
  rowId: 1,
});

describe('message actions: react, reply, copy and download', () => {
  const answer = assistant('The spec is done. [f](media:0)', {
    id: 'r-2',
    rowId: 2,
    media: [{ path: '/s.md', name: 'PRODUCTION-SPEC.md', kind: 'file', url: '/api/m?path=s' }],
    reactions: [
      { emoji: '👍', author: 'user' },
      { emoji: '👍', author: 'agent' },
    ],
  });
  const renderWith = (api: HermesMessageActionsApi, items: HermesItem[]) =>
    render(
      <HermesMessageActionsProvider value={api}>
        <HermesTranscript running={false} items={items} />
      </HermesMessageActionsProvider>
    );
  const api = (): HermesMessageActionsApi => ({
    agentName: 'Robin',
    canReact: () => true,
    react: vi.fn(),
    reply: vi.fn(),
  });

  it('shows a reply as a quote at the top of the bubble, with only the new words below it', () => {
    renderWith(api(), [userMessage('[Replying to your previous message: "The spec is done."]\n\nShip it'), answer]);
    const quote = screen.getByTestId('hermes-reply-quote');
    expect(quote.textContent).toContain('Robin');
    expect(quote.textContent).toContain('The spec is done.');
    expect(quote.parentElement?.textContent).toContain('Ship it');
    expect(quote.parentElement?.textContent).not.toContain('Replying to');
  });

  it('groups reactions with a count; tapping yours takes it back', () => {
    const actions = api();
    renderWith(actions, [userMessage('hi'), answer]);
    const chip = screen.getByTestId('hermes-reactions').querySelector('[role="button"]') as HTMLElement;
    expect(chip.textContent).toBe('👍2');
    fireEvent.click(chip);
    expect(actions.react).toHaveBeenCalledWith(expect.objectContaining({ id: 'r-2' }), '👍');
  });

  it("reacts from the quick row and replies from the answer's actions", async () => {
    const actions = api();
    renderWith(actions, [userMessage('hi'), answer]);
    const tail = screen.getByTestId('hermes-message-actions-assistant');
    fireEvent.click(tail.querySelector('[data-testid="hermes-react"]') as HTMLElement);
    const options = await screen.findAllByTestId('hermes-reaction-option');
    expect(options.map((node) => node.textContent).slice(0, 6)).toEqual(['❤️', '👍', '👎', '😂', '‼️', '❓']);
    fireEvent.click(options[0]);
    expect(actions.react).toHaveBeenCalledWith(expect.objectContaining({ id: 'r-2' }), '❤️');
    fireEvent.click(tail.querySelector('[data-testid="hermes-reply"]') as HTMLElement);
    expect(actions.reply).toHaveBeenCalledWith(expect.objectContaining({ id: 'r-2' }));
  });

  it('offers copy, each file and the reply as Markdown under "…"', async () => {
    renderWith(api(), [userMessage('hi'), answer]);
    const tail = screen.getByTestId('hermes-message-actions-assistant');
    fireEvent.click(tail.querySelector('[data-testid="hermes-message-more"]') as HTMLElement);
    expect(await screen.findByText('common.copy', { selector: 'span' })).toBeTruthy();
    expect(screen.getByText('hermes.message.downloadNamed {"name":"PRODUCTION-SPEC.md"}')).toBeTruthy();
    expect(screen.getByText('hermes.message.downloadMarkdown')).toBeTruthy();
    expect(markdownFileName(new Date(2026, 10, 20, 13, 4).getTime())).toBe('hermes-reply-2026-11-20-1304.md');
  });

  it("without the thread's actions (read-only), a message only copies", () => {
    renderWith({ agentName: 'Robin', canReact: () => false, react: vi.fn() }, [userMessage('hi'), answer]);
    expect(screen.queryByTestId('hermes-react')).toBeNull();
    expect(screen.queryByTestId('hermes-reply')).toBeNull();
    // Reactions still show, but cannot be changed.
    expect(screen.getByTestId('hermes-reactions').querySelector('[role="button"]')).toBeNull();
  });
});
