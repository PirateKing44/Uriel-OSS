import { useConversationContextSafe } from '@/renderer/hooks/context/ConversationContext';
import React from 'react';
import CrossSessionDisabledBanner from '../CrossSessionDisabledBanner';
import ComposerFolders from './ComposerFolders';
import styles from './ComposerHeader.module.css';

type Props = React.PropsWithChildren<{ isMobile: boolean; team: boolean }>;

/** Keep drafts and activity together above the input. Desktop also shows the workspace. */
const ComposerHeader: React.FC<Props> = ({ isMobile, team, children }) => {
  const conversation = useConversationContextSafe();
  if (isMobile) {
    return (
      <>
        <CrossSessionDisabledBanner />
        <div className={`${styles.header} ${styles.mobileHeader}`} data-testid='composer-mobile-header'>
          {children}
        </div>
      </>
    );
  }

  return (
    <>
      <CrossSessionDisabledBanner />
      <div className={styles.header} data-testid='composer-header'>
        {children}
        {conversation?.conversation_id && (
          <ComposerFolders
            key={conversation.conversation_id}
            conversationId={conversation.conversation_id}
            workspace={conversation.workspace}
            team={team}
          />
        )}
      </div>
    </>
  );
};

export default ComposerHeader;
