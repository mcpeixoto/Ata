// Sign-in by a six-digit code sent by email. Not a link: a link opens in another browser
// than the one an AI app is connecting from, and the connection would be lost.

import type { Deps, Env } from "../env";
import { HttpError } from "../http";
import { hmacHex, newEmailCode, sameText, sha256Hex } from "./tokens";

const CODE_TTL = 10 * 60_000;
const MAX_ATTEMPTS = 5;
const WINDOW = 15 * 60_000;
const MAX_SENDS = 3;
// Every new code is five new guesses. Without a daily cap someone could keep asking for
// codes to another person's address and guess for months.
export const DAY = 86_400_000;
const MAX_DAILY_SENDS = 10;

const EMAIL = /^[^\s@<>]{1,64}@[^\s@<>]{1,190}\.[^\s@<>]{2,63}$/;

/** The address as it is hashed and written to, or null when it isn't one. */
export function normaliseEmail(value: unknown): string | null {
  const email = typeof value === "string" ? value.trim().toLowerCase() : "";
  return EMAIL.test(email) ? email : null;
}

const codeHmac = (env: Env, emailHash: string, code: string) => hmacHex(env.CODE_PEPPER, `${emailHash}:${code}`);

/** Stores a new code in place of the last one and sends it. Says the same for every address. */
export async function startEmailCode(env: Env, deps: Deps, ctx: ExecutionContext, email: string): Promise<void> {
  const now = deps.now();
  const emailHash = await sha256Hex(email);
  const code = newEmailCode();
  const res = await env.DB.prepare(
    `INSERT INTO email_codes (email_hash, code_hmac, expires_at, window_start, day_start) VALUES (?1, ?2, ?3, ?4, ?4)
     ON CONFLICT (email_hash) DO UPDATE SET
       code_hmac = excluded.code_hmac, expires_at = excluded.expires_at, attempts = 0,
       sent_count = CASE WHEN window_start <= ?5 THEN 1 ELSE sent_count + 1 END,
       window_start = CASE WHEN window_start <= ?5 THEN ?4 ELSE window_start END,
       day_count = CASE WHEN day_start <= ?6 THEN 1 ELSE day_count + 1 END,
       day_start = CASE WHEN day_start <= ?6 THEN ?4 ELSE day_start END
     WHERE (window_start <= ?5 OR sent_count < ?7) AND (day_start <= ?6 OR day_count < ?8)`,
  ).bind(emailHash, await codeHmac(env, emailHash, code), now + CODE_TTL, now, now - WINDOW, now - DAY, MAX_SENDS, MAX_DAILY_SENDS).run();
  if (res.meta.changes === 0) throw new HttpError("rate_limited", 429);

  // After the response, so how long the mail server takes says nothing about the address.
  ctx.waitUntil(deps.email(env).send({
    to: email,
    subject: `Your Ata code: ${code}`,
    text: `Your code to sign in to Ata is ${code}\n\nIt works for 10 minutes.\n\n` +
      "If you didn't ask for it, ignore this email and don't give the code to anyone.\n",
    html: `<p>Your code to sign in to Ata is</p><p style="font-size:28px;letter-spacing:4px"><strong>${code}</strong></p>` +
      "<p>It works for 10 minutes.</p>" +
      "<p>If you didn't ask for it, ignore this email and don't give the code to anyone.</p>",
  }).catch(() => {}));
}

/** Passes only for the current code, once, within five tries. */
export async function checkEmailCode(env: Env, deps: Deps, email: string, code: string): Promise<void> {
  const now = deps.now();
  const emailHash = await sha256Hex(email);
  // The try is counted before the code is compared, so parallel guesses can't exceed five.
  const row = await env.DB.prepare(
    "UPDATE email_codes SET attempts = attempts + 1 WHERE email_hash = ?1 AND expires_at > ?2 AND attempts < ?3 RETURNING code_hmac",
  ).bind(emailHash, now, MAX_ATTEMPTS).first<{ code_hmac: string }>();
  if (!row) {
    const old = await env.DB.prepare("SELECT expires_at FROM email_codes WHERE email_hash = ?1").bind(emailHash).first<{ expires_at: number }>();
    if (!old) throw new HttpError("invalid_code", 401);
    if (old.expires_at <= now) throw new HttpError("code_expired", 401);
    throw new HttpError("too_many_attempts", 429);
  }
  if (!sameText(row.code_hmac, await codeHmac(env, emailHash, code))) throw new HttpError("invalid_code", 401);
  const used = await env.DB.prepare("DELETE FROM email_codes WHERE email_hash = ?1 AND code_hmac = ?2").bind(emailHash, row.code_hmac).run();
  if (used.meta.changes === 0) throw new HttpError("invalid_code", 401);
}
