import { useCallback } from 'react';
import { useTranslation } from 'react-i18next';
import type { ShortcutsT } from './feedback';

const camel = (key: string): string => key.replace(/-([a-z])/g, (_match, letter: string) => letter.toUpperCase());

/** `t` bound to the `shortcuts` i18n module, taking the kebab-case keys the ported components use. */
export function useShortcutsT(): ShortcutsT {
  const { t } = useTranslation();
  return useCallback((key, params) => t(`shortcuts.${camel(key)}`, params as Record<string, string>) as string, [t]);
}
