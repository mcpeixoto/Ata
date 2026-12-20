// The OAuth side, for AI apps connecting to /mcp: this Worker both issues the tokens and
// accepts them. Grants and tokens live in OAUTH_KV, hashed and encrypted by the library.

import { insufficientScope, OAuthAuthorizationServer, OAuthResourceServer, type GrantSummary } from "@cloudflare/workers-oauth-provider";
import { createMcpHandler } from "agents/mcp/server";
import { env } from "cloudflare:workers";
import type { Env } from "./env";
import { fail, HttpError, readBody } from "./http";
import { createServer } from "./mcp/server";

export const SCOPES = ["meetings:read", "offline_access"];
const MAX_MCP_BODY = 1_000_000;

export const authorizationServer = new OAuthAuthorizationServer<Env>({
  issuer: env.ISSUER,
  resources: [env.MCP_RESOURCE],
  scopesSupported: SCOPES,
  clientIdMetadataDocumentEnabled: true,
  clientRegistrationEndpoint: "/oauth/register",
  accessTokenTTL: 3600,
  refreshTokenTTL: 90 * 86400,
  refreshTokenIdleTTL: 90 * 86400,
});

const host = new URL(env.ISSUER).hostname;
const mcpHandler = createMcpHandler(createServer, {
  route: "/mcp",
  allowedHostnames: [host],
  allowedOriginHostnames: [host, "claude.ai", "chatgpt.com"],
});

export const mcpResource = new OAuthResourceServer<Env, { userId: string }>({
  resourceMetadata: { resource: env.MCP_RESOURCE, authorization_servers: [env.ISSUER], resource_name: "Ata" },
  requiredScopes: ["meetings:read"],
  validateToken: (env) => (resource, token) => authorizationServer.validateToken<{ userId: string }>(resource, token, env),
  handler: {
    async fetch(request, env, ctx) {
      if (!ctx.auth.scope.includes("meetings:read")) return insufficientScope(ctx.auth, ["meetings:read"]);
      // By person, not by IP: one AI company's servers call for everyone who uses it.
      if (env.LIMITER_USER && !(await env.LIMITER_USER.limit({ key: `m:${ctx.props.userId}` })).success) return fail("rate_limited", 429);
      // A tool call is a few words. Nothing here needs a body anywhere near this. The bytes
      // are counted as they arrive: a chunked body has no Content-Length to check.
      if (request.body) {
        try {
          request = new Request(request, { body: await readBody(request, MAX_MCP_BODY) });
        } catch (e) {
          if (e instanceof HttpError) return fail(e.code, e.status);
          throw e;
        }
      }
      return mcpHandler(request, env, ctx);
    },
  },
});

export async function grantsOf(env: Env, userId: string): Promise<GrantSummary[]> {
  const api = authorizationServer.getOAuthApi(env);
  const grants: GrantSummary[] = [];
  let cursor: string | undefined;
  do {
    const page = await api.listUserGrants(userId, { cursor });
    grants.push(...page.items);
    cursor = page.cursor;
  } while (cursor);
  return grants;
}

/** Disconnects every AI app this person connected. */
export async function revokeAllGrants(env: Env, userId: string): Promise<void> {
  const api = authorizationServer.getOAuthApi(env);
  for (const grant of await grantsOf(env, userId)) await api.revokeGrant(grant.id, userId);
}

const SWEEP_CURSOR = "maintenance:sweep-cursor";

/** KV expires tokens by itself; this catches what it missed, a batch a day from where it stopped. */
export async function sweepGrants(env: Env): Promise<void> {
  const cursor = (await env.OAUTH_KV.get(SWEEP_CURSOR)) ?? undefined;
  const result = await authorizationServer.purgeExpiredData(env, { batchSize: 100, cursor });
  if (result.cursor) await env.OAUTH_KV.put(SWEEP_CURSOR, result.cursor);
  else if (cursor) await env.OAUTH_KV.delete(SWEEP_CURSOR);
}
