import React from 'react';
import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react';
import { afterEach, describe, it, expect, vi } from 'vitest';
import { SWRConfig } from 'swr';
import Decisions from '@renderer/pages/conversation/GroupedHistory/components/Activity/Decisions';

const api = vi.hoisted(() => ({ list: vi.fn(), confirm: vi.fn(), answer: vi.fn() }));
vi.mock('@/common', () => ({
  ipcBridge: {
    conversation: {
      confirmation: {
        list: { invoke: api.list },
        add: { on: () => () => {} },
        remove: { on: () => () => {} },
        confirm: { invoke: api.confirm },
      },
    },
  },
}));
vi.mock('@/common/adapter/ipcBridge', () => ({ conversation: { answerAsk: { invoke: api.answer } } }));
vi.mock('react-i18next', () => ({ useTranslation: () => ({ t: (key: string) => key }) }));
vi.mock('@renderer/pages/conversation/Messages/hooks', () => ({ useUpdateMessageList: vi.fn() }));
function mount() {
  render(
    <SWRConfig value={{ provider: () => new Map() }}>
      <Decisions id='calendar' />
    </SWRConfig>
  );
}
describe('Activity decision cards', () => {
  afterEach(() => {
    cleanup();
    vi.clearAllMocks();
  });
  it('sends only the selected request to its originating conversation', async () => {
    api.list.mockResolvedValue(
      ['one', 'two'].map((id) => ({
        id,
        call_id: 'call-' + id,
        title: id,
        options: [{ label: 'Allow ' + id, value: 'proceed_once' }],
      }))
    );
    api.confirm.mockResolvedValue(undefined);
    mount();
    fireEvent.click(await screen.findByText('Allow two'));
    await waitFor(() =>
      expect(api.confirm).toHaveBeenCalledWith(
        expect.objectContaining({
          conversation_id: 'calendar',
          call_id: 'call-two',
          data: { value: 'proceed_once' },
          always_allow: false,
        })
      )
    );
    expect(api.confirm).toHaveBeenCalledTimes(1);
  });
  it('permits retry and never approves on a failed load', async () => {
    api.list.mockRejectedValueOnce(new Error('offline')).mockResolvedValue([]);
    mount();
    fireEvent.click(await screen.findByText('common.retry'));
    expect(await screen.findByText('common.activity.reviewChat')).toBeTruthy();
    expect(api.confirm).not.toHaveBeenCalled();
  });
});
