import { addDevice, removeDevice, saveAppleRefreshToken, userBody, userForApple, userForEmail, type Platform, type Session } from "../accounts";
import { appleAvailable, refreshToken, verifyIdentityToken } from "../auth/apple";
import { checkEmailCode, normaliseEmail, startEmailCode } from "../auth/email-code";
import { sha256Hex } from "../auth/tokens";
import type { Deps, Env } from "../env";
import { clientIP, HttpError, json, readJson } from "../http";
import { bad, nullable, object, string } from "../schema/strict";

const MAX_BODY = 16_384;

function device(b: { device_name: unknown; platform: unknown }): { name: string; platform: Platform } {
  const name = string(b.device_name, "device_name", { max: 100 }).trim();
  if (!name) throw bad("device_name");
  if (b.platform !== "mac" && b.platform !== "ios") throw bad("platform");
  return { name, platform: b.platform };
}

function emailOf(v: unknown): string {
  const email = normaliseEmail(v);
  if (!email) throw bad("email");
  return email;
}

async function signedIn(env: Env, userId: string, d: { name: string; platform: Platform }, now: number): Promise<Response> {
  const { id, token } = await addDevice(env, userId, d.name, d.platform, now);
  return json({ ok: true, token, device_id: id, user: await userBody(env, userId) });
}

export async function apple(request: Request, env: Env, deps: Deps, ctx: ExecutionContext): Promise<Response> {
  if (!appleAvailable(env)) throw new HttpError("apple_unavailable", 503);
  const b = object(await readJson(request, MAX_BODY), ["identity_token", "nonce", "authorization_code", "device_name", "platform"]);
  const token = string(b.identity_token, "identity_token", { min: 1, max: 8192 });
  const nonce = string(b.nonce, "nonce", { min: 16, max: 256 });
  const code = nullable(b.authorization_code, (v) => string(v, "authorization_code", { min: 1, max: 2048 }));
  const d = device(b);

  // The app gives Apple the SHA-256 of the nonce and keeps the nonce itself, so a token
  // seen on its way can't be used without it.
  const who = await verifyIdentityToken(env, deps, token, { audience: env.APPLE_AUDIENCES.split(","), nonce: await sha256Hex(nonce) });
  const userId = await userForApple(env, who, deps.now());
  if (code) {
    // Only needed to revoke later, so signing in neither waits for it nor fails with it.
    ctx.waitUntil((async () => {
      const refresh = await refreshToken(env, deps, who.clientId, code);
      if (refresh) await saveAppleRefreshToken(env, userId, who.clientId, refresh);
    })().catch(() => {}));
  }
  return signedIn(env, userId, d, deps.now());
}

export async function emailStart(request: Request, env: Env, deps: Deps, ctx: ExecutionContext): Promise<Response> {
  const b = object(await readJson(request, MAX_BODY), ["email"]);
  await startEmailCode(env, deps, ctx, emailOf(b.email), clientIP(request));
  return json({ ok: true });
}

export async function emailVerify(request: Request, env: Env, deps: Deps): Promise<Response> {
  const b = object(await readJson(request, MAX_BODY), ["email", "code", "device_name", "platform"]);
  const email = emailOf(b.email);
  const code = string(b.code, "code", { max: 6, pattern: /^\d{6}$/ });
  const d = device(b);
  await checkEmailCode(env, deps, email, code);
  return signedIn(env, await userForEmail(env, email, deps.now()), d, deps.now());
}

export async function logout(env: Env, session: Session): Promise<Response> {
  await removeDevice(env, session);
  return json({ ok: true });
}
