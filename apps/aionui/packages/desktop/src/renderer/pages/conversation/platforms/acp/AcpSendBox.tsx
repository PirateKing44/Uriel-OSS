import { ipcBridge } from '@/common';
import type { IConversationMcpStatus } from '@/common/config/storage';
import { isBackendHttpError } from '@/common/adapter/httpBridge';
import { isSideQuestionSupported } from '@/common/chat/sideQuestion';
import { parseError, uuid } from '@/common/utils';
import AgentModeSelector from '@/renderer/components/agent/AgentModeSelector';
import ContextUsageIndicator from '@/renderer/components/agent/ContextUsageIndicator';
import CommandQueuePanel from '@/renderer/components/chat/CommandQueuePanel';
import MobileActionSheet, {
  type MobileActionSheetEntry,
  type MobileActionSheetOption,
  useAttachEntry,
} from '@/renderer/components/chat/MobileActionSheet';
import SendBox from '@/renderer/components/chat/SendBox';
import ThoughtDisplay from '@/renderer/components/chat/ThoughtDisplay';
import FileAttachButton from '@/renderer/components/media/FileAttachButton';
import { audioExts, getFileExtension, imageExts } from '@/renderer/services/FileService';
import FilePreview from '@/renderer/components/media/FilePreview';
import HorizontalFileList from '@/renderer/components/media/HorizontalFileList';
import { classifyConfigSetError, useAcpConfigOptions } from '@/renderer/hooks/agent/useAcpConfigOptions';
import { useAcpModelInfo } from '@/renderer/hooks/agent/useAcpModelInfo';
import { useAutoTitle } from '@/renderer/hooks/chat/useAutoTitle';
import { getSendBoxDraftHook, type FileOrFolderItem } from '@/renderer/hooks/chat/useSendBoxDraft';
import { createSetUploadFile, useSendBoxFiles } from '@/renderer/hooks/chat/useSendBoxFiles';
import { useConversationContextSafe } from '@/renderer/hooks/context/ConversationContext';
import { useLayoutContext } from '@/renderer/hooks/context/LayoutContext';
import { useOpenFileSelector } from '@/renderer/hooks/file/useOpenFileSelector';
import { useLatestRef } from '@/renderer/hooks/ui/useLatestRef';
import { useAddOrUpdateMessage, useMessageList } from '@/renderer/pages/conversation/Messages/hooks';
import {
  CONTINUE_REQUEST_TEXT,
  endsWithContinuableFailure,
} from '@/renderer/pages/conversation/Messages/failures/failureKinds';
import {
  useConversationCommandQueue,
  type ConversationCommandQueueItem,
} from '@/renderer/pages/conversation/platforms/useConversationCommandQueue';
import { usePreviewContext } from '@/renderer/pages/conversation/Preview';
import { useConversationRuntimeView } from '@/renderer/pages/conversation/runtime/useConversationRuntimeView';
import { getConversationRuntimeWorkspaceErrorMessage } from '@/renderer/pages/conversation/utils/conversationCreateError';
import { getChatSurfaceWidthClass } from '@/renderer/pages/conversation/utils/chatSurfaceWidth';
import { useTeamPermission } from '@/renderer/pages/team/hooks/TeamPermissionContext';
import type { TeamSendBoxRuntime } from '@/renderer/pages/team/components/teamSendRuntime';
import { allSupportedExts } from '@/renderer/services/FileService';
import { iconColors } from '@/renderer/styles/colors';
import type { SessionRef } from '@/common/adapter/ipcBridge';
import ComposerHeader from '@/renderer/components/chat/SendBox/ComposerHeader';
import { useCrossSessionMessageEnabled } from '@/renderer/hooks/chat/useCrossSessionMessageEnabled';
import { emitter, useAddEventListener } from '@/renderer/utils/emitter';
import { localSelectionItems, mergeFileSelectionItems } from '@/renderer/utils/file/fileSelection';
import { collectChatFileRefs, splitChatFileRefs } from '@/renderer/utils/file/messageFiles';
import { chatFileRefKey, type ChatFileRef } from '@/common/types/chatFile';
import { Button, Dropdown, Menu, Message, Tag } from '@arco-design/web-react';
import { Brain, Lightning, MagicHat, Quote, Redo, Shield } from '@icon-park/react';
import React, { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { useTranslation } from 'react-i18next';
import { classifyConversationBusyError } from '../conversationBusyError';
import { SubmissionKeys } from '@/renderer/components/chat/SendBox/submit/submissionKeys';
import { installStopShortcut } from '@/renderer/components/chat/SendBox/submit/stopShortcut';
import type { InputSubmitMode } from '@/renderer/components/chat/SendBox/submit/types';
import { buildSendFailureError } from './buildSendFailureError';
import { useAcpInitialMessage } from './useAcpInitialMessage';
import type { UseAcpMessageReturn } from './useAcpMessage';

const configErrorMessageKey = (error: unknown) => {
  const errorKind = classifyConfigSetError(error);
  if (errorKind === 'command_ack') return 'agent.config.commandAck';
  if (errorKind === 'confirmation_timeout') return 'agent.config.timeout';
  if (errorKind === 'config_update_in_progress') return 'agent.config.busy';
  return 'agent.config.failed';
};

const useAcpSendBoxDraft = getSendBoxDraftHook('acp', {
  _type: 'acp',
  atPath: [],
  content: '',
  uploadFile: [],
});

const EMPTY_AT_PATH: Array<string | FileOrFolderItem> = [];
const EMPTY_UPLOAD_FILES: string[] = [];

type CalloutKind = 'note' | 'important' | 'warning';

const calloutKinds: CalloutKind[] = ['note', 'important', 'warning'];

const useSendBoxDraft = (conversation_id: string) => {
  const { data, mutate } = useAcpSendBoxDraft(conversation_id);
  const atPath = data?.atPath ?? EMPTY_AT_PATH;
  const uploadFile = data?.uploadFile ?? EMPTY_UPLOAD_FILES;
  const content = data?.content ?? '';

  const setAtPath = useCallback(
    (nextAtPath: Array<string | FileOrFolderItem>) => {
      mutate((prev) => ({ ...prev, atPath: nextAtPath }));
    },
    [data, mutate]
  );

  const setUploadFile = createSetUploadFile(mutate, data);

  const setContent = useCallback(
    (nextContent: string) => {
      mutate((prev) => ({ ...prev, content: nextContent }));
    },
    [data, mutate]
  );

  return {
    atPath,
    uploadFile,
    setAtPath,
    setUploadFile,
    content,
    setContent,
  };
};

const AcpSendBox: React.FC<{
  conversation_id: string;
  backend: string;
  session_mode?: string;
  agent_name?: string;
  modelSelector?: React.ReactNode;
  messageState: UseAcpMessageReturn;
  teamSendMessage?: (payload: { input: string; files: ChatFileRef[] }) => Promise<void>;
  teamRuntime?: TeamSendBoxRuntime;
}> = ({
  conversation_id,
  backend,
  session_mode,
  agent_name,
  modelSelector,
  messageState,
  teamSendMessage,
  teamRuntime,
}) => {
  const {
    aiProcessing,
    setAiProcessing,
    turnStartedAtMs,
    resetState,
    hasThinkingMessage,
    slashCommands,
    tokenUsage,
    context_limit,
  } = messageState;
  const { t } = useTranslation();
  const teamPermission = useTeamPermission();
  // In team mode, all agents show the permission mode selector (members don't propagate)
  const showModeSelector = true;
  const isLeaderInTeam = teamPermission && conversation_id === teamPermission.leaderConversationId;
  const { checkAndUpdateTitle } = useAutoTitle();
  const { atPath, uploadFile, setAtPath, setUploadFile, content, setContent } = useSendBoxDraft(conversation_id);
  const layout = useLayoutContext();
  const isMobile = Boolean(layout?.isMobile);
  const conversationContext = useConversationContextSafe();
  const loadedSkills = conversationContext?.loadedSkills ?? [];
  const loadedMcpStatuses =
    conversationContext?.loadedMcpStatuses ??
    (conversationContext?.loadedMcpServers ?? []).map<IConversationMcpStatus>((name) => ({
      id: name,
      name,
      status: 'loaded',
    }));
  const promptCapability = conversationContext?.promptCapability;
  // Hint shown on a media chip when the agent takes no native image/audio
  // blocks — the attachment then reaches it as a file path. SVG is never
  // sent natively (vision APIs reject it), so it always hints like a path.
  const mediaPathHintFor = useCallback(
    (path: string): string | undefined => {
      const ext = getFileExtension(path).toLowerCase();
      const isNativeImage = ext !== '.svg' && imageExts.includes(ext);
      const isNativeAudio = audioExts.includes(ext);
      if (!isNativeImage && !isNativeAudio) return undefined;
      const supported = isNativeImage ? promptCapability?.image : promptCapability?.audio;
      if (supported) return undefined;
      return t('conversation.sendbox.mediaPathFallback', {
        defaultValue: 'This agent has no native support for this file type; it will be sent as a file path.',
      });
    },
    [promptCapability, t]
  );
  const [isMobileSheetOpen, setIsMobileSheetOpen] = useState(false);
  const [currentMode, setCurrentMode] = useState<string | undefined>(session_mode);
  const prepareRuntimeConfig = useCallback(async () => {
    if (teamPermission) return;
  }, [teamPermission]);
  const runtimeConfig = useAcpConfigOptions({
    conversation_id,
    prepareRuntime: prepareRuntimeConfig,
    prepareSetRuntime: teamPermission?.warmupSession,
    configOptionsPort: teamPermission?.configOptionsPort,
    enabled: true,
  });
  const runtimeMode = runtimeConfig.mode;
  const runtimeThoughtLevel = runtimeConfig.thoughtLevel;
  const handleThoughtLevelSetOption = useCallback(
    async (optionId: string, value: string) => runtimeConfig.setConfigOption(optionId, value),
    [runtimeConfig]
  );

  // Drive the mobile sheet's model entry off the same source AcpModelSelector uses
  const {
    model_info,
    canSwitch: canSwitchModel,
    selectModel,
  } = useAcpModelInfo({
    conversation_id,
    backend,
    prepareRuntime: prepareRuntimeConfig,
    prepareSetRuntime: teamPermission?.warmupSession,
    configOptionsPort: teamPermission?.configOptionsPort,
    enabled: isMobile,
    onSelectModelSuccess: () => Message.success(t('agent.model.switchSuccess')),
    onSelectModelFailed: (_modelId, error) => Message.error(t(configErrorMessageKey(error))),
  });
  useEffect(() => {
    if (!runtimeMode?.currentValue) return;
    setCurrentMode(runtimeMode.currentValue);
  }, [runtimeMode?.currentValue]);

  const handleSheetModeChange = useCallback(
    async (mode: string) => {
      if (!runtimeMode || mode === runtimeMode.currentValue) return;
      try {
        await runtimeConfig.setConfigOption(runtimeMode.id, mode);
        setCurrentMode(mode);
        if (isLeaderInTeam) teamPermission?.propagateMode?.(mode);
        Message.success(t('agentMode.switchSuccess'));
      } catch (error) {
        console.error('[AcpSendBox] Failed to switch mode via sheet:', error);
        Message.error(t(configErrorMessageKey(error)));
      }
    },
    [isLeaderInTeam, runtimeConfig, runtimeMode, t, teamPermission]
  );

  const handleContentChange = useCallback(
    (val: string) => {
      setContent(val);
    },
    [setContent]
  );
  const insertCallout = useCallback(
    (kind: CalloutKind) => {
      // Markdown blockquotes travel through every Uriel client, Hermes, exports,
      // and remote sessions. The bold label keeps the intent visible on clients
      // that do not yet have a dedicated callout renderer.
      const label = t(`conversation.callout.${kind}`);
      const block = `> **${label}**\n> `;
      setContent(content.trim().length > 0 ? `${content.trimEnd()}\n\n${block}` : block);
    },
    [content, setContent, t]
  );
  const { setSendBoxHandler } = usePreviewContext();

  // Use useLatestRef to keep latest setters to avoid re-registering handler
  const setContentRef = useLatestRef(setContent);
  const contentRef = useLatestRef(content);
  const atPathRef = useLatestRef(atPath);

  const addOrUpdateMessage = useAddOrUpdateMessage(); // Move this here so it's available in useEffect
  const addOrUpdateMessageRef = useLatestRef(addOrUpdateMessage);
  const runtimeView = useConversationRuntimeView(conversation_id);
  const { markSendStarted, markSendAccepted, markSendFailed, supportsMidturnDelivery } = runtimeView;

  // Shared file handling logic
  const { handleFilesAdded, clearFiles } = useSendBoxFiles({
    atPath,
    uploadFile,
    setAtPath,
    setUploadFile,
  });
  const commandQueueRuntimeGate = teamRuntime?.runtimeGate ?? {
    hydrated: runtimeView.hydrated,
    canSendMessage: runtimeView.canSendMessage,
    isProcessing: runtimeView.isProcessing,
  };
  const isCancelling = runtimeView.state === 'cancelling';
  const isBusy = isCancelling || commandQueueRuntimeGate.isProcessing || !commandQueueRuntimeGate.canSendMessage;

  // Register handler for adding text from preview panel to sendbox
  useEffect(() => {
    const handler = (text: string) => {
      // If there's existing content, add newline and new text; otherwise just set the text
      const new_content = content ? `${content}\n${text}` : text;
      setContentRef.current(new_content);
    };
    setSendBoxHandler(handler);
  }, [setSendBoxHandler, content]);

  // Listen for sendbox.fill event to append text to sendbox
  useAddEventListener(
    'sendbox.fill',
    (text: string) => {
      const prev = contentRef.current;
      setContentRef.current(prev ? `${prev}${text}` : text);
    },
    []
  );

  // Check for and send initial message from guid page
  useAcpInitialMessage({
    conversation_id: conversation_id,
    backend,
    setAiProcessing,
    resetState,
    markSendStarted,
    markSendAccepted,
    markSendFailed,
    checkAndUpdateTitle,
    addOrUpdateMessage: addOrUpdateMessageRef.current,
  });

  const submissionKeys = useMemo(() => new SubmissionKeys(() => uuid(36)), [conversation_id]);

  const executeCommand = useCallback(
    async ({ input, files, sessions }: Pick<ConversationCommandQueueItem, 'input' | 'files' | 'sessions'>) => {
      // Plain user text; the backend resolves each ChatFileRef and injects the
      // [[AION_FILES]] marker at the send edge (no front-end path/marker building).
      try {
        if (teamPermission) await teamPermission.warmupSession();
        void checkAndUpdateTitle(conversation_id, input);
        if (teamSendMessage) {
          await teamSendMessage({ input, files });
          emitter.emit('chat.history.refresh');
          if (files.length > 0) {
            emitter.emit('acp.workspace.refresh');
          }
          return;
        }

        markSendStarted();
        setAiProcessing(true);
        // D3: one Idempotency-Key per payload; reused only when a retry follows
        // an unanswered request, so the host never delivers it twice.
        const idempotencyKey = submissionKeys.begin({ input, files, sessions });
        let result: Awaited<ReturnType<typeof ipcBridge.acpConversation.sendMessage.invoke>>;
        try {
          result = await ipcBridge.acpConversation.sendMessage.invoke({
            input,
            conversation_id,
            files,
            // `@@` references. Dropping this here is a silent failure: the agent
            // simply never receives the session block.
            sessions,
            idempotency_key: idempotencyKey,
          });
        } catch (sendError: unknown) {
          submissionKeys.settle({ ok: false, error: sendError });
          throw sendError;
        }
        submissionKeys.settle({ ok: true });
        markSendAccepted(result.turn_id, result.runtime, result.msg_id);
        emitter.emit('chat.history.refresh');
      } catch (error: unknown) {
        const errorMsg =
          getConversationRuntimeWorkspaceErrorMessage(error, t) || parseError(error) || t('common.unknownError');
        const busyError = classifyConversationBusyError(error);
        if (busyError) {
          markSendFailed({
            kind: 'busy_conflict',
            reason: errorMsg,
            busyKind: busyError.kind,
            status: busyError.status,
            code: busyError.code,
          });
          throw error;
        }

        markSendFailed({ kind: 'ordinary', reason: errorMsg });

        // Archived conversation (e.g. legacy Gemini). Backend signals this
        // via HTTP 410 + code='CONVERSATION_ARCHIVED' — identified by code,
        // not by substring matching.
        if (isBackendHttpError(error) && error.code === 'CONVERSATION_ARCHIVED') {
          Message.error({
            content: error.backendMessage || errorMsg,
            duration: 6000,
          });
          setAiProcessing(false);
          throw error;
        }

        const isAuthError =
          errorMsg.includes('[ACP-AUTH-') ||
          errorMsg.includes('authentication failed') ||
          errorMsg.includes('认证失败');
        if (isAuthError) {
          const errorMessage = {
            id: uuid(),
            msg_id: uuid(),
            turn_id: '',
            conversation_id,
            type: 'error',
            data: t('acp.auth.failed', {
              backend,
              error: errorMsg,
              defaultValue: `${backend} authentication failed:

{{error}}

Please check your local CLI tool authentication status`,
            }),
          };

          ipcBridge.acpConversation.responseStream.emit(errorMessage);
        } else {
          addOrUpdateMessageRef.current(
            {
              id: uuid(),
              msg_id: uuid(),
              type: 'tips',
              position: 'center',
              conversation_id,
              created_at: Date.now(),
              content: {
                content: errorMsg,
                type: 'error',
                error: buildSendFailureError(error, errorMsg),
              },
            },
            true
          );
        }

        resetState();
        setAiProcessing(false);
        throw error;
      }

      if (files.length > 0) {
        emitter.emit('acp.workspace.refresh');
      }
    },
    [
      backend,
      checkAndUpdateTitle,
      conversation_id,
      markSendAccepted,
      markSendFailed,
      markSendStarted,
      resetState,
      setAiProcessing,
      submissionKeys,
      t,
      teamPermission,
      teamSendMessage,
    ]
  );

  const {
    items: queuedCommands,
    mode: queueMode,
    isInteractionLocked: isQueueInteractionLocked,
    enqueue,
    remove,
    prioritize,
    clear,
    reorder,
    toggleMode,
    lockInteraction,
    unlockInteraction,
    resetActiveExecution,
  } = useConversationCommandQueue({
    conversation_id: conversation_id,
    // The queue (panel, runner, auto-send) is always live: backends that can
    // deliver mid-turn (supports_midturn_delivery) still need a working
    // enqueue for the explicit "add to queue" entry, and queued items must
    // keep auto-sending once their turn arrives, same as non-supporting
    // backends. What changed is who can trigger enqueue implicitly — see
    // onSendHandler below.
    enabled: true,
    isBusy,
    runtimeGate: commandQueueRuntimeGate,
    onExecute: executeCommand,
  });

  // `@@` session references the user picked. Declared before the handlers that
  // read it — every send path has to both forward and release it.
  const [selectedSessions, setSelectedSessions] = useState<SessionRef[]>([]);
  const { enabled: crossSessionEnabled } = useCrossSessionMessageEnabled();

  // Supporting agents (mid-turn delivery) send immediately, busy or not.
  // Non-supporting agents can no longer send while the agent is replying —
  // that path is hard-blocked with a toast; the only way to queue a message
  // while busy is the explicit "add to queue" entry (handleAddToQueue below).
  const onSendHandler = async (message: string): Promise<void | false> => {
    if (!supportsMidturnDelivery && isBusy) {
      Message.warning(
        t('conversation.commandQueue.midturnBlocked', {
          defaultValue:
            'This agent is still working, so the message can’t be sent directly. Save it to Draft box and send it later.',
        })
      );
      return false;
    }

    const allFiles = collectChatFileRefs(uploadFile, atPath);
    const sessions = selectedSessions.length > 0 ? selectedSessions : undefined;
    // D3: a refused or failed send throws out of here and keeps the draft AND
    // its attachments; they are released only once the host accepted it.
    await executeCommand({ input: message, files: allFiles, sessions });
    releaseAttachments();
  };

  const releaseAttachments = (): void => {
    clearFiles();
    setSelectedSessions([]);
    emitter.emit('acp.selected.file.clear');
  };

  // D4: after a continuable failure, an empty composer offers a one-click "continue".
  const messageList = useMessageList();
  const canContinue = !isBusy && !teamSendMessage && content.trim() === '' && endsWithContinuableFailure(messageList);
  const handleContinue = () => {
    void executeCommand({ input: CONTINUE_REQUEST_TEXT, files: [], sessions: undefined });
  };

  const [interrupting, setInterrupting] = useState(false);
  const handleInterruptSend = async () => {
    if (!teamRuntime?.onInterruptSend || !content.trim() || interrupting) return;
    const files = collectChatFileRefs(uploadFile, atPath);
    const input = content;
    setContent('');
    clearFiles();
    // `onInterruptSend` is the TEAM interrupt path, and `@@` is disabled in team
    // conversations (`isTeamConversation` below), so `selectedSessions` is
    // always empty here. Cleared anyway so the state cannot leak if that
    // relationship ever changes.
    setSelectedSessions([]);
    emitter.emit('acp.selected.file.clear');
    setInterrupting(true);
    try {
      await teamRuntime.onInterruptSend({ input, files });
    } finally {
      setInterrupting(false);
    }
  };

  // Explicit "add to queue" entry — visibility is keyed only to the user's
  // own input (non-empty draft), never to the agent's busy/replying state:
  // tying it to that racy, async signal made the entry appear/disappear
  // unpredictably. Clicking while idle is semantically fine — the queue's own
  // mode governs (auto drains immediately, manual holds). Shown for both
  // supporting and non-supporting backends. Clears the draft the same way a
  // send would.
  const canQueueCurrentDraft = content.trim().length > 0;
  const handleAddToQueue = useCallback(() => {
    const allFiles = collectChatFileRefs(uploadFile, atPath);
    // `@@` references must ride along, and must be released from the send box
    // the same way the draft text is — otherwise they leak into whatever the
    // user sends next.
    enqueue({ input: content, files: allFiles, sessions: selectedSessions.length > 0 ? selectedSessions : undefined });
    setContent('');
    clearFiles();
    setSelectedSessions([]);
    emitter.emit('acp.selected.file.clear');
  }, [atPath, clearFiles, content, enqueue, selectedSessions, setContent, uploadFile]);

  const handleEditQueuedCommand = useCallback(
    (item: ConversationCommandQueueItem) => {
      remove(item.id);
      setContent(item.input);
      // Restore upload refs → uploadFile paths, project refs → atPath items.
      const { uploadFiles, atPath: restoredAtPath } = splitChatFileRefs(item.files);
      setUploadFile(uploadFiles);
      setAtPath(restoredAtPath);
      emitter.emit('acp.selected.file.clear');
    },
    [remove, setAtPath, setContent, setUploadFile]
  );

  const appendSelectedFiles = useCallback(
    (files: string[]) => {
      // "Add files" picks a file from the backend machine's own filesystem
      // (native dialog / server-fs browse) — an absolute backend path. Send it
      // as a `local` ref (via the atPath lane, external-owned), NOT an `upload`
      // ref: the raw path is not under the managed upload dir and would be
      // rejected. Merge into this box's atPath only (no cross-column emit).
      const merged = mergeFileSelectionItems(atPathRef.current, localSelectionItems(files));
      if (merged !== atPathRef.current) setAtPath(merged as Array<string | FileOrFolderItem>);
    },
    [setAtPath]
  );
  const { openFileSelector, onSlashBuiltinCommand } = useOpenFileSelector({
    onFilesSelected: appendSelectedFiles,
  });

  const { entries: attachEntries, hiddenFileInput: attachHiddenInput } = useAttachEntry({
    openFileSelector,
    onLocalFilesAdded: handleFilesAdded,
  });

  const sheetEntries = useMemo<MobileActionSheetEntry[]>(() => {
    if (!isMobile) return [];

    const availableModes =
      runtimeMode?.options.map((item) => ({
        value: item.value,
        label: item.label,
        description: item.description ?? undefined,
      })) ?? [];
    const modeOptions: MobileActionSheetOption[] = availableModes.map((mode) => ({
      key: mode.value,
      label: t(`agentMode.${mode.value}`, { defaultValue: mode.label }),
      description: mode.description,
      active: (runtimeMode?.currentValue ?? currentMode) === mode.value,
    }));

    const modelOptions: MobileActionSheetOption[] = canSwitchModel
      ? (model_info?.available_models ?? []).map((model) => ({
          key: model.id,
          label: model.label || model.id,
          description: model.description,
          active: model_info?.current_model_id === model.id,
        }))
      : [];

    const currentModelLabel =
      model_info?.current_model_label || model_info?.current_model_id || t('conversation.welcome.useCliModel');
    const currentModeLabel =
      modeOptions.find((opt) => opt.active)?.label ?? t('agentMode.default', { defaultValue: 'Default' });

    const entries: MobileActionSheetEntry[] = [];

    // Model entry: only when the agent exposes a switchable list. Otherwise
    // (Codex with no list, no info) skip — exposing a no-op row would be noise.
    if (modelOptions.length > 0) {
      entries.push({
        key: 'model',
        icon: <Brain theme='outline' size='16' />,
        label: t('common.model', { defaultValue: 'Model' }),
        meta: currentModelLabel,
        submenu: {
          title: t('common.model', { defaultValue: 'Model' }),
          options: modelOptions,
          onSelect: (id) => selectModel(id),
        },
      });
    }

    if (runtimeThoughtLevel) {
      entries.push({
        key: 'thought-level',
        icon: <Brain theme='outline' size='16' />,
        label: t('agent.thoughtLevel.label'),
        meta:
          runtimeThoughtLevel.options.find((item) => item.value === runtimeThoughtLevel.currentValue)?.label ||
          runtimeThoughtLevel.currentValue ||
          '',
        submenu: {
          title: t('agent.thoughtLevel.label'),
          options: runtimeThoughtLevel.options.map((item) => ({
            key: item.value,
            label: item.label,
            description: item.description ?? undefined,
            active: runtimeThoughtLevel.currentValue === item.value,
          })),
          onSelect: (value) => {
            void handleThoughtLevelSetOption(runtimeThoughtLevel.id, value)
              .then(() => Message.success(t('agent.thoughtLevel.switchSuccess')))
              .catch((error) => Message.error(t(configErrorMessageKey(error))));
          },
        },
      });
    }

    if (modeOptions.length > 0) {
      entries.push({
        key: 'permission',
        icon: <Shield theme='outline' size='16' />,
        label: t('agentMode.permission', { defaultValue: 'Permission' }),
        meta: currentModeLabel,
        submenu: {
          title: t('agentMode.permission', { defaultValue: 'Permission' }),
          options: modeOptions,
          onSelect: (key) => void handleSheetModeChange(key),
        },
      });
    }

    entries.push({
      key: 'callout',
      icon: <Brain theme='outline' size='16' />,
      label: t('conversation.callout.insert'),
      submenu: {
        title: t('conversation.callout.insert'),
        options: calloutKinds.map((kind) => ({
          key: kind,
          label: t(`conversation.callout.${kind}`),
        })),
        onSelect: (kind) => insertCallout(kind as CalloutKind),
      },
    });

    attachEntries.forEach((entry, idx) => {
      entries.push({
        ...entry,
        dividerBefore: idx === 0 ? entries.length > 0 : false,
      });
    });

    if (loadedSkills.length > 0) {
      const skillOptions: MobileActionSheetOption[] = loadedSkills.map((name) => ({
        key: name,
        label: `/${name}`,
      }));
      entries.push({
        key: 'skills',
        icon: <MagicHat theme='outline' size='16' />,
        label: t('common.selectedSkills', { defaultValue: 'Selected skills' }),
        variant: 'muted',
        submenu: {
          title: t('common.selectedSkills', { defaultValue: 'Selected skills' }),
          selectable: false,
          options: skillOptions,
          onSelect: (name) => {
            setContent(`/${name} `);
          },
        },
      });
    }

    if (loadedMcpStatuses.length > 0) {
      const mcpOptions: MobileActionSheetOption[] = loadedMcpStatuses.map((item) => ({
        key: item.id,
        label: item.name,
        description:
          item.status === 'loaded'
            ? undefined
            : item.reason
              ? `${t(`conversation.mcp.status.${item.status}` as const)} · ${item.reason}`
              : t(`conversation.mcp.status.${item.status}` as const),
      }));
      entries.push({
        key: 'mcp',
        icon: <Shield theme='outline' size='16' />,
        label: t('conversation.mcp.selected', { defaultValue: 'Selected MCP' }),
        variant: 'muted',
        submenu: {
          title: t('conversation.mcp.selected', { defaultValue: 'Selected MCP' }),
          selectable: false,
          options: mcpOptions,
          onSelect: () => undefined,
        },
      });
    }

    return entries;
  }, [
    attachEntries,
    canSwitchModel,
    currentMode,
    handleSheetModeChange,
    handleThoughtLevelSetOption,
    isMobile,
    loadedMcpStatuses,
    loadedSkills,
    model_info,
    runtimeMode,
    runtimeThoughtLevel,
    selectModel,
    setContent,
    insertCallout,
    t,
  ]);

  // Accept file-selection events only when targeted at this conversation (or
  // untargeted); on the multi-column team route this stops same-type peers from
  // receiving each other's selections. See emitter EventTypes comment.
  useAddEventListener(
    'acp.selected.file',
    (items: Array<string | FileOrFolderItem>, targetConversationId: string | undefined) => {
      if (targetConversationId === undefined || targetConversationId === conversation_id) setAtPath(items);
    },
    [conversation_id, setAtPath]
  );
  useAddEventListener(
    'acp.selected.file.append',
    (selectedItems: Array<string | FileOrFolderItem>, targetConversationId: string | undefined) => {
      if (targetConversationId !== undefined && targetConversationId !== conversation_id) return;
      const merged = mergeFileSelectionItems(atPathRef.current, selectedItems);
      if (merged !== atPathRef.current) {
        setAtPath(merged as Array<string | FileOrFolderItem>);
      }
    },
    [conversation_id, setAtPath]
  );

  // Stop conversation handler
  const handleStop = async (): Promise<void> => {
    // Cancelling is best-effort: swallow errors (e.g. backend WS not yet
    // connected → 409) so they don't bubble up as unhandled rejections.
    // UI state is still reset via finally.
    const turnId = runtimeView.activeTurnId;
    if (!turnId) {
      resetState();
      resetActiveExecution('stop');
      return;
    }
    runtimeView.markStopRequested(turnId);
    try {
      const result = await ipcBridge.conversation.stop.invoke({ conversation_id, turn_id: turnId });
      runtimeView.markStopAcknowledged(turnId, result.runtime);
    } catch (error) {
      console.warn('[AcpSendBox] stop request failed', error);
      runtimeView.resetLocalGate('stop_failed');
    } finally {
      resetState();
      resetActiveExecution('stop');
    }
  };
  const effectiveHandleStop = teamRuntime?.onStop ?? handleStop;
  const handleSendNowQueued = useCallback(
    async (item: ConversationCommandQueueItem) => {
      if (supportsMidturnDelivery) {
        // Supporting agents can deliver directly into the running turn — no
        // need to stop/restart. Remove the item BEFORE executing (rather than
        // after success) so the queue's own auto-drain effect can never
        // double-pick it: send-now can be clicked while the turn is still
        // busy (isProcessing → canExecute stays false, drain naturally
        // skips) or while idle (canExecute true, drain WOULD race to dequeue
        // the same front-of-queue item concurrently with this manual send).
        // Removing first closes that race in both cases.
        remove(item.id);
        try {
          await executeCommand({ input: item.input, files: item.files, sessions: item.sessions });
        } catch {
          // executeCommand already surfaces the failure (busy-conflict toast,
          // error message card, etc.) via its own catch path — don't show a
          // second one. Restore the user's content instead of dropping it:
          // enqueue appends to the end, so promote it back to the front to
          // match "send now" intent (it was already next in line).
          const restored = enqueue({ input: item.input, files: item.files, sessions: item.sessions });
          if (restored) prioritize(restored.id);
        }
        return;
      }

      // Stop the current reply (best-effort), then promote the chosen command
      // to the front of the queue in auto mode.  The drain effect will fire it
      // once the execution gate shows canExecute — avoiding the 409 race that
      // occurs when sendNow() calls onExecute() directly before the backend
      // has finished processing the stop.
      await effectiveHandleStop();
      prioritize(item.id);
    },
    [effectiveHandleStop, enqueue, executeCommand, prioritize, remove, supportsMidturnDelivery]
  );

  // D2: busy-state submit. Queue holds the message behind the running turn and
  // sends it when the turn ends. Steer interrupts the turn, then sends it
  // (Claude Code has no mid-turn injection); agents with native mid-turn
  // delivery receive it directly.
  const submitWhileBusy = async (message: string, mode: InputSubmitMode): Promise<void | false> => {
    const allFiles = collectChatFileRefs(uploadFile, atPath);
    const sessions = selectedSessions.length > 0 ? selectedSessions : undefined;
    // A follow-up can be queued with Enter, then explicitly steered while
    // this turn is still running. Promote one identical auto-send entry by
    // id so it cannot fire again. Never consume saved manual drafts.
    if (mode === 'steer' && queueMode === 'auto') {
      const queued = queuedCommands.find(
        (item) =>
          item.input === message &&
          item.files.length === allFiles.length &&
          item.files.every((file, index) => chatFileRefKey(file) === chatFileRefKey(allFiles[index])) &&
          (item.sessions?.length ?? 0) === (sessions?.length ?? 0) &&
          (item.sessions ?? []).every((session, index) => session.id === sessions?.[index].id)
      );
      if (queued) {
        await handleSendNowQueued(queued);
        releaseAttachments();
        return;
      }
    }
    if (mode === 'steer' && supportsMidturnDelivery) {
      await executeCommand({ input: message, files: allFiles, sessions });
      releaseAttachments();
      return;
    }
    const item = enqueue({ input: message, files: allFiles, sessions, autoSendWhenEmpty: true });
    if (!item) return false;
    releaseAttachments();
    if (mode === 'steer') await handleSendNowQueued(item);
  };

  // D2: Esc twice within 500 ms stops the running turn like the stop button.
  // Queued messages are kept (the queue lives apart from the turn). Focus in an
  // approval card is excluded by the shortcut itself.
  const composerRootRef = useRef<HTMLDivElement>(null);
  const stopTargetRef = useRef({
    turnId: runtimeView.activeTurnId,
    busy: isBusy && !isCancelling,
    stop: effectiveHandleStop,
  });
  stopTargetRef.current = {
    turnId: runtimeView.activeTurnId,
    busy: isBusy && !isCancelling,
    stop: effectiveHandleStop,
  };
  const stopGeneration = useMemo(() => ({}), [conversation_id]);
  useEffect(() => {
    const root = composerRootRef.current;
    if (!root) return;
    return installStopShortcut({
      root,
      resolveTarget: () => {
        const { turnId, busy, stop } = stopTargetRef.current;
        if (!busy || !turnId) return undefined;
        return {
          conversationId: conversation_id,
          turn: turnId,
          generation: stopGeneration,
          cancel: () => void stop(),
        };
      },
    });
  }, [conversation_id, stopGeneration]);

  const sendBoxWidthClass = getChatSurfaceWidthClass();

  return (
    <div ref={composerRootRef} className={`${sendBoxWidthClass} uriel-v3-composer flex flex-col mt-auto mb-16px`}>
      <ComposerHeader isMobile={isMobile} team={Boolean(teamRuntime)}>
        <CommandQueuePanel
          items={queuedCommands}
          mode={queueMode}
          isMobile={isMobile}
          interactionLocked={isQueueInteractionLocked}
          onInteractionLock={lockInteraction}
          onInteractionUnlock={unlockInteraction}
          onEdit={handleEditQueuedCommand}
          onSendNow={handleSendNowQueued}
          onToggleMode={toggleMode}
          onReorder={reorder}
          onRemove={remove}
          onClear={clear}
        />
        <ThoughtDisplay
          embedded
          running={teamRuntime?.loading ?? (aiProcessing && !hasThinkingMessage)}
          statusText={teamRuntime?.statusText}
          externalElapsedSource={Boolean(teamRuntime) || turnStartedAtMs != null}
          startedAtMs={teamRuntime ? (teamRuntime.startedAtMs ?? null) : turnStartedAtMs}
          onStop={effectiveHandleStop}
          onRetryStart={teamRuntime?.onRetryStart ? () => void teamRuntime.onRetryStart?.() : undefined}
        />
      </ComposerHeader>
      <SendBox
        onMobilePlusClick={isMobile ? () => setIsMobileSheetOpen(true) : undefined}
        value={content}
        onChange={handleContentChange}
        selectedWorkspaceItems={atPath}
        onSelectedWorkspaceItemsChange={(items) => {
          emitter.emit('acp.selected.file', items, conversation_id);
          setAtPath(items);
        }}
        selectedSessions={selectedSessions}
        onSelectedSessionsChange={setSelectedSessions}
        crossSessionEnabled={crossSessionEnabled}
        isTeamConversation={Boolean(teamRuntime)}
        loading={teamRuntime?.loading ?? isBusy}
        active={teamRuntime?.isActive}
        onFocused={teamRuntime?.onFocus}
        disabled={false}
        onBusySubmit={teamRuntime ? undefined : submitWhileBusy}
        sendDisabled={Boolean(teamRuntime) && !supportsMidturnDelivery && isBusy}
        sendDisabledTooltip={
          Boolean(teamRuntime) && !supportsMidturnDelivery && isBusy
            ? t('conversation.commandQueue.midturnBlockedSendHint', {
                defaultValue:
                  'The current agent is still working and cannot receive another message yet. Add it to Draft box instead.',
              })
            : undefined
        }
        bottomHint=''
        placeholder={t('acp.sendbox.placeholder', {
          backend: agent_name || backend,
          defaultValue: `Send message to {{backend}}...`,
        })}
        onStop={effectiveHandleStop}
        className='z-10 uriel-v3-sendbox'
        onFilesAdded={handleFilesAdded}
        hasPendingAttachments={uploadFile.length > 0 || atPath.length > 0}
        enableBtw={isSideQuestionSupported({ type: 'acp', backend })}
        supportedExts={allSupportedExts}
        defaultMultiLine={!isMobile}
        lockMultiLine={!isMobile}
        tools={
          <>
            <FileAttachButton
              openFileSelector={openFileSelector}
              onLocalFilesAdded={handleFilesAdded}
              loadedMcpStatuses={loadedMcpStatuses}
            />
            {!isMobile && (
              <Dropdown
                trigger='click'
                droplist={
                  <Menu>
                    {calloutKinds.map((kind) => (
                      <Menu.Item key={kind} onClick={() => insertCallout(kind)}>
                        {t(`conversation.callout.${kind}`)}
                      </Menu.Item>
                    ))}
                  </Menu>
                }
              >
                <Button
                  className='uriel-callout-button'
                  type='text'
                  shape='circle'
                  aria-label={t('conversation.callout.insert')}
                  title={t('conversation.callout.insert')}
                  aria-haspopup='menu'
                  icon={<Quote size={16} />}
                  data-testid='acp-insert-callout'
                />
              </Dropdown>
            )}
          </>
        }
        rightTools={
          <div className='uriel-composer-options flex items-center gap-8px min-w-0'>
            {modelSelector}
            {showModeSelector && (
              <AgentModeSelector
                backend={backend}
                conversation_id={conversation_id}
                compact
                initialMode={session_mode}
                compactLeadingIcon={
                  <span className='inline-flex' role='img' aria-label={t('agentMode.permission')}>
                    <Shield theme='outline' size='14' fill={iconColors.secondary} />
                  </span>
                }
                modeLabelFormatter={(mode) => t(`agentMode.${mode.value}`, { defaultValue: mode.label })}
                onModeChanged={isLeaderInTeam ? teamPermission?.propagateMode : undefined}
                beforeRuntimeSync={prepareRuntimeConfig}
                beforeRuntimeSet={teamPermission?.warmupSession}
                configOptionsPort={teamPermission?.configOptionsPort}
              />
            )}
          </div>
        }
        prefix={
          <>
            {uploadFile.length > 0 && (
              <HorizontalFileList>
                {uploadFile.map((path) => (
                  <FilePreview
                    key={path}
                    path={path}
                    hint={mediaPathHintFor(path)}
                    onRemove={() => setUploadFile(uploadFile.filter((v) => v !== path))}
                  />
                ))}
              </HorizontalFileList>
            )}
            {atPath.some((item) => (typeof item === 'string' ? false : !item.isFile)) && (
              <div className='flex flex-wrap items-center gap-8px mb-8px'>
                {atPath.map((item) => {
                  if (typeof item === 'string') return null;
                  if (!item.isFile) {
                    return (
                      <Tag
                        key={item.path}
                        color='blue'
                        closable
                        onClose={() => {
                          const newAtPath = atPath.filter((v) => (typeof v === 'string' ? true : v.path !== item.path));
                          emitter.emit('acp.selected.file', newAtPath, conversation_id);
                          setAtPath(newAtPath);
                        }}
                      >
                        {item.name}
                      </Tag>
                    );
                  }
                  return null;
                })}
              </div>
            )}
          </>
        }
        onSend={onSendHandler}
        slash_commands={slashCommands}
        onSlashBuiltinCommand={onSlashBuiltinCommand}
        allowSendWhileLoading
        compactActions={false}
        sendButtonPrefix={
          // Agents reporting a window size (UsageUpdate.size) get a progress
          // ring; agents reporting only a token count get a hollow ring whose
          // popover shows the raw count — never a percentage against a
          // guessed denominator. No usage report at all → nothing.
          <>
            {teamRuntime?.onInterruptSend && content.trim() && (
              <Button
                size='mini'
                type='secondary'
                icon={<Lightning />}
                loading={interrupting}
                onClick={() => void handleInterruptSend()}
              >
                {t('team.interruptAndSend')}
              </Button>
            )}
            {canContinue && (
              <Button size='mini' type='secondary' icon={<Redo />} onClick={handleContinue}>
                {t('messages.failure.continueButton')}
              </Button>
            )}
            {tokenUsage ? <ContextUsageIndicator tokenUsage={tokenUsage} context_limit={context_limit} /> : undefined}
          </>
        }
        onAddToDraft={handleAddToQueue}
        onSendQueuedNow={
          queuedCommands.length > 0 && !isQueueInteractionLocked
            ? () => void handleSendNowQueued(queuedCommands[0])
            : undefined
        }
        addToDraftDisabled={!canQueueCurrentDraft}
        addToDraftTooltip={
          isBusy
            ? t('conversation.commandQueue.addToQueueBusyHint', {
                defaultValue: 'Save to Draft box and send it later.',
              })
            : t('conversation.commandQueue.addToQueue', { defaultValue: 'Save to Draft box' })
        }
      ></SendBox>
      {isMobile && (
        <>
          <MobileActionSheet
            open={isMobileSheetOpen}
            onClose={() => setIsMobileSheetOpen(false)}
            title={t('common.more', { defaultValue: 'More' })}
            entries={sheetEntries}
          />
          {attachHiddenInput}
        </>
      )}
    </div>
  );
};

export default AcpSendBox;
