import type { SpeechToTextConfig } from '@/common/types/provider/speech';
import type { IMcpServer, TProviderWithModel } from '@/common/config/storage';

export type GoogleClientSetting = {
  proxy?: string;
};

export type ImageGenerationModelSetting = TProviderWithModel & {
  switch?: boolean;
};

export type ClientBusinessSettingMap = {
  /** Sidebar project labels keyed by their full workspace path; never rename folders. */
  'workspace.projectNames': Record<string, string> | undefined;
  /** Projects added from the sidebar "+" (full workspace paths), shown even before their first chat. */
  'workspace.projects': Array<{ workspace: string; added_at: number }> | undefined;
  /** Pinned sidebar projects (full workspace paths), in the order shown under Pinned. */
  'workspace.pinnedProjects': string[] | undefined;
  /** Saved sidebar order of projects (full workspace paths). Activity never reorders it; only the user does. */
  'workspace.projectOrder': string[] | undefined;
  'google.config': GoogleClientSetting;
  /** When first-run onboarding was finished or skipped (Unix ms); unset shows it again on a fresh install. */
  'onboarding.completedAt': number | undefined;
  'mcp.config': IMcpServer[] | undefined;
  'tools.imageGenerationModel': ImageGenerationModelSetting | undefined;
  'tools.speechToText': SpeechToTextConfig | undefined;
  'acp.promptTimeout': number | undefined;
  'acp.agentIdleTimeout': number | undefined;
  /**
   * Preview size ceiling for text-like files, **in whole megabytes**.
   *
   * Stored in MB rather than bytes because that is the unit the settings field
   * presents; the byte conversion belongs to the one place that compares against a
   * file size (`resolvePreviewPayload`). Keeping the stored unit and the displayed
   * unit identical means a value read back from storage never has to be
   * reinterpreted.
   *
   * `undefined` means "never configured" and falls back to the built-in default —
   * distinct from any number the user could enter.
   */
  'preview.textSizeLimitMb': number | undefined;
};

export type ClientBusinessSettingKey = keyof ClientBusinessSettingMap;
