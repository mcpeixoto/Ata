import { createExecutionContext, env, waitOnExecutionContext } from "cloudflare:test";
import { createLocalJWKSet, exportJWK, generateKeyPair, SignJWT, type JWTPayload } from "jose";
import { base64url, sha256Hex } from "../src/auth/tokens";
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
  "email_codes", "email_limits", "email_sends", "email_failures", "web_flows", "apple_token_uses"];

export const rows = (table: string) =>
  env.DB.prepare(`SELECT * FROM ${table}`).all<Record<string, any>>().then((r) => r.results);

export async function resetDB() {
  await env.DB.batch(TABLES.map((t) => env.DB.prepare(`DELETE FROM ${t}`)));
  for (const key of (await env.OAUTH_KV.list()).keys) await env.OAUTH_KV.delete(key.name);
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

/** `mail`: "none" is a deployment with no sender; "failing" one whose relay refuses every mail. */
export function harness(envOver: Partial<Env> = {}, opts: { mail?: "ok" | "none" | "failing"; ip?: string } = {}) {
  const mails: Mail[] = [];
  const clock = { now: NOW };
  const appleCalls: { path: string; form: Record<string, string> }[] = [];
  const handler = createHandler({
    now: () => clock.now,
    email: () => opts.mail === "none" ? null
      : opts.mail === "failing" ? { send: async () => { throw new Error("SMTP RCPT failed: 550"); } }
      : { send: async (m) => void mails.push(m) },
    appleKeys: () => appleJWKS,
    fetch: (async (input: RequestInfo | URL, init?: RequestInit) => {
      if (h.appleDown) throw new TypeError("network");
      const url = new URL(String(input));
      appleCalls.push({ path: url.pathname, form: Object.fromEntries(new URLSearchParams(String(init?.body))) });
      return Response.json(url.pathname === "/auth/token" ? { refresh_token: "r.apple-refresh" } : {});
    }) as typeof fetch,
  });
  // The rate limiters have their own test, through the real Worker.
  const testEnv: Env = { ...env, LIMITER_IP: undefined, LIMITER_AUTH: undefined, LIMITER_USER: undefined, ...envOver };

  async function raw(path: string, init: RequestInit = {}): Promise<Response> {
    const ctx = createExecutionContext();
    const req = new Request(new URL(path, "https://cloud.test"), init);
    const res = await handler.fetch(req as Parameters<typeof handler.fetch>[0], testEnv, ctx);
    await waitOnExecutionContext(ctx);
    return res;
  }

  async function call(method: string, path: string, opts: { token?: string; body?: unknown; headers?: Record<string, string> } = {}) {
    const res = await raw(path, {
      method,
      headers: { "CF-Connecting-IP": h.ip, ...(opts.token ? { Authorization: `Bearer ${opts.token}` } : {}), ...opts.headers },
      body: opts.body === undefined ? undefined
        : typeof opts.body === "string" || opts.body instanceof ReadableStream ? opts.body : JSON.stringify(opts.body),
    });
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

  const h = { appleDown: false, ip: opts.ip ?? "192.0.2.1", mails, clock, appleCalls, raw, fetch: call, lastCode, signIn, scheduled, env: testEnv };
  return h;
}

export type Harness = ReturnType<typeof harness>;

/** A browser: keeps cookies, posts forms as a page of ours would, and doesn't follow redirects. */
export class Browser {
  readonly cookies = new Map<string, string>();
  constructor(private readonly h: Harness, private readonly language = "en") {}

  private async send(path: string, init: RequestInit): Promise<Response> {
    const res = await this.h.raw(path, {
      ...init,
      headers: {
        "Accept-Language": this.language,
        Cookie: [...this.cookies].map(([k, v]) => `${k}=${v}`).join("; "),
        ...(init.headers as Record<string, string>),
      },
    });
    for (const c of res.headers.getSetCookie()) {
      const [pair] = c.split(";");
      const at = pair.indexOf("=");
      if (/Max-Age=0\b/.test(c)) this.cookies.delete(pair.slice(0, at));
      else this.cookies.set(pair.slice(0, at), pair.slice(at + 1));
    }
    return res;
  }

  get = (path: string) => this.send(path, {});
  post = (path: string, form: Record<string, string>, origin: string | null = "https://cloud.test") =>
    this.send(path, { method: "POST", body: new URLSearchParams(form), headers: origin === null ? {} : { Origin: origin } });
}

/** The value of a hidden field on one of our pages. */
export const field = (html: string, name: string) =>
  new RegExp(`name="${name}" value="([^"]*)"`).exec(html)![1].replace(/&#(\d+);/g, (_, n) => String.fromCharCode(Number(n)));

export const CLAUDE_REDIRECT = "https://claude.ai/api/mcp/auth_callback";
export const VERIFIER = "v".repeat(64);

/** Registers an AI app the way they do themselves. */
export async function registerApp(h: Harness, name = "Claude", redirect = CLAUDE_REDIRECT): Promise<string> {
  const { status, body } = await h.fetch("POST", "/oauth/register", {
    headers: { "Content-Type": "application/json" },
    body: { client_name: name, redirect_uris: [redirect], token_endpoint_auth_method: "none", grant_types: ["authorization_code", "refresh_token"], response_types: ["code"] },
  });
  if (status !== 201) throw new Error(`registration answered ${status}: ${JSON.stringify(body)}`);
  return body.client_id;
}

export async function authorizePath(clientId: string, over: Record<string, string> = {}): Promise<string> {
  const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(VERIFIER)));
  return `/authorize?${new URLSearchParams({
    response_type: "code", client_id: clientId, redirect_uri: CLAUDE_REDIRECT, state: "app-state", scope: "meetings:read offline_access",
    code_challenge: base64url(digest), code_challenge_method: "S256", resource: "https://cloud.test/mcp", ...over,
  })}`;
}

/** Signs the browser in by email from the sign-in page, and returns where it is sent back to. */
export async function signInOnPage(h: Harness, browser: Browser, page: string, email: string): Promise<string> {
  const flow = field(page, "flow");
  await browser.post("/auth/email/start", { flow, email });
  const res = await browser.post("/auth/email/verify", { flow, email, code: h.lastCode() });
  return res.headers.get("Location")!;
}

export const exchange = (h: Harness, clientId: string, form: Record<string, string>) =>
  h.fetch("POST", "/oauth/token", {
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({ client_id: clientId, ...form }).toString(),
  });

/** The whole way an AI app connects: register, sign in, allow, exchange the code. */
export async function connect(h: Harness, email: string, name = "Claude"): Promise<{ clientId: string; access: string; refresh: string }> {
  const clientId = await registerApp(h, name);
  const browser = new Browser(h);
  const back = await signInOnPage(h, browser, await (await browser.get(await authorizePath(clientId))).text(), email);
  const consent = await (await browser.get(back)).text();
  const res = await browser.post("/authorize", { handle: field(consent, "handle"), user: field(consent, "user"), decision: "approve" });
  const code = new URL(res.headers.get("Location")!).searchParams.get("code")!;
  const { body } = await exchange(h, clientId, { grant_type: "authorization_code", code, redirect_uri: CLAUDE_REDIRECT, code_verifier: VERIFIER });
  return { clientId, access: body.access_token, refresh: body.refresh_token };
}

/** One MCP call, as a client without a session makes it. */
export async function mcp(h: Harness, token: string | undefined, method: string, params: unknown = {}, headers: Record<string, string> = {}) {
  const res = await h.raw("/mcp", {
    method: "POST",
    headers: {
      "Content-Type": "application/json", Accept: "application/json, text/event-stream", Host: "cloud.test",
      ...(token ? { Authorization: `Bearer ${token}` } : {}), ...headers,
    },
    body: JSON.stringify({ jsonrpc: "2.0", id: 1, method, params }),
  });
  const text = await res.text();
  const data = /^data: (.*)$/m.exec(text)?.[1] ?? text;
  let body: any = null;
  try { body = JSON.parse(data); } catch { /* not every refusal is JSON */ }
  return { status: res.status, headers: res.headers, text, body };
}

export async function callTool(h: Harness, token: string, name: string, args: unknown = {}): Promise<{ text: string; isError: boolean }> {
  const { body, text } = await mcp(h, token, "tools/call", { name, arguments: args });
  if (!body?.result) throw new Error(`no result: ${text}`);
  return { text: body.result.content[0].text, isError: body.result.isError };
}

export interface Person {
  userId: string;
  device: string;
  mcp: string;
  refresh: string;
}

/** Someone with the app signed in and an AI app connected, both through the real flows. */
export async function makeUser(h: Harness, name: string): Promise<Person> {
  const { token, userId } = await h.signIn(`${name}@example.com`);
  const { access, refresh } = await connect(h, `${name}@example.com`);
  return { userId, device: token, mcp: access, refresh };
}

/** One meeting with the id everyone shares, and a person, all carrying `secret`. */
export async function seed(h: Harness, who: Person, secret: string) {
  const m = meeting({
    id: "shared-id", title: `${secret} title`, participants: [`${secret} person`], notes: `${secret} notes`, summary: `${secret} summary`,
    moments: [{ t: "00:10", line: `A: ${secret} line`, note: `${secret} moment` }],
    transcript: [{ t: "00:10", speaker: `${secret} person`, text: `${secret} text` }],
  });
  const people = [{ name: `${secret} person`, meetings: 1, last_seen_local: "2025-06-01 13:00" }];
  for (const [path, body] of [["/v1/meetings/shared-id", m], ["/v1/people", { schema_version: 1, people }]] as const) {
    const res = await h.fetch("PUT", path, { token: who.device, body });
    if (res.status !== 200) throw new Error(`seeding answered ${res.status}`);
  }
  return m;
}
