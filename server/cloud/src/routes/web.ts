// What a person sees in the browser when they connect an AI app: /authorize, and signing
// in on the way there. OAuth itself is the library's (src/oauth.ts).

import { AuthorizationError, CimdFetchError } from "@cloudflare/workers-oauth-provider";
import { saveAppleRefreshToken, userBody, userExists, userForApple, userForEmail } from "../accounts";
import { appleAvailable, refreshToken, verifyIdentityToken } from "../auth/apple";
import { checkEmailCode, normaliseEmail, startEmailCode } from "../auth/email-code";
import { newSecret, sha256Hex } from "../auth/tokens";
import type { Deps, Env } from "../env";
import { clientIP, HttpError } from "../http";
import { authorizationServer, revokeAllGrants, SCOPES } from "../oauth";
import { codePage, consentPage, errorPage, signInPage, stringsFor, type PageError } from "../pages";

const SESSION_COOKIE = "__Host-ata-session";
const SESSION_TTL = 60 * 60_000;
const FLOW_TTL = 15 * 60_000;
const MAX_FORM = 32_768;

const html = (body: string, status = 200, headers = new Headers()) => {
  headers.set("Content-Type", "text/html; charset=utf-8");
  headers.set("Cache-Control", "no-store");
  headers.set("X-Content-Type-Options", "nosniff");
  headers.set("X-Frame-Options", "DENY");
  // Not `no-referrer`: browsers would then send `Origin: null` with our own forms. And no
  // `form-action`: it would also stop the redirect back to the AI app after "Allow".
  headers.set("Referrer-Policy", "same-origin");
  headers.set("Content-Security-Policy", "default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; frame-ancestors 'none'");
  return new Response(body, { status, headers });
};

const redirect = (to: string, headers = new Headers(), status = 303) => {
  headers.set("Location", to);
  headers.set("Cache-Control", "no-store");
  return new Response(null, { status, headers });
};

/** Ends the request with a page that says what went wrong. */
class PageStop extends Error {
  constructor(readonly error: PageError, readonly status = 400) {
    super(error);
  }
}

function cookie(request: Request, name: string): string | null {
  for (const part of (request.headers.get("Cookie") ?? "").split(";")) {
    const [k, v] = part.trim().split("=", 2);
    if (k === name && v) return v;
  }
  return null;
}

async function form(request: Request, env: Env): Promise<URLSearchParams> {
  // Only our own pages post here. Browsers always send Origin with a form.
  if (request.headers.get("Origin") !== new URL(env.ISSUER).origin) throw new PageStop("expired", 403);
  return readForm(request);
}

async function readForm(request: Request): Promise<URLSearchParams> {
  if (Number(request.headers.get("Content-Length") ?? 0) > MAX_FORM) throw new PageStop("expired", 413);
  const text = await request.text();
  if (text.length > MAX_FORM) throw new PageStop("expired", 413);
  return new URLSearchParams(text);
}

// MARK: Signing in

interface Flow {
  state: string;
  nonce: string;
  return_to: string;
}

// One cookie per sign-in, so two tabs don't undo each other. `SameSite=None` because Apple
// posts its answer from its own site.
const flowCookie = async (state: string) => `__Host-ata-flow-${(await sha256Hex(state)).slice(0, 12)}`;

/** Remembers where to go back to, tied to this browser. */
async function beginFlow(env: Env, now: number, returnTo: string, headers: Headers): Promise<string> {
  const state = newSecret();
  await env.DB.prepare("INSERT INTO web_flows (state_hash, nonce, return_to, expires_at) VALUES (?1, ?2, ?3, ?4)")
    .bind(await sha256Hex(state), newSecret(), returnTo, now + FLOW_TTL).run();
  headers.append("Set-Cookie", `${await flowCookie(state)}=${state}; Path=/; Secure; HttpOnly; SameSite=None; Max-Age=${FLOW_TTL / 1000}`);
  return state;
}

/**
 * The flow of a sign-in step. The cookie must match: otherwise someone could have another
 * person's browser finish a sign-in to their own account, and feed that person's AI app
 * meetings of their choosing.
 */
async function flowOf(request: Request, env: Env, now: number, state: string | null): Promise<Flow> {
  if (!state || cookie(request, await flowCookie(state)) !== state) throw new PageStop("expired");
  const row = await env.DB.prepare("SELECT nonce, return_to FROM web_flows WHERE state_hash = ?1 AND expires_at > ?2")
    .bind(await sha256Hex(state), now).first<{ nonce: string; return_to: string }>();
  if (!row) throw new PageStop("expired");
  return { state, ...row };
}

/** Uses the flow up, signs the browser in and goes back to /authorize. */
async function finishFlow(env: Env, now: number, flow: Flow, userId: string): Promise<Response> {
  const used = await env.DB.prepare("DELETE FROM web_flows WHERE state_hash = ?1").bind(await sha256Hex(flow.state)).run();
  if (used.meta.changes === 0) throw new PageStop("expired");
  const token = newSecret();
  const made = await env.DB.prepare(
    "INSERT INTO web_sessions (token_hash, user_id, expires_at) SELECT ?1, ?2, ?3 WHERE EXISTS (SELECT 1 FROM users WHERE id = ?2)",
  ).bind(await sha256Hex(token), userId, now + SESSION_TTL).run();
  if (made.meta.changes === 0) throw new PageStop("expired");
  const headers = new Headers();
  headers.append("Set-Cookie", `${await flowCookie(flow.state)}=; Path=/; Secure; HttpOnly; SameSite=None; Max-Age=0`);
  headers.append("Set-Cookie", `${SESSION_COOKIE}=${token}; Path=/; Secure; HttpOnly; SameSite=Lax; Max-Age=${SESSION_TTL / 1000}`);
  return redirect(flow.return_to, headers);
}

async function sessionUser(request: Request, env: Env, now: number): Promise<string | null> {
  const token = cookie(request, SESSION_COOKIE);
  if (!token) return null;
  return env.DB.prepare("SELECT user_id FROM web_sessions WHERE token_hash = ?1 AND expires_at > ?2")
    .bind(await sha256Hex(token), now).first<string>("user_id");
}

const appleCallback = (env: Env) => `${env.ISSUER}/auth/apple/callback`;

async function appleStart(request: Request, url: URL, env: Env, now: number): Promise<Response> {
  const flow = await flowOf(request, env, now, url.searchParams.get("flow"));
  const to = new URL("https://appleid.apple.com/auth/authorize");
  to.search = new URLSearchParams({
    client_id: env.APPLE_SERVICES_ID, redirect_uri: appleCallback(env), response_type: "code id_token",
    // The address lets someone who signed in to the app by email reach the same account.
    response_mode: "form_post", scope: "email", state: flow.state, nonce: flow.nonce,
  }).toString().replace(/\+/g, "%20");
  return redirect(to.toString());
}

async function appleReturn(request: Request, env: Env, deps: Deps, ctx: ExecutionContext): Promise<Response> {
  // Posted by Apple's site, so there is no Origin of ours to check: the state and its cookie do it.
  const f = await readForm(request);
  const flow = await flowOf(request, env, deps.now(), f.get("state"));
  const token = f.get("id_token");
  if (f.get("error") || !token) return html(signInPage(stringsFor(request), flow.state, true, "apple"), 400);
  const who = await verifyIdentityToken(env, deps, token, { audience: [env.APPLE_SERVICES_ID], nonce: flow.nonce }).catch((e) => {
    throw e instanceof HttpError ? new PageStop("apple") : e;
  });
  const userId = await userForApple(env, who, deps.now());
  const code = f.get("code");
  if (code) {
    ctx.waitUntil((async () => {
      const refresh = await refreshToken(env, deps, who.clientId, code, appleCallback(env));
      if (refresh) await saveAppleRefreshToken(env, userId, who.clientId, refresh, true);
    })().catch(() => {}));
  }
  return finishFlow(env, deps.now(), flow, userId);
}

const PAGE_ERRORS = new Set(["invalid_code", "code_expired", "too_many_attempts", "rate_limited", "email_unavailable"]);
function pageError(e: unknown): { error: PageError; status: number } {
  if (e instanceof HttpError && PAGE_ERRORS.has(e.code)) return { error: e.code as PageError, status: e.status };
  throw e;
}

async function emailStart(request: Request, env: Env, deps: Deps, ctx: ExecutionContext): Promise<Response> {
  const t = stringsFor(request);
  const f = await form(request, env);
  const flow = await flowOf(request, env, deps.now(), f.get("flow"));
  const typed = f.get("email");
  if (typed === null) return html(signInPage(t, flow.state, appleAvailable(env))); // "Use another email"
  const email = normaliseEmail(typed);
  if (!email) return html(signInPage(t, flow.state, appleAvailable(env), "email"), 400);
  try {
    await startEmailCode(env, deps, ctx, email, clientIP(request));
  } catch (e) {
    const { error, status } = pageError(e);
    // Refused before any code was sent: "ask for a new one" would be the wrong advice.
    const shown: PageError = error === "too_many_attempts" ? "locked" : error;
    return html(signInPage(t, flow.state, appleAvailable(env), shown), status);
  }
  return html(codePage(t, flow.state, email));
}

async function emailVerify(request: Request, env: Env, deps: Deps): Promise<Response> {
  const t = stringsFor(request);
  const f = await form(request, env);
  const flow = await flowOf(request, env, deps.now(), f.get("flow"));
  const email = normaliseEmail(f.get("email"));
  if (!email) return html(signInPage(t, flow.state, appleAvailable(env), "email"), 400);
  try {
    const code = f.get("code")?.trim() ?? "";
    if (!/^\d{6}$/.test(code)) throw new HttpError("invalid_code", 401);
    await checkEmailCode(env, deps, email, code);
  } catch (e) {
    const { error, status } = pageError(e);
    return html(codePage(t, flow.state, email, error), status);
  }
  return finishFlow(env, deps.now(), flow, await userForEmail(env, email, deps.now()));
}

async function switchAccount(request: Request, env: Env): Promise<Response> {
  const f = await form(request, env);
  const returnTo = f.get("return_to") ?? "";
  if (!returnTo.startsWith("/authorize?")) throw new PageStop("expired");
  const token = cookie(request, SESSION_COOKIE);
  if (token) await env.DB.prepare("DELETE FROM web_sessions WHERE token_hash = ?1").bind(await sha256Hex(token)).run();
  return redirect(returnTo, new Headers({ "Set-Cookie": `${SESSION_COOKIE}=; Path=/; Secure; HttpOnly; SameSite=Lax; Max-Age=0` }));
}

// MARK: Allowing the app

async function authorize(request: Request, url: URL, env: Env, deps: Deps): Promise<Response> {
  const t = stringsFor(request);
  const oauth = authorizationServer.getOAuthApi(env);
  const asked = await oauth.parseAuthRequest(request);
  const returnTo = url.pathname + url.search;
  const userId = await sessionUser(request, env, deps.now());
  if (!userId) {
    const headers = new Headers();
    const flow = await beginFlow(env, deps.now(), returnTo, headers);
    return html(signInPage(t, flow, appleAvailable(env)), 200, headers);
  }
  const details = await oauth.describeConsent(asked);
  const { handle, headers } = await oauth.beginConsent(asked);
  const { email_hint } = await userBody(env, userId);
  return html(consentPage(t, details, { handle, user: userId, userHint: email_hint, returnTo }), 200, headers);
}

async function decide(request: Request, env: Env, deps: Deps): Promise<Response> {
  const f = await form(request, env);
  const oauth = authorizationServer.getOAuthApi(env);
  const handle = f.get("handle") ?? "";
  if (f.get("decision") !== "approve") {
    const denied = await oauth.denyConsent(request, handle);
    return redirect(denied.redirectTo, denied.headers, 302);
  }
  const userId = await sessionUser(request, env, deps.now());
  // The account the page named, not one signed in since in another tab.
  if (!userId || f.get("user") !== userId) throw new PageStop("expired");

  const approved = await oauth.approveConsent(request, handle);
  const asked = approved.request;
  // Reading meetings is what the page describes and all there is to grant.
  const scope = SCOPES.filter((s) => s === "meetings:read" || asked.scope.includes(s));
  const { clientName } = await oauth.describeConsent(asked);
  const { redirectTo } = await oauth.completeAuthorization({
    request: asked, userId, metadata: { client_name: clientName.slice(0, 200) }, scope, props: { userId },
  });
  // The account may have been deleted while this ran, after its other grants were revoked.
  if (!(await userExists(env, userId))) {
    await revokeAllGrants(env, userId);
    throw new PageStop("expired");
  }
  return redirect(redirectTo, approved.headers, 302);
}

export async function web(request: Request, url: URL, env: Env, deps: Deps, ctx: ExecutionContext): Promise<Response> {
  try {
    if (url.pathname.startsWith("/auth/apple/") && !appleAvailable(env)) throw new PageStop("apple_unavailable", 503);
    switch (`${request.method} ${url.pathname}`) {
      case "GET /authorize": return await authorize(request, url, env, deps);
      case "POST /authorize": return await decide(request, env, deps);
      case "GET /auth/apple/start": return await appleStart(request, url, env, deps.now());
      case "POST /auth/apple/callback": return await appleReturn(request, env, deps, ctx);
      case "POST /auth/email/start": return await emailStart(request, env, deps, ctx);
      case "POST /auth/email/verify": return await emailVerify(request, env, deps);
      case "POST /auth/switch": return await switchAccount(request, env);
    }
  } catch (e) {
    const t = stringsFor(request);
    if (e instanceof PageStop) return html(errorPage(t, e.error), e.status);
    // Only set once the app and its exact address were checked; otherwise never redirect.
    if (e instanceof AuthorizationError && e.redirectTo) return redirect(e.redirectTo, new Headers(), 302);
    if (e instanceof AuthorizationError) return html(errorPage(t, request.method === "POST" ? "expired" : "app"), 400);
    if (e instanceof CimdFetchError) return html(errorPage(t, "app"), 400);
    throw e;
  }
  throw new HttpError("not_found", 404);
}
