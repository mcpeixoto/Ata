// Users and their devices. Meetings and people are in store.ts.

import type { AppleIdentity } from "./auth/apple";
import { DAY, normaliseEmail, WEEK } from "./auth/email-code";
import { deviceToken, newDeviceToken, newUserId, open, seal, sha256Hex } from "./auth/tokens";
import type { Env } from "./env";
import { HttpError } from "./http";
import { QUOTA } from "./schema/cloud-meeting";
import { UserStore } from "./store";

const IDLE_DEVICE = 180 * DAY;
const HOUR = 3_600_000;

export type Platform = "mac" | "ios";
export interface Session {
  userId: string;
  deviceId: string;
}

const hintContext = (userId: string) => `${userId}:email_hint`;
const appleContext = (userId: string) => `${userId}:apple_refresh`;
const hintOf = (email: string) => `${email[0]}***${email.slice(email.lastIndexOf("@"))}`;

async function insertUser(env: Env, now: number, opts: { email: string | null; appleSub: string | null }): Promise<void> {
  const id = newUserId();
  await env.DB.prepare(
    "INSERT INTO users (id, apple_sub, email_hash, email_hint_enc, created_at) VALUES (?1, ?2, ?3, ?4, ?5) ON CONFLICT DO NOTHING",
  ).bind(id, opts.appleSub, opts.email && await sha256Hex(opts.email),
         opts.email && await seal(env.DATA_KEY, hintContext(id), hintOf(opts.email)), now).run();
}

/** The account of an address whose code was just checked, made on first sight. */
export async function userForEmail(env: Env, email: string, now: number): Promise<string> {
  const find = async () => env.DB.prepare("SELECT id FROM users WHERE email_hash = ?1").bind(await sha256Hex(email)).first<string>("id");
  const id = await find();
  if (id) return id;
  await insertUser(env, now, { email, appleSub: null });
  return (await find())!;
}

/**
 * The account of an Apple identity. Someone who signed in by email first keeps that
 * account when Apple vouches for the same address, so the Mac and the iPhone agree.
 */
export async function userForApple(env: Env, who: AppleIdentity, now: number): Promise<string> {
  const find = () => env.DB.prepare("SELECT id FROM users WHERE apple_sub = ?1").bind(who.sub).first<string>("id");
  const known = await find();
  if (known) return known;
  const email = normaliseEmail(who.email);
  if (email) {
    const linked = await env.DB.prepare("UPDATE users SET apple_sub = ?1 WHERE email_hash = ?2 AND apple_sub IS NULL RETURNING id")
      .bind(who.sub, await sha256Hex(email)).first<string>("id");
    if (linked) return linked;
    await insertUser(env, now, { email, appleSub: who.sub });
    const made = await find();
    if (made) return made;
    // The address belongs to an account with another Apple ID: this one goes without it.
  }
  await insertUser(env, now, { email: null, appleSub: who.sub });
  return (await find())!;
}

/** `onlyFirst` keeps the one already there: the browser's must not push out the app's. */
export async function saveAppleRefreshToken(env: Env, userId: string, clientId: string, token: string, onlyFirst = false): Promise<void> {
  await env.DB.prepare(`UPDATE users SET apple_refresh_enc = ?2, apple_client_id = ?3 WHERE id = ?1 ${onlyFirst ? "AND apple_refresh_enc IS NULL" : ""}`)
    .bind(userId, await seal(env.DATA_KEY, appleContext(userId), token), clientId).run();
}

export async function appleRefreshToken(env: Env, userId: string): Promise<{ clientId: string; token: string } | null> {
  const row = await env.DB.prepare("SELECT apple_refresh_enc, apple_client_id FROM users WHERE id = ?1").bind(userId)
    .first<{ apple_refresh_enc: string | null; apple_client_id: string | null }>();
  if (!row?.apple_refresh_enc || !row.apple_client_id) return null;
  const token = await open(env.DATA_KEY, appleContext(userId), row.apple_refresh_enc);
  return token === null ? null : { clientId: row.apple_client_id, token };
}

/** The token is returned here once; only its hash is kept. */
export async function addDevice(env: Env, userId: string, name: string, platform: Platform, now: number) {
  const id = crypto.randomUUID();
  const token = newDeviceToken();
  const added = await env.DB.prepare(
    `INSERT INTO devices (id, user_id, token_hash, name, platform, created_at, last_used_at)
     SELECT ?1, ?2, ?3, ?4, ?5, ?6, ?6 WHERE EXISTS (SELECT 1 FROM users WHERE id = ?2)`,
  ).bind(id, userId, await sha256Hex(token), name, platform, now).run();
  // Deleted from another device while this one was signing in.
  if (added.meta.changes === 0) throw new HttpError("unauthorized", 401);
  return { id, token };
}

export async function authenticate(request: Request, env: Env, now: number): Promise<Session | null> {
  const token = deviceToken(request);
  if (!token) return null;
  const row = await env.DB.prepare("SELECT id, user_id, last_used_at FROM devices WHERE token_hash = ?1 AND last_used_at > ?2")
    .bind(await sha256Hex(token), now - IDLE_DEVICE).first<{ id: string; user_id: string; last_used_at: number }>();
  if (!row) return null;
  // Once an hour is enough to show when a device was last seen, and saves a write per request.
  if (now - row.last_used_at > HOUR) {
    await env.DB.prepare("UPDATE devices SET last_used_at = ?2 WHERE id = ?1").bind(row.id, now).run();
  }
  return { userId: row.user_id, deviceId: row.id };
}

export const removeDevice = (env: Env, s: Session) =>
  env.DB.prepare("DELETE FROM devices WHERE id = ?1 AND user_id = ?2").bind(s.deviceId, s.userId).run();

export async function userBody(env: Env, userId: string) {
  const row = await env.DB.prepare("SELECT email_hint_enc, apple_sub IS NOT NULL AS apple FROM users WHERE id = ?1").bind(userId)
    .first<{ email_hint_enc: string | null; apple: number }>();
  const hint = row?.email_hint_enc ? await open(env.DATA_KEY, hintContext(userId), row.email_hint_enc) : null;
  return { id: userId, email_hint: hint, has_apple: row?.apple === 1 };
}

export async function usageBody(env: Env, userId: string) {
  const row = await env.DB.prepare("SELECT meeting_count, bytes_used FROM users WHERE id = ?1").bind(userId)
    .first<{ meeting_count: number; bytes_used: number }>();
  return { meetings: row?.meeting_count ?? 0, bytes: row?.bytes_used ?? 0, max_meetings: QUOTA.meetings, max_bytes: QUOTA.bytes };
}

export async function devicesBody(env: Env, s: Session) {
  const { results } = await env.DB.prepare(
    "SELECT id, name, platform, last_used_at FROM devices WHERE user_id = ?1 ORDER BY last_used_at DESC, id",
  ).bind(s.userId).all<{ id: string; name: string; platform: Platform; last_used_at: number }>();
  return results.map((d) => ({ ...d, last_used_at: new Date(d.last_used_at).toISOString(), current: d.id === s.deviceId }));
}

export const userExists = async (env: Env, userId: string) =>
  (await env.DB.prepare("SELECT 1 FROM users WHERE id = ?1").bind(userId).first()) !== null;

/** Every row about this person, in one transaction. */
export async function deleteUser(env: Env, userId: string): Promise<void> {
  const own = [
    "DELETE FROM email_codes WHERE email_hash = (SELECT email_hash FROM users WHERE id = ?1)",
    "DELETE FROM email_limits WHERE email_hash = (SELECT email_hash FROM users WHERE id = ?1)",
    "DELETE FROM email_sends WHERE email_hash = (SELECT email_hash FROM users WHERE id = ?1)",
    "DELETE FROM web_sessions WHERE user_id = ?1",
    "DELETE FROM devices WHERE user_id = ?1",
    "DELETE FROM users WHERE id = ?1",
  ].map((sql) => env.DB.prepare(sql).bind(userId));
  await env.DB.batch([...new UserStore(env.DB, userId).deleteEverything(), ...own]);
}

/** The nightly clean-up of what has expired. */
export async function purgeExpired(env: Env, now: number): Promise<void> {
  await env.DB.batch([
    env.DB.prepare("DELETE FROM email_codes WHERE expires_at <= ?1").bind(now),
    env.DB.prepare("DELETE FROM email_sends WHERE day_start <= ?1").bind(now - DAY),
    // Kept while any of its three counts still matters.
    env.DB.prepare("DELETE FROM email_limits WHERE window_start <= ?1 AND failed_start <= ?2 AND locked_until <= ?3")
      .bind(now - 15 * 60_000, now - WEEK, now),
    // Ninety days is enough to see a pattern; the day is the key, so a string compares in order.
    env.DB.prepare("DELETE FROM email_failures WHERE day < ?1").bind(new Date(now - 90 * DAY).toISOString().slice(0, 10)),
    env.DB.prepare("DELETE FROM web_sessions WHERE expires_at <= ?1").bind(now),
    env.DB.prepare("DELETE FROM web_flows WHERE expires_at <= ?1").bind(now),
    env.DB.prepare("DELETE FROM apple_token_uses WHERE expires_at <= ?1").bind(now),
    env.DB.prepare("DELETE FROM devices WHERE last_used_at <= ?1").bind(now - IDLE_DEVICE),
  ]);
}

/** Drops long-deleted meetings, one person at a time so that every query stays bound to one. */
export async function purgeTombstones(env: Env, now: number): Promise<void> {
  // 400 a night keeps well under D1's 1,000 queries per run; the rest go the next night.
  const { results } = await env.DB.prepare("SELECT id FROM users WHERE purge_after <= ?1 ORDER BY purge_after LIMIT 400")
    .bind(now).all<{ id: string }>();
  for (const u of results) await new UserStore(env.DB, u.id).purgeTombstones(now);
}
