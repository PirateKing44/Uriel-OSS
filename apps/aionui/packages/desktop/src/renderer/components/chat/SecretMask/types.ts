/**
 * Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
 * fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159:
 * packages/client/ui-conversation/src/client/contract/user-text.ts
 * Changes: only the `secret` slice of the UserText rule contract is kept. Uriel has
 * no rule registry or Facts, so a rule is a forward matcher over the original text.
 */

/** One recognized credential: a nonempty half-open UTF-16 range of the original text. */
export type SecretNode = {
  readonly id: 'secret';
  readonly start: number;
  readonly end: number;
  readonly data: {
    /** Display form of the original range; line breaks stay in place. */
    readonly masked: string;
  };
};

/** Forward matcher: the nearest credential at or after `from`, or undefined. */
export type SecretRule = {
  readonly id: 'secret';
  /** Same-start ties with other rules draw the credential masked. */
  readonly order: number;
  match(this: void, text: string, from: number): SecretNode | undefined;
};

/** A run of the original text, either plain or one credential with its masked form. */
export type SecretSegment =
  | { readonly kind: 'text'; readonly text: string }
  | { readonly kind: 'secret'; readonly raw: string; readonly masked: string };
