import React, { useEffect } from 'react';
import { useTranslation } from 'react-i18next';
import { Button, Spin } from '@arco-design/web-react';
import { ipcBridge } from '@/common';
import MessagePermission from '../../../Messages/components/MessagePermission';
import MessageQuestion from '../../../Messages/MessageQuestion';
import { buildPendingConfirmationMessage } from '../../../Messages/usePendingConfirmationsRecovery';
import useSWR from 'swr';

/** Reuse the chat handlers, including the dedicated multi-question response contract. */
export default function Decisions({
  id,
  heading,
  scope,
  onReview,
}: {
  id: string;
  heading?: (question: boolean) => React.ReactNode;
  scope?: React.ReactNode;
  onReview?: () => void;
}) {
  const { t } = useTranslation();
  const { data, error, mutate, isLoading } = useSWR(
    ['activity.decisions', id],
    () => ipcBridge.conversation.confirmation.list.invoke({ conversation_id: id }),
    { refreshInterval: 15000, dedupingInterval: 500, shouldRetryOnError: false }
  );
  useEffect(() => {
    const refresh = (event: { conversation_id: string }) => {
      if (event.conversation_id === id) void mutate();
    };
    const add = ipcBridge.conversation.confirmation.add.on(refresh);
    const remove = ipcBridge.conversation.confirmation.remove.on(refresh);
    return () => {
      add();
      remove();
    };
  }, [id, mutate]);
  if (isLoading) return <Spin />;
  if (error) return <Button onClick={() => void mutate()}>{t('common.retry')}</Button>;
  if (!data?.length) return <Button onClick={onReview}>{t('common.activity.reviewChat')}</Button>;
  return (
    <>
      {data.map((request) => {
        const message = buildPendingConfirmationMessage(id, request);
        return (
          <React.Fragment key={message.id}>
            {heading?.(message.type === 'ask')}
            {message.type === 'ask' ? (
              <>
                <MessageQuestion message={message} />
                {scope}
              </>
            ) : (
              <MessagePermission message={message} scope={scope} />
            )}
          </React.Fragment>
        );
      })}
    </>
  );
}
