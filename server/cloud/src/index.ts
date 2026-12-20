// ata-cloud: optional account and sync for Ata. Holds the text of meetings people chose
// to sync (never audio, never voice prints), so an AI app they connect can read it.
//
// Nothing is logged here, on purpose: a log line could carry someone's meeting.

import { createRemoteJWKSet } from "jose";
import { senderFor } from "./email";
import type { Deps, Env } from "./env";
import { fail, HttpError, json } from "./http";

const appleKeys = createRemoteJWKSet(new URL("https://appleid.apple.com/auth/keys"));

const defaultDeps: Deps = {
  now: () => Date.now(),
  email: (env) => senderFor(env),
  appleKeys: () => appleKeys,
  fetch: (input, init) => fetch(input, init),
};

async function route(request: Request, _env: Env, _deps: Deps, _ctx: ExecutionContext): Promise<Response> {
  const { pathname } = new URL(request.url);
  if (pathname === "/health") return json({ ok: true, service: "ata-cloud" });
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
  } satisfies ExportedHandler<Env>;
}

export default createHandler();
