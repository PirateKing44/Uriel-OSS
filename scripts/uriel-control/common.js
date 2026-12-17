import { z } from 'zod';

/** Throw an error whose message is safe to show to an MCP client. */
export function fail(message) {
  const error = new Error(message);
  error.publicMessage = message;
  throw error;
}

/** Opaque Uriel resource IDs accepted as one URL path segment. */
export const id = z.string().trim().min(1).max(200).regex(/^[A-Za-z0-9][A-Za-z0-9._:-]*$/, 'Invalid Uriel identifier.');
