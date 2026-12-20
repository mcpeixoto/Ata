// The OAuth side, for AI apps connecting to /mcp. Not routed yet: for now the account
// routes use it to list and revoke what a person has connected. Grants and tokens live in
// OAUTH_KV, hashed and encrypted by the library.

import { OAuthAuthorizationServer } from "@cloudflare/workers-oauth-provider";
import { env } from "cloudflare:workers";
import type { Env } from "./env";

export const SCOPES = ["meetings:read", "offline_access"];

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

/** Disconnects every AI app this person connected. */
export async function revokeAllGrants(env: Env, userId: string): Promise<void> {
  const api = authorizationServer.getOAuthApi(env);
  let cursor: string | undefined;
  do {
    const page = await api.listUserGrants(userId, { cursor });
    for (const grant of page.items) await api.revokeGrant(grant.id, userId);
    cursor = page.cursor;
  } while (cursor);
}

const SWEEP_CURSOR = "maintenance:sweep-cursor";

/** KV expires tokens by itself; this catches what it missed, a batch a day from where it stopped. */
export async function sweepGrants(env: Env): Promise<void> {
  const cursor = (await env.OAUTH_KV.get(SWEEP_CURSOR)) ?? undefined;
  const result = await authorizationServer.purgeExpiredData(env, { batchSize: 100, cursor });
  if (result.cursor) await env.OAUTH_KV.put(SWEEP_CURSOR, result.cursor);
  else if (cursor) await env.OAUTH_KV.delete(SWEEP_CURSOR);
}
