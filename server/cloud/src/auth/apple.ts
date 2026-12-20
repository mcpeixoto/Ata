// Sign in with Apple: checking identity tokens, and the refresh token that is kept only
// so that deleting the account can also revoke Ata's access at Apple.

import { errors, importPKCS8, jwtVerify, SignJWT } from "jose";
import type { Deps, Env } from "../env";
import { HttpError } from "../http";
import { sha256Hex } from "./tokens";

const APPLE = "https://appleid.apple.com";
const TIMEOUT_MS = 10_000;

/** Off until the Services ID exists; a placeholder from wrangler.toml is not one. */
export const appleAvailable = (env: Env) => /^[^<\s]/.test(env.APPLE_SERVICES_ID ?? "");

export interface AppleIdentity {
  sub: string;
  /** The client the token was issued to; Apple wants the same one when revoking. */
  clientId: string;
  /** Only when Apple says it checked the address. It can be missing, and often is. */
  email: string | null;
}

// Failing to reach Apple's keys is our problem, not a bad token.
const KEYS_UNAVAILABLE = new Set(["ERR_JWKS_TIMEOUT", "ERR_JWKS_INVALID", "ERR_JOSE_GENERIC"]);

/**
 * Checks an identity token and uses it up: the same token never signs in twice.
 * `nonce` is the value the token must carry.
 */
export async function verifyIdentityToken(
  env: Env, deps: Deps, token: string, opts: { audience: string[]; nonce: string },
): Promise<AppleIdentity> {
  const invalid = () => new HttpError("invalid_token", 401);
  const { payload } = await jwtVerify(token, deps.appleKeys(), {
    issuer: APPLE,
    audience: opts.audience,
    algorithms: ["RS256", "ES256"],
    requiredClaims: ["sub", "aud", "exp", "nonce"],
    currentDate: new Date(deps.now()),
  }).catch((e) => {
    if (e instanceof errors.JOSEError && !KEYS_UNAVAILABLE.has(e.code)) throw invalid();
    throw e;
  });
  if (payload.nonce !== opts.nonce || typeof payload.aud !== "string" || !payload.sub) throw invalid();

  const use = await env.DB.prepare("INSERT INTO apple_token_uses (token_hash, expires_at) VALUES (?1, ?2) ON CONFLICT DO NOTHING")
    .bind(await sha256Hex(token), payload.exp! * 1000).run();
  if (use.meta.changes === 0) throw invalid();

  const verified = payload.email_verified === true || payload.email_verified === "true";
  return { sub: payload.sub, clientId: payload.aud, email: verified && typeof payload.email === "string" ? payload.email : null };
}

/** The signed JWT Apple takes in place of a client secret. */
async function clientSecret(env: Env, clientId: string, now: number): Promise<string> {
  const key = await importPKCS8(env.APPLE_PRIVATE_KEY!.replace(/\\n/g, "\n"), "ES256");
  const seconds = Math.floor(now / 1000);
  return new SignJWT({})
    .setProtectedHeader({ alg: "ES256", kid: env.APPLE_KEY_ID })
    .setIssuer(env.APPLE_TEAM_ID)
    .setIssuedAt(seconds)
    .setExpirationTime(seconds + 300)
    .setAudience(APPLE)
    .setSubject(clientId)
    .sign(key);
}

async function call(env: Env, deps: Deps, path: string, clientId: string, form: Record<string, string>): Promise<Response> {
  return deps.fetch(APPLE + path, {
    method: "POST",
    body: new URLSearchParams({ client_id: clientId, client_secret: await clientSecret(env, clientId, deps.now()), ...form }),
    signal: AbortSignal.timeout(TIMEOUT_MS),
  });
}

/** Trades the authorization code for a refresh token. Null without a key, or when Apple refuses. */
export async function refreshToken(
  env: Env, deps: Deps, clientId: string, code: string, redirectUri?: string,
): Promise<string | null> {
  if (!env.APPLE_PRIVATE_KEY) return null;
  const res = await call(env, deps, "/auth/token", clientId, {
    grant_type: "authorization_code", code, ...(redirectUri ? { redirect_uri: redirectUri } : {}),
  });
  if (!res.ok) return null;
  const { refresh_token } = await res.json<{ refresh_token?: unknown }>();
  return typeof refresh_token === "string" ? refresh_token : null;
}

export async function revoke(env: Env, deps: Deps, clientId: string, token: string): Promise<void> {
  if (!env.APPLE_PRIVATE_KEY) return;
  await call(env, deps, "/auth/revoke", clientId, { token, token_type_hint: "refresh_token" });
}
