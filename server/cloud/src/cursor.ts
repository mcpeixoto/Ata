import { base64url, fromBase64url } from "./auth/tokens";
import { bad } from "./schema/strict";
import type { Cursor } from "./store";

export const writeCursor = (c: Cursor) => `${c.receivedAt}~${base64url(new TextEncoder().encode(c.id))}`;

export function readCursor(s: string | null, field: string): Cursor | null {
  if (s === null || s === "") return null;
  const m = /^(\d{1,15})~([A-Za-z0-9_-]{1,1100})$/.exec(s);
  if (!m) throw bad(field);
  try {
    return { receivedAt: Number(m[1]), id: new TextDecoder("utf-8", { fatal: true }).decode(fromBase64url(m[2])) };
  } catch {
    throw bad(field);
  }
}
