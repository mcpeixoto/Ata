import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { addDevice } from "../src/accounts";
import { authorizationServer } from "../src/oauth";
import { DAY, harness, iso, meeting, NOW, resetDB, rows } from "./helpers";

beforeEach(resetDB);

type H = ReturnType<typeof harness>;
const put = (h: H, token: string, over: Parameters<typeof meeting>[0] = {}) => {
  const m = meeting(over);
  return h.fetch("PUT", `/v1/meetings/${encodeURIComponent(m.id)}`, { token, body: m });
};
const remove = (h: H, token: string) => h.fetch("DELETE", "/v1/account", { token, headers: { "X-Ata-Confirm": "delete" } });

/** An AI app connected to this account, made through the library itself. */
async function connectApp(userId: string) {
  const api = authorizationServer.getOAuthApi(env);
  const redirectUri = "https://claude.ai/api/mcp/auth_callback";
  const client = await api.createClient({ redirectUris: [redirectUri], clientName: "Test app", tokenEndpointAuthMethod: "none" });
  const { redirectTo } = await api.completeAuthorization({
    request: {
      responseType: "code", clientId: client.clientId, redirectUri, scope: ["meetings:read"], state: "s",
      codeChallenge: "x".repeat(43), codeChallengeMethod: "S256", resource: env.MCP_RESOURCE,
    },
    userId, metadata: {}, scope: ["meetings:read"], props: { userId },
  });
  expect(redirectTo).toContain("code=");
}
const grants = async (userId: string) => (await env.OAUTH_KV.list({ prefix: `grant:${userId}:` })).keys.length;

describe("the device token", () => {
  it.each([undefined, "nonsense", `ata_dt_${"A".repeat(43)}`])("is needed: %s is refused", async (token) => {
    const res = await harness().fetch("GET", "/v1/account", { token });
    expect([res.status, res.body]).toEqual([401, { ok: false, error: "unauthorized" }]);
  });

  it("stops working after logout, and only that one", async () => {
    const h = harness();
    const mac = await h.signIn("a@example.com");
    const phone = await h.signIn("a@example.com", "iPhone", "ios");
    expect((await h.fetch("POST", "/v1/auth/logout", { token: mac.token })).body).toEqual({ ok: true });
    expect((await h.fetch("GET", "/v1/account", { token: mac.token })).status).toBe(401);
    expect((await h.fetch("GET", "/v1/account", { token: phone.token })).status).toBe(200);
  });

  it("stops working after 180 days without use, and not while it's used", async () => {
    const h = harness();
    const { token } = await h.signIn("a@example.com");
    h.clock.now += 179 * DAY;
    expect((await h.fetch("GET", "/v1/account", { token })).status).toBe(200);
    h.clock.now += 179 * DAY;
    expect((await h.fetch("GET", "/v1/account", { token })).status).toBe(200);
    h.clock.now += 180 * DAY;
    expect((await h.fetch("GET", "/v1/account", { token })).status).toBe(401);
    await h.scheduled();
    expect(await rows("devices")).toHaveLength(0);
  });
});

describe("GET /v1/account", () => {
  it("says who, how much and which devices", async () => {
    const h = harness();
    const { token, userId } = await h.signIn("a@example.com");
    await h.signIn("a@example.com", "iPhone", "ios");
    await put(h, token);
    const { body } = await h.fetch("GET", "/v1/account", { token });
    expect(body).toEqual({
      ok: true,
      user: { id: userId, email_hint: "a***@example.com", has_apple: false },
      usage: { meetings: 1, bytes: expect.any(Number), max_meetings: 5000, max_bytes: 150_000_000 },
      devices: expect.arrayContaining([
        { id: expect.any(String), name: "Mac", platform: "mac", last_used_at: iso(NOW), current: true },
        { id: expect.any(String), name: "iPhone", platform: "ios", last_used_at: iso(NOW), current: false },
      ]),
    });
    expect(body.usage.bytes).toBeGreaterThan(0);
  });
});

describe("GET /v1/account/export", () => {
  it("pages through everything, once each, without the deleted ones", async () => {
    const h = harness();
    const { token } = await h.signIn("a@example.com");
    const other = await h.signIn("b@example.com");
    await put(h, other.token, { id: "not-mine" });
    for (let i = 0; i < 45; i++) await put(h, token, { id: `m ${i}` });
    await h.fetch("DELETE", "/v1/meetings/m%203", { token });
    await h.fetch("PUT", "/v1/people", { token, body: { schema_version: 1, people: [{ name: "Rita", meetings: 1, last_seen_local: "2025-06-01 13:00" }] } });

    const ids: string[] = [];
    let cursor: string | null = null;
    let pages = 0;
    do {
      const { body }: { body: any } = await h.fetch("GET", `/v1/account/export${cursor ? `?cursor=${encodeURIComponent(cursor)}` : ""}`, { token });
      expect(body.account.user.email_hint).toBe("a***@example.com");
      expect(body.people).toHaveLength(1);
      ids.push(...body.meetings.map((m: any) => m.id));
      cursor = body.next_cursor;
      pages++;
    } while (cursor);
    expect(pages).toBe(3);
    expect(ids).toEqual(Array.from({ length: 45 }, (_, i) => `m ${i}`).filter((id) => id !== "m 3"));
  });

  it("gives shorter pages when the meetings are long", async () => {
    const h = harness();
    const { token } = await h.signIn("a@example.com");
    const transcript = Array.from({ length: 49 }, () => ({ t: "00:10", speaker: "A", text: "x".repeat(20_000) }));
    for (let i = 0; i < 6; i++) expect((await put(h, token, { id: `m${i}`, transcript })).status).toBe(200);
    const { body } = await h.fetch("GET", "/v1/account/export", { token });
    expect(body.meetings).toHaveLength(4); // 2 MB each with the searchable copy, 8 MB a page
    expect(body.next_cursor).not.toBeNull();
  });
});

describe("DELETE /v1/account", () => {
  it("asks for the confirmation header", async () => {
    const h = harness();
    const { token } = await h.signIn("a@example.com");
    const res = await h.fetch("DELETE", "/v1/account", { token });
    expect([res.status, res.body.error]).toEqual([400, "confirm_required"]);
    expect(await rows("users")).toHaveLength(1);
  });

  it("removes every row and every connected app, and nothing of anyone else", async () => {
    const h = harness();
    const a = await h.signIn("a@example.com");
    const b = await h.signIn("b@example.com");
    for (const u of [a, b]) {
      await put(h, u.token);
      await h.fetch("PUT", "/v1/people", { token: u.token, body: { schema_version: 1, people: [{ name: "Rita", meetings: 1, last_seen_local: "2025-06-01 13:00" }] } });
      await connectApp(u.userId);
      await env.DB.prepare("INSERT INTO web_sessions (token_hash, user_id, expires_at) VALUES (?1, ?1, ?2)").bind(u.userId, NOW + DAY).run();
    }
    await h.fetch("POST", "/v1/auth/email/start", { body: { email: "a@example.com" } });
    expect(await grants(a.userId)).toBe(1);

    expect((await remove(h, a.token)).body).toEqual({ ok: true });
    for (const table of ["devices", "web_sessions", "meetings", "meeting_text", "meeting_search", "people"]) {
      expect((await rows(table)).map((r) => r.user_id), table).toEqual([b.userId]);
    }
    expect((await rows("users")).map((r) => r.id)).toEqual([b.userId]);
    expect(await rows("email_codes")).toHaveLength(0);
    expect(await grants(a.userId)).toBe(0);
    expect(await grants(b.userId)).toBe(1);
    expect((await h.fetch("GET", "/v1/account", { token: a.token })).status).toBe(401);
    expect((await h.fetch("GET", "/v1/meetings/agent-mid", { token: b.token })).status).toBe(200);
  });
});

describe("a write that was already under way when the account was deleted", () => {
  // The request is authenticated before its body is read, so the account goes in between.
  const lateBody = (h: H, token: string, value: unknown) => new ReadableStream<Uint8Array>({
    async pull(controller) {
      expect((await remove(h, token)).status).toBe(200);
      controller.enqueue(new TextEncoder().encode(JSON.stringify(value)));
      controller.close();
    },
  }, { highWaterMark: 0 });

  it.each([
    ["a new meeting", "/v1/meetings/agent-mid", meeting()],
    ["a newer version of a meeting", "/v1/meetings/there", meeting({ id: "there", updated_at: iso(NOW + 1) })],
    ["the people list", "/v1/people", { schema_version: 1, people: [{ name: "Rita", meetings: 1, last_seen_local: "2025-06-01 13:00" }] }],
  ])("leaves nothing behind: %s", async (_, path, value) => {
    const h = harness();
    const { token } = await h.signIn("a@example.com");
    await put(h, token, { id: "there" });
    const res = await h.fetch("PUT", path, { token, body: lateBody(h, token, value) });
    expect([res.status, res.body]).toEqual([401, { ok: false, error: "unauthorized" }]);
    for (const table of ["users", "devices", "meetings", "meeting_text", "meeting_search", "people"]) {
      expect(await rows(table), table).toHaveLength(0);
    }
  });

  it("adds no device either", async () => {
    await expect(addDevice(env, "u_gone", "Mac", "mac", NOW)).rejects.toMatchObject({ code: "unauthorized" });
    expect(await rows("devices")).toHaveLength(0);
  });
});

describe("the nightly clean-up", () => {
  it("drops what has expired and keeps the rest", async () => {
    const h = harness();
    const { token, userId } = await h.signIn("a@example.com");
    await put(h, token);
    await put(h, token, { id: "gone" });
    await h.fetch("DELETE", "/v1/meetings/gone", { token });
    for (const [table, sql] of [
      ["web_sessions", "INSERT INTO web_sessions (token_hash, user_id, expires_at) VALUES (?1, ?2, ?3)"],
      ["web_flows", "INSERT INTO web_flows (state_hash, nonce, return_to, expires_at) VALUES (?1, ?2, '', ?3)"],
    ]) {
      await env.DB.prepare(sql).bind("old", userId, NOW).run();
      await env.DB.prepare(sql).bind("new", userId, NOW + 90 * DAY).run();
      expect(await rows(table)).toHaveLength(2);
    }
    await env.DB.prepare("INSERT INTO apple_token_uses (token_hash, expires_at) VALUES ('old', ?1)").bind(NOW).run();

    await h.scheduled();
    expect(await rows("meetings")).toHaveLength(2);
    h.clock.now += 31 * DAY;
    await h.scheduled();
    expect((await rows("meetings")).map((m) => m.id)).toEqual(["agent-mid"]);
    for (const table of ["web_sessions", "web_flows"]) expect(await rows(table)).toHaveLength(1);
    expect(await rows("apple_token_uses")).toHaveLength(0);
    expect(await rows("devices")).toHaveLength(1);
  });
});
