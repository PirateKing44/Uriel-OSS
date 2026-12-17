/**
 * @license
 * Copyright 2026 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import React from 'react';
import '@arco-design/web-react/lib/_util/react-19-adapter';
import { cleanup, fireEvent, render, screen } from '@testing-library/react';
import { afterEach, describe, expect, it, vi } from 'vitest';

vi.mock('@/renderer/hooks/context/LayoutContext', () => ({ useLayoutContext: () => ({ isMobile: false }) }));

import SiderItem from '@renderer/components/layout/Sider/SiderItem';

afterEach(cleanup);

describe('SiderItem right-click', () => {
  it('opens the same menu as the three dots', async () => {
    const onMenuAction = vi.fn();
    render(
      <SiderItem
        icon={null}
        name='Ops team'
        menuItems={[{ key: 'pin', icon: null, label: 'Pin' }]}
        onMenuAction={onMenuAction}
      />
    );
    fireEvent.contextMenu(screen.getByText('Ops team'));
    fireEvent.click(await screen.findByText('Pin'));
    expect(onMenuAction).toHaveBeenCalledWith('pin');
  });

  it('leaves the browser menu alone when the row has no menu', () => {
    render(<SiderItem icon={null} name='Plain' />);
    const event = new MouseEvent('contextmenu', { bubbles: true, cancelable: true });
    screen.getByText('Plain').dispatchEvent(event);
    expect(event.defaultPrevented).toBe(false);
  });
});
