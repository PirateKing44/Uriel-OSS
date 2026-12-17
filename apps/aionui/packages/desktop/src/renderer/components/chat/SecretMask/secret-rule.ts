/**
 * Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
 * fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159:
 * packages/client/ui-secret-mask/src/client/secret-rule.ts
 * Changes: no Cordis module augmentation or UserText registry. `splitSecrets`
 * replaces the registry's evaluator for the single `secret` rule.
 */

/**
 * The `secret` rule. A value is recognized by its published format alone:
 * provider key and token prefixes, JSON Web Tokens, private key blocks, and the
 * password of an address that carries credentials. Free-form passwords and
 * `name=value` assignments have no such format and stay plain. The formats live in
 * [credential-formats.ts](./credential-formats.ts); scanning lives in
 * [credential-scanner.ts](./credential-scanner.ts).
 */
import { CredentialScanner } from './credential-scanner';
import { formatTables } from './format-tables';
import type { SecretRule, SecretSegment } from './types';

/**
 * Create the credential matcher. Each instance owns a scanner whose memo holds
 * the last queried text until a query for another text.
 * @returns the `secret` rule.
 */
export function createSecretRule(): SecretRule {
  const scanner = new CredentialScanner(formatTables());
  return {
    id: 'secret',
    order: 0,
    match: (text, from) => scanner.match(text, from),
  };
}

/**
 * Split `text` into plain runs and credentials by querying `rule` forward once per credential.
 * The segments concatenate back to `text` when each secret contributes its `raw`.
 * @param text - the original text.
 * @param rule - the credential matcher.
 * @returns segments in order; a text without credentials is one text segment, an empty text none.
 */
export function splitSecrets(text: string, rule: SecretRule): SecretSegment[] {
  const segments: SecretSegment[] = [];
  let cursor = 0;
  while (cursor < text.length) {
    const node = rule.match(text, cursor);
    if (node === undefined) break;
    if (node.start > cursor) segments.push({ kind: 'text', text: text.slice(cursor, node.start) });
    segments.push({ kind: 'secret', raw: text.slice(node.start, node.end), masked: node.data.masked });
    cursor = node.end;
  }
  if (cursor < text.length) segments.push({ kind: 'text', text: text.slice(cursor) });
  return segments;
}

let shared: SecretRule | undefined;

/** The process-wide rule instance used by the message renderer (its memo holds only the last text). */
export function sharedSecretRule(): SecretRule {
  shared ??= createSecretRule();
  return shared;
}
