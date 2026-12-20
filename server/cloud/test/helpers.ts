import { createExecutionContext, env, waitOnExecutionContext } from "cloudflare:test";
import { createLocalJWKSet, exportJWK, generateKeyPair, SignJWT, type JWTPayload } from "jose";
import { sha256Hex } from "../src/auth/tokens";
import type { Mail } from "../src/email";
import type { Env } from "../src/env";
import { createHandler } from "../src/index";
import type { CloudMeeting } from "../src/schema/cloud-meeting";

export const NOW = Date.parse("2026-12-20T10:00:00.000Z");
export const MINUTE = 60_000;
export const DAY = 86_400_000;

export function meeting(over: Partial<CloudMeeting> = {}): CloudMeeting {
  return {
    schema_version: 1,
    id: "agent-mid",
    title: "Budget review",
    started_at: "2025-06-01T12:00:00Z",
    started_local: "2025-06-01 13:00",
    duration_s: 600,
    app: "Zoom",
    category: "work",
    participants: ["Alex", "Rita Almeida"],
    has_transcript: true,
    summary: "We agreed the next steps.",
    notes: "Lembrar de enviar a ata.",
    moments: [{ t: "00:10", line: "Rita Almeida: O orçamento ficou aprovado", note: "check the budget" }],
    transcript: [{ t: "00:10", speaker: "Rita Almeida", text: "O orçamento ficou aprovado" }],
    updated_at: "2026-12-20T10:00:00.000Z",
    ...over,
  };
}

export const iso = (t: number) => new Date(t).toISOString();

/** Children first: the tables reference users. */
const TABLES = ["meeting_search", "meeting_text", "meetings", "people", "web_sessions", "devices", "users",
  "email_codes", "web_flows", "apple_token_uses"];

export const rows = (table: string) =>
  env.DB.prepare(`SELECT * FROM ${table}`).all<Record<string, any>>().then((r) => r.results);

export async function resetDB() {
  await env.DB.batch(TABLES.map((t) => env.DB.prepare(`DELETE FROM ${t}`)));
}

export async function addUser(id: string) {
  await env.DB.prepare("INSERT INTO users (id, created_at) VALUES (?1, ?2)").bind(id, NOW).run();
}

export const NONCE = "a-nonce-the-app-made-up";
const appleKeys = await generateKeyPair("RS256");
const appleJWKS = createLocalJWKSet({ keys: [{ ...(await exportJWK(appleKeys.publicKey)), kid: "apple-1", alg: "RS256" }] });

/** An identity token as Apple signs it. Each is different, as Apple's are. */
export async function identityToken(over: JWTPayload = {}, opts: { key?: CryptoKey } = {}): Promise<string> {
  return new SignJWT({
    iss: "https://appleid.apple.com", aud: "ai.interactive.ata", sub: "001.apple-user",
    iat: NOW / 1000, exp: NOW / 1000 + 600, nonce: await sha256Hex(NONCE), jti: crypto.randomUUID(), ...over,
  }).setProtectedHeader({ alg: "RS256", kid: "apple-1" }).sign(opts.key ?? appleKeys.privateKey);
}

export function harness(envOver: Partial<Env> = {}) {
  const mails: Mail[] = [];
  const clock = { now: NOW };
  const appleCalls: { path: string; form: Record<string, string> }[] = [];
  const handler = createHandler({
    now: () => clock.now,
    email: () => ({ send: async (m) => void mails.push(m) }),
    appleKeys: () => appleJWKS,
    fetch: (async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = new URL(String(input));
      appleCalls.push({ path: url.pathname, form: Object.fromEntries(new URLSearchParams(String(init?.body))) });
      return Response.json(url.pathname === "/auth/token" ? { refresh_token: "r.apple-refresh" } : {});
    }) as typeof fetch,
  });
  // The rate limiters have their own test, through the real Worker.
  const testEnv: Env = { ...env, LIMITER_IP: undefined, LIMITER_AUTH: undefined, LIMITER_USER: undefined, ...envOver };

  async function call(method: string, path: string, opts: { token?: string; body?: unknown; headers?: Record<string, string> } = {}) {
    const ctx = createExecutionContext();
    const req = new Request(`https://cloud.test${path}`, {
      method,
      headers: { ...(opts.token ? { Authorization: `Bearer ${opts.token}` } : {}), ...opts.headers },
      body: opts.body === undefined ? undefined : typeof opts.body === "string" || opts.body instanceof ReadableStream ? opts.body : JSON.stringify(opts.body),
    });
    const res = await handler.fetch(req as Parameters<typeof handler.fetch>[0], testEnv, ctx);
    await waitOnExecutionContext(ctx);
    const text = await res.text();
    return { status: res.status, headers: res.headers, text, body: JSON.parse(text) as any };
  }

  const lastCode = () => /\d{6}/.exec(mails[mails.length - 1].text)![0];

  /** Signs in by email, the whole way. */
  async function signIn(email: string, device_name = "Mac", platform = "mac"): Promise<{ token: string; userId: string }> {
    await call("POST", "/v1/auth/email/start", { body: { email } });
    const { body } = await call("POST", "/v1/auth/email/verify", { body: { email, code: lastCode(), device_name, platform } });
    return { token: body.token, userId: body.user.id };
  }

  const scheduled = () => handler.scheduled({} as ScheduledController, testEnv);

  return { mails, clock, appleCalls, fetch: call, lastCode, signIn, scheduled, env: testEnv };
}
