// Sign-in by a six-digit code sent by email. Not a link: a link opens in another browser
// than the one an AI app is connecting from, and the connection would be lost.

import type { Deps, Env } from "../env";
import { HttpError } from "../http";
import { hmacHex, newEmailCode, sameText, sha256Hex } from "./tokens";

const CODE_TTL = 10 * 60_000;
const MAX_ATTEMPTS = 5;
// Asking again must not kill a code that is still on its way, or anyone could keep the
// owner of an address from ever using one.
const LIVE_CODES = 2;
const WINDOW = 15 * 60_000;
const MAX_SENDS = 5;
// Every new code is five new guesses. Without a daily cap someone could keep asking for
// codes and guess for months. Counted per address and requester: counted per address
// alone, ten requests from a stranger would lock the owner out for a day.
export const DAY = 86_400_000;
const MAX_DAILY_SENDS = 10;
// The daily cap is per requester, so it does not bound guessing from many addresses. This
// does: past this many wrong codes in a week, the address gets no new code for a day.
export const WEEK = 7 * DAY;
const MAX_WEEKLY_FAILURES = 30;

const EMAIL = /^[^\s@<>]{1,64}@[^\s@<>]{1,190}\.[^\s@<>]{2,63}$/;

/** The address as it is hashed and written to, or null when it isn't one. */
export function normaliseEmail(value: unknown): string | null {
  const email = typeof value === "string" ? value.trim().toLowerCase() : "";
  return EMAIL.test(email) ? email : null;
}

const codeHmac = (env: Env, emailHash: string, code: string) => hmacHex(env.CODE_PEPPER, `${emailHash}:${code}`);

/** `YYYY-MM-DD`, UTC. */
const utcDay = (now: number) => new Date(now).toISOString().slice(0, 10);

/**
 * Stores a new code next to the last one and sends it. Says the same for every address.
 * `requester` is the caller's IP; only its keyed hash is stored.
 */
export async function startEmailCode(env: Env, deps: Deps, ctx: ExecutionContext, email: string, requester: string): Promise<void> {
  // Before anything is counted: a code that can't be sent must not use up the address's quota.
  const sender = deps.email(env);
  if (!sender) throw new HttpError("email_unavailable", 503);

  const now = deps.now();
  const emailHash = await sha256Hex(email);
  const ipHash = await hmacHex(env.CODE_PEPPER, `ip:${requester}`);
  const code = newEmailCode();
  const hmac = await codeHmac(env, emailHash, code);

  const limits = await env.DB.prepare("SELECT locked_until FROM email_limits WHERE email_hash = ?1")
    .bind(emailHash).first<{ locked_until: number }>();
  if (limits && limits.locked_until > now) throw new HttpError("too_many_attempts", 429);

  // The requester's day first: a requester over its own cap must not use up the address's window.
  const day = await env.DB.prepare(
    `INSERT INTO email_sends (email_hash, ip_hash, day_count, day_start) VALUES (?1, ?2, 1, ?3)
     ON CONFLICT (email_hash, ip_hash) DO UPDATE SET
       day_count = CASE WHEN day_start <= ?4 THEN 1 ELSE day_count + 1 END,
       day_start = CASE WHEN day_start <= ?4 THEN ?3 ELSE day_start END
     WHERE day_start <= ?4 OR day_count < ?5`,
  ).bind(emailHash, ipHash, now, now - DAY, MAX_DAILY_SENDS).run();
  if (day.meta.changes === 0) throw new HttpError("rate_limited", 429);

  const burst = await env.DB.prepare(
    `INSERT INTO email_limits (email_hash, sent_count, window_start) VALUES (?1, 1, ?2)
     ON CONFLICT (email_hash) DO UPDATE SET
       sent_count = CASE WHEN window_start <= ?3 THEN 1 ELSE sent_count + 1 END,
       window_start = CASE WHEN window_start <= ?3 THEN ?2 ELSE window_start END
     WHERE (window_start <= ?3 OR sent_count < ?4) AND locked_until <= ?2`,
  ).bind(emailHash, now, now - WINDOW, MAX_SENDS).run();
  if (burst.meta.changes === 0) {
    // Nothing was sent, so the requester's day gets its try back.
    await env.DB.prepare("UPDATE email_sends SET day_count = day_count - 1 WHERE email_hash = ?1 AND ip_hash = ?2 AND day_count > 0")
      .bind(emailHash, ipHash).run();
    throw new HttpError("rate_limited", 429);
  }

  await env.DB.batch([
    env.DB.prepare(
      `INSERT INTO email_codes (email_hash, code_hmac, expires_at, created_at) VALUES (?1, ?2, ?3, ?4)
       ON CONFLICT (email_hash, code_hmac) DO UPDATE SET expires_at = excluded.expires_at, attempts = 0, created_at = excluded.created_at`,
    ).bind(emailHash, hmac, now + CODE_TTL, now),
    env.DB.prepare(
      `DELETE FROM email_codes WHERE email_hash = ?1 AND (expires_at <= ?2 OR rowid NOT IN (
         SELECT rowid FROM email_codes WHERE email_hash = ?1 AND expires_at > ?2 ORDER BY created_at DESC, rowid DESC LIMIT ?3))`,
    ).bind(emailHash, now, LIVE_CODES),
  ]);

  // After the response, so how long the mail server takes says nothing about the address.
  // A failure is counted by day, without the address, so a broken relay shows up somewhere.
  ctx.waitUntil(sender.send({
    to: email,
    subject: `Your Ata code: ${code}`,
    text: `Your code to sign in to Ata is ${code}\n\nIt works for 10 minutes.\n\n` +
      "If you didn't ask for it, ignore this email and don't give the code to anyone.\n",
    html: `<p>Your code to sign in to Ata is</p><p style="font-size:28px;letter-spacing:4px"><strong>${code}</strong></p>` +
      "<p>It works for 10 minutes.</p>" +
      "<p>If you didn't ask for it, ignore this email and don't give the code to anyone.</p>",
  }).catch(() => countSendFailure(env, now)).catch(() => {}));
}

async function countSendFailure(env: Env, now: number): Promise<void> {
  await env.DB.prepare("INSERT INTO email_failures (day, count) VALUES (?1, 1) ON CONFLICT (day) DO UPDATE SET count = count + 1")
    .bind(utcDay(now)).run();
}

/** Counts a wrong code against the address's week, and closes it for a day past the limit. */
async function countWrongCode(env: Env, emailHash: string, now: number): Promise<void> {
  await env.DB.prepare(
    `INSERT INTO email_limits (email_hash, failed_count, failed_start) VALUES (?1, 1, ?2)
     ON CONFLICT (email_hash) DO UPDATE SET
       failed_count = CASE WHEN failed_start <= ?3 THEN 1 ELSE failed_count + 1 END,
       failed_start = CASE WHEN failed_start <= ?3 THEN ?2 ELSE failed_start END,
       locked_until = CASE WHEN failed_start > ?3 AND failed_count + 1 >= ?4 THEN ?5 ELSE locked_until END`,
  ).bind(emailHash, now, now - WEEK, MAX_WEEKLY_FAILURES, now + DAY).run();
}

/** Passes for either live code, once, within five tries of each. */
export async function checkEmailCode(env: Env, deps: Deps, email: string, code: string): Promise<void> {
  const now = deps.now();
  const emailHash = await sha256Hex(email);
  const want = await codeHmac(env, emailHash, code);
  // The try is counted on every live code before any is compared, so parallel guesses
  // can't exceed five per code.
  const { results } = await env.DB.prepare(
    "UPDATE email_codes SET attempts = attempts + 1 WHERE email_hash = ?1 AND expires_at > ?2 AND attempts < ?3 RETURNING code_hmac",
  ).bind(emailHash, now, MAX_ATTEMPTS).all<{ code_hmac: string }>();
  if (results.length === 0) {
    const old = await env.DB.prepare("SELECT COUNT(*) AS n, MAX(expires_at) AS until FROM email_codes WHERE email_hash = ?1")
      .bind(emailHash).first<{ n: number; until: number | null }>();
    if (!old || old.n === 0) throw new HttpError("invalid_code", 401);
    if ((old.until ?? 0) <= now) throw new HttpError("code_expired", 401);
    throw new HttpError("too_many_attempts", 429);
  }
  const match = results.find((r) => sameText(r.code_hmac, want));
  if (!match) {
    await countWrongCode(env, emailHash, now);
    throw new HttpError("invalid_code", 401);
  }
  const used = await env.DB.prepare("DELETE FROM email_codes WHERE email_hash = ?1 AND code_hmac = ?2").bind(emailHash, match.code_hmac).run();
  if (used.meta.changes === 0) throw new HttpError("invalid_code", 401);
  // Signed in: the other code, if one is still live, has no use left, and the person has
  // shown the address is theirs, so what they sent counts no more. The wrong codes still do.
  await env.DB.batch([
    env.DB.prepare("DELETE FROM email_codes WHERE email_hash = ?1").bind(emailHash),
    env.DB.prepare("DELETE FROM email_sends WHERE email_hash = ?1").bind(emailHash),
    env.DB.prepare("UPDATE email_limits SET sent_count = 0 WHERE email_hash = ?1").bind(emailHash),
  ]);
}
