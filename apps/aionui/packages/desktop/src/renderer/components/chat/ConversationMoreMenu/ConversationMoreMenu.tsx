/** Chat header "…" menu: open the workspace in a host app, copy the chat as Markdown, download it as a ZIP. */
import { Button, Dropdown, Menu, Message } from '@arco-design/web-react';
import { Copy, Download, FolderOpen, More } from '@icon-park/react';
import React, { useCallback, useState } from 'react';
import { useTranslation } from 'react-i18next';
import { triggerBlobDownload } from '@/renderer/utils/file/download';
import ExportDownloadDialog from './ExportDownloadDialog';
import OpenInAppIcon from './OpenInAppIcon';
import { copyConversationMarkdown, downloadConversationZip, type ZipDownloadStatus } from './exportConversation';
import { OPEN_IN_APP_NAMES } from './openInApps';
import { openedMessageKey, useInstalledOpenInApps, useOpenInLauncher } from './useOpenInLauncher';

export { openedMessageKey };

type ConversationMoreMenuProps = {
  conversationId: string;
  /** Workspace folder of the conversation; without one, "Open in" is hidden. */
  workspace?: string;
  /** Team member conversations to pack into the ZIP beside this conversation. */
  memberConversationIds?: readonly string[];
};

const ConversationMoreMenu: React.FC<ConversationMoreMenuProps> = ({
  conversationId,
  workspace,
  memberConversationIds = [],
}) => {
  const { t } = useTranslation();
  const [download, setDownload] = useState<ZipDownloadStatus | null>(null);
  // Fetched once per page: the host's catalog does not change while the page is open.
  const { installed, isLoading } = useInstalledOpenInApps(Boolean(workspace));
  const launch = useOpenInLauncher(conversationId);
  const handleOpen = useCallback((appId: string) => launch(appId), [launch]);

  const handleCopy = useCallback(async () => {
    // Started synchronously from the click so the browser keeps the user activation.
    const result = await copyConversationMarkdown(conversationId);
    if (result === 'success') Message.success(t('conversation.exportChat.copied'));
    else
      Message.error(
        t(
          result === 'preparationFailed'
            ? 'conversation.exportChat.preparationFailed'
            : 'conversation.exportChat.clipboardFailed'
        )
      );
  }, [conversationId, t]);

  const handleDownload = useCallback(async () => {
    setDownload('downloading');
    try {
      await downloadConversationZip(conversationId, memberConversationIds, triggerBlobDownload);
      setDownload('success');
    } catch {
      setDownload('error');
    }
  }, [conversationId, memberConversationIds]);

  const onClickMenuItem = (key: string) => {
    if (key === 'copyMarkdown') void handleCopy();
    else if (key === 'downloadZip') void handleDownload();
    else if (key.startsWith('app:')) void handleOpen(key.slice(4));
  };

  const droplist = (
    <Menu onClickMenuItem={onClickMenuItem} data-testid='conversation-more-menu'>
      {workspace && (
        <Menu.SubMenu
          key='openIn'
          title={
            <span className='flex items-center gap-8px'>
              <FolderOpen theme='outline' size='16' />
              {t('conversation.moreMenu.openIn')}
            </span>
          }
        >
          {installed.length === 0 ? (
            <Menu.Item key='openInEmpty' disabled>
              {t(isLoading ? 'conversation.moreMenu.openInLoading' : 'conversation.moreMenu.openInNone')}
            </Menu.Item>
          ) : (
            installed.map((id) => (
              <Menu.Item key={`app:${id}`}>
                <span className='flex items-center gap-8px'>
                  <OpenInAppIcon appId={id} size={16} />
                  {OPEN_IN_APP_NAMES[id]}
                </span>
              </Menu.Item>
            ))
          )}
        </Menu.SubMenu>
      )}
      <Menu.Item key='copyMarkdown'>
        <span className='flex items-center gap-8px'>
          <Copy theme='outline' size='16' />
          {t('conversation.exportChat.copyMarkdown')}
        </span>
      </Menu.Item>
      <Menu.Item key='downloadZip'>
        <span className='flex items-center gap-8px'>
          <Download theme='outline' size='16' />
          {t('conversation.exportChat.downloadZip')}
        </span>
      </Menu.Item>
    </Menu>
  );

  return (
    <>
      <Dropdown trigger='click' position='br' droplist={droplist}>
        <Button
          type='text'
          size='small'
          aria-label={t('conversation.moreMenu.label')}
          data-testid='conversation-more-button'
          icon={<More theme='outline' size='18' />}
        />
      </Dropdown>
      <ExportDownloadDialog status={download} onClose={() => setDownload(null)} />
    </>
  );
};

export default ConversationMoreMenu;
