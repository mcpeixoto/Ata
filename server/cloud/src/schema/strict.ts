// Checks for JSON from outside. A key that isn't expected is refused, at any depth: that
// is what keeps audio and voice prints out, whatever a client tries to send.

import { HttpError } from "../http";

export const bad = (field: string) => new HttpError("bad_request", 400, { field });

/** An object whose keys are all in `keys`. Missing ones are left to the check of each value. */
export function object<K extends string>(v: unknown, keys: readonly K[], path = ""): Record<K, unknown> {
  if (typeof v !== "object" || v === null || Array.isArray(v)) throw bad(path || "body");
  for (const k of Object.keys(v)) {
    if (!(keys as readonly string[]).includes(k)) {
      throw new HttpError("unknown_field", 400, { field: (path ? `${path}.${k}` : k).slice(0, 200) });
    }
  }
  return v as Record<K, unknown>;
}

// D1 can't hold a lone surrogate as it was sent, and a NUL would end the text early in SQL.
const UNSTORABLE = /[\p{Cs}\0]/u;

export function string(v: unknown, path: string, opts: { max: number; min?: number; pattern?: RegExp }): string {
  if (typeof v !== "string" || v.length > opts.max || v.length < (opts.min ?? 0) || UNSTORABLE.test(v)) throw bad(path);
  if (opts.pattern && !opts.pattern.test(v)) throw bad(path);
  return v;
}

/** Null or missing is null: Swift leaves a nil property out. */
export const nullable = <T>(v: unknown, check: (v: unknown) => T): T | null => (v === null || v === undefined ? null : check(v));

export function array<T>(v: unknown, path: string, max: number, check: (v: unknown, path: string) => T): T[] {
  if (!Array.isArray(v) || v.length > max) throw bad(path);
  return v.map((x, i) => check(x, `${path}[${i}]`));
}

const ISO = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d{1,9})?Z$/;

/** An ISO 8601 time in UTC, and a real one: no 30 February. */
export function isoTime(v: unknown, path: string): string {
  const s = string(v, path, { max: 40, pattern: ISO });
  const t = Date.parse(s);
  if (Number.isNaN(t) || new Date(t).toISOString().slice(0, 10) !== s.slice(0, 10)) throw bad(path);
  return s;
}
