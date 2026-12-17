/**
 * Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
 * `fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159`:
 * packages/client/ui-conversation/src/client/contract/input.ts and
 * contract/composer-submission.ts (submit-plane types only; Cordis/Lexical members dropped).
 */

/** Busy-state meaning of Enter; Queue holds the message, Steer interrupts the turn first. */
export type BusyEnterBehavior = 'queue' | 'steer';

/** Delivery mode a submission resolves to. */
export type InputSubmitMode = BusyEnterBehavior;

/** Keyboard gesture whose delivery mode the submission policy resolves. */
export type ComposerSubmitGesture = 'enter' | 'accelerated';

/** Settled result of a command or default composer submission. */
export interface SubmitOutcome {
  readonly kind: 'success' | 'error';
  readonly text?: string;
}

/** Command-mode credential (slash-command claim). Kept so the machine ports unchanged. */
export interface CommandClaim {
  readonly name: string;
  /** Command spelling followed by its argument separator. */
  readonly token: string;
  readonly hint?: string;
  readonly attachments?: boolean;
}

/** Result of trigger-source adjudication. */
export type PickOutcome = { readonly claim: CommandClaim } | 'handled' | undefined;

/** Browser-runtime identity of one unsent attachment draft. */
export type DraftAttachmentId = string & { readonly __brand: 'DraftAttachmentId' };

/** Opaque reference occurrences and quotes carried through a submission. */
export type Occurrence = unknown;
export type DraftQuote = unknown;

/** Facts captured when a submission starts. */
export interface MessageSubmission {
  readonly timestamp: number;
  readonly source?: 'click' | 'enter';
  readonly mode: InputSubmitMode;
}

/** The frozen request occupying the in-flight slot. */
export interface SubmitAttempt {
  readonly seq: number;
  readonly signal: AbortSignal;
  readonly draftSnapshot: string;
  readonly occurrences: readonly Occurrence[];
  readonly quotes: readonly DraftQuote[];
  readonly attachmentIds: readonly DraftAttachmentId[];
  readonly mode: InputSubmitMode;
  readonly submission?: MessageSubmission;
}

/** Submit-plane phases. */
export type InputPhase = 'plain' | 'claimed' | 'adjudicating' | 'submitting' | 'sending';

/** Published slice of the machine state. */
export interface InputState {
  readonly phase: InputPhase;
  readonly claim?: Omit<CommandClaim, never>;
}

/** Events the SendBox shell feeds the machine. */
export type InputEvent =
  | { readonly type: 'draft-changed'; readonly command: CommandClaim | undefined }
  | { readonly type: 'claim'; readonly claim: CommandClaim | undefined }
  | {
      readonly type: 'enter';
      readonly mode: InputSubmitMode;
      readonly draft: string;
      readonly occurrences: readonly Occurrence[];
      readonly quotes: readonly DraftQuote[];
      readonly attachmentIds: readonly DraftAttachmentId[];
      readonly submission?: MessageSubmission;
      readonly allowEmpty?: boolean;
    }
  | { readonly type: 'adjudicated'; readonly attempt: SubmitAttempt; readonly outcome: PickOutcome }
  | { readonly type: 'adjudication-failed'; readonly attempt: SubmitAttempt; readonly message: string }
  | {
      readonly type: 'submit-settled';
      readonly attempt: SubmitAttempt;
      readonly ok: boolean;
      readonly outcome?: SubmitOutcome;
      readonly message?: string;
      readonly command?: CommandClaim;
    }
  | {
      readonly type: 'sink-settled';
      readonly attempt: SubmitAttempt;
      readonly ok: boolean;
      readonly outcome?: SubmitOutcome;
      readonly message?: string;
    }
  | { readonly type: 'release' };

/** Effects the shell executes, in order. */
export type InputEffect =
  | { readonly type: 'adjudicate'; readonly attempt: SubmitAttempt; readonly draft: string }
  | {
      readonly type: 'begin-submit';
      readonly attempt: SubmitAttempt;
      readonly claim: CommandClaim;
      readonly args: string;
    }
  | {
      readonly type: 'default-sink';
      readonly attempt: SubmitAttempt;
      readonly draft: string;
      readonly mode: InputSubmitMode;
    }
  | { readonly type: 'commit-draft'; readonly retainSuffixOf: string | null }
  | { readonly type: 'notice'; readonly level: 'info' | 'error'; readonly text: string };
