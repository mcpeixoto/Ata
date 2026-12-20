import type { Session } from "../accounts";
import type { Env } from "../env";
import { json } from "../http";
import { authorizationServer, grantsOf } from "../oauth";

const iso = (seconds: number) => new Date(seconds * 1000).toISOString();

/** The AI apps this person connected. */
export async function connections(env: Env, s: Session): Promise<Response> {
  const grants = await grantsOf(env, s.userId);
  return json({
    ok: true,
    connections: grants.sort((a, b) => b.createdAt - a.createdAt).map((g) => ({
      id: g.id,
      client_id: g.clientId,
      client_name: typeof g.metadata?.client_name === "string" ? g.metadata.client_name : g.clientId,
      created_at: iso(g.createdAt),
      expires_at: g.expiresAt === undefined ? null : iso(g.expiresAt),
    })),
  });
}

/** Grants are stored under their user, so another person's id finds nothing here. */
export async function disconnect(env: Env, s: Session, id: string): Promise<Response> {
  await authorizationServer.getOAuthApi(env).revokeGrant(id, s.userId);
  return json({ ok: true });
}
