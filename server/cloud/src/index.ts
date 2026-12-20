// ata-cloud: optional account and sync for Ata. Holds the text of meetings people chose
// to sync (never audio, never voice prints), so an AI app they connect can read it.
//
// Nothing is logged here, on purpose: a log line could carry someone's meeting.

import { createRemoteJWKSet } from "jose";
import { authenticate, purgeExpired, purgeTombstones } from "./accounts";
import { senderFor } from "./email";
import type { Deps, Env } from "./env";
import { fail, HttpError, json } from "./http";
import { authorizationServer, mcpResource, sweepGrants } from "./oauth";
import { account, deleteAccount, exportAccount } from "./routes/account";
import { connections, disconnect } from "./routes/connections";
import { apple, emailStart, emailVerify, logout } from "./routes/auth";
import { deleteMeeting, getMeeting, listChanges, putMeeting } from "./routes/meetings";
import { putPeople } from "./routes/people";
import { web } from "./routes/web";

const appleKeys = createRemoteJWKSet(new URL("https://appleid.apple.com/auth/keys"));

const defaultDeps: Deps = {
  now: () => Date.now(),
  email: (env) => senderFor(env),
  appleKeys: () => appleKeys,
  fetch: (input, init) => fetch(input, init),
};

async function limit(limiter: RateLimit | undefined, key: string): Promise<void> {
  if (limiter && !(await limiter.limit({ key })).success) throw new HttpError("rate_limited", 429);
}

/** Only the limiter's key; it is never stored. */
const clientIP = (request: Request) => request.headers.get("CF-Connecting-IP") ?? "unknown";

async function route(request: Request, env: Env, deps: Deps, ctx: ExecutionContext): Promise<Response> {
  const url = new URL(request.url);
  const path = url.pathname;
  if (path === "/health") return json({ ok: true, service: "ata-cloud" });
  if (path === "/mcp" || path.startsWith("/mcp/") || path.startsWith("/.well-known/oauth-protected-resource")) {
    return mcpResource.fetch(request, env, ctx);
  }
  if (path === "/authorize" || path.startsWith("/auth/")) {
    await limit(path === "/authorize" ? env.LIMITER_IP : env.LIMITER_AUTH, clientIP(request));
    return web(request, url, env, deps, ctx);
  }
  if (path.startsWith("/v1/")) return api(request, url, env, deps, ctx);
  // Its metadata, tokens, registration and revocation; a 404 for the rest. Not limited by
  // IP: an AI company's servers make these calls for everyone who uses it.
  if (path.startsWith("/oauth/") || path.startsWith("/.well-known/")) return authorizationServer.fetch(request, env, ctx);
  return fail("not_found", 404);
}

async function api(request: Request, url: URL, env: Env, deps: Deps, ctx: ExecutionContext): Promise<Response> {
  const ip = clientIP(request);
  const path = url.pathname;
  const call = `${request.method} ${path}`;

  if (path.startsWith("/v1/auth/")) {
    await limit(env.LIMITER_AUTH, ip);
    switch (call) {
      case "POST /v1/auth/apple": return apple(request, env, deps, ctx);
      case "POST /v1/auth/email/start": return emailStart(request, env, deps, ctx);
      case "POST /v1/auth/email/verify": return emailVerify(request, env, deps);
    }
  }

  const session = await authenticate(request, env, deps.now());
  if (!session) {
    // Counted only here, so a long first sync isn't held to the limit meant for guessing.
    await limit(env.LIMITER_IP, ip);
    return fail("unauthorized", 401);
  }
  await limit(env.LIMITER_USER, `u:${session.userId}`);

  switch (call) {
    case "POST /v1/auth/logout": return logout(env, session);
    case "GET /v1/account": return account(env, session);
    case "DELETE /v1/account": return deleteAccount(request, env, deps, session);
    case "GET /v1/account/export": return exportAccount(url, env, session);
    case "GET /v1/connections": return connections(env, session);
    case "GET /v1/meetings": return listChanges(url, env, session);
    case "PUT /v1/people": return putPeople(request, env, session);
  }
  const grant = /^\/v1\/connections\/([A-Za-z0-9_-]{1,100})$/.exec(path)?.[1];
  if (grant && request.method === "DELETE") return disconnect(env, session, grant);
  // The id is one path segment, percent-encoded: ids are folder names, with spaces and accents.
  const id = /^\/v1\/meetings\/([^/]+)$/.exec(path)?.[1];
  if (id) {
    switch (request.method) {
      case "PUT": return putMeeting(request, id, env, deps, session);
      case "GET": return getMeeting(id, env, session);
      case "DELETE": return deleteMeeting(url, id, env, deps, session);
    }
  }
  return fail("not_found", 404);
}

export function createHandler(overrides: Partial<Deps> = {}) {
  const deps: Deps = { ...defaultDeps, ...overrides };
  return {
    async fetch(request, env, ctx) {
      try {
        return await route(request, env, deps, ctx);
      } catch (e) {
        if (e instanceof HttpError) return fail(e.code, e.status, e.extra);
        return fail("internal_error", 500);
      }
    },
    async scheduled(_event, env) {
      const now = deps.now();
      const done = await Promise.allSettled([purgeExpired(env, now), purgeTombstones(env, now), sweepGrants(env)]);
      // One failing doesn't stop the others, but the run still counts as failed.
      if (done.some((r) => r.status === "rejected")) throw new Error("the nightly clean-up did not finish");
    },
  } satisfies ExportedHandler<Env>;
}

export default createHandler();
