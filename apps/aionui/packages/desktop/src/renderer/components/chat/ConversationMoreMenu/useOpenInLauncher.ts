/** Launch a host application on the conversation's folder or a file in it, and report the outcome. */
import { Message } from '@arco-design/web-react';
import { useCallback } from 'react';
import { useTranslation } from 'react-i18next';
import useSWR from 'swr';
import { isElectronDesktop } from '@/renderer/utils/platform';
import { OPEN_IN_APPS_KEY, OPEN_IN_APP_NAMES, fetchOpenInApps, nameableApps, openInApp } from './openInApps';

/**
 * Report that an application opened. A desktop window on the host itself needs no
 * qualifier; a phone or remote browser is told the app opened on the Mac mini.
 */
export const openedMessageKey = (onHostWindow: boolean): string =>
  onHostWindow ? 'conversation.moreMenu.opened' : 'conversation.moreMenu.openedOnHost';

/** Installed host applications, fetched once per page while `enabled`. */
export const useInstalledOpenInApps = (enabled: boolean): { installed: string[]; isLoading: boolean } => {
  const { data, isLoading } = useSWR(enabled ? OPEN_IN_APPS_KEY : null, fetchOpenInApps, {
    revalidateOnFocus: false,
    shouldRetryOnError: false,
  });
  return { installed: nameableApps(data), isLoading };
};

/** `launch(appId, path?)` opens the conversation's workspace (or a path inside it) and toasts the result. */
export const useOpenInLauncher = (conversationId: string | undefined) => {
  const { t } = useTranslation();
  return useCallback(
    async (appId: string, path?: string): Promise<void> => {
      if (!conversationId) return;
      const app = OPEN_IN_APP_NAMES[appId] ?? appId;
      try {
        await openInApp(conversationId, appId, path);
        Message.success(t(openedMessageKey(isElectronDesktop()), { app }));
      } catch {
        Message.error(t('conversation.moreMenu.openFailed', { app }));
      }
    },
    [conversationId, t]
  );
};
