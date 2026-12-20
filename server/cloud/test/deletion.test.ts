import { env } from "cloudflare:test";
import { exportPKCS8, generateKeyPair } from "jose";
import { beforeEach, describe, expect, it } from "vitest";
import {
  authorizePath, Browser, callTool, connect, exchange, field, harness, identityToken, makeUser, mcp, NONCE, registerApp, resetDB,
  rows, seed, signInOnPage,
} from "./helpers";

beforeEach(resetDB);

const remove = (h: ReturnType<typeof harness>, token: string) =>
  h.fetch("DELETE", "/v1/account", { token, headers: { "X-Ata-Confirm": "delete" } });
const grants = async (userId: string) => (await env.OAUTH_KV.list({ prefix: `grant:${userId}:` })).keys;

describe("deleting an account", () => {
  it("leaves nothing of it, anywhere, and nothing else changed", async () => {
    const { privateKey } = await generateKeyPair("ES256", { extractable: true });
    const h = harness({ APPLE_PRIVATE_KEY: await exportPKCS8(privateKey) });
    const a = await makeUser(h, "alpha");
    const b = await makeUser(h, "bravo");
    await h.fetch("POST", "/v1/auth/apple", { body: {
      identity_token: await identityToken({ email: "alpha@example.com", email_verified: true }), nonce: NONCE,
      authorization_code: "c.code", device_name: "iPhone", platform: "ios",
    } });
    await seed(h, a, "ALPHA_SECRET");
    await seed(h, b, "BRAVO_SECRET");
    const tables = (await env.DB.prepare(
      "SELECT m.name AS t FROM sqlite_master m JOIN pragma_table_info(m.name) c ON c.name = 'user_id' WHERE m.type = 'table'",
    ).all<{ t: string }>()).results.map((r) => r.t);
    expect(tables.sort()).toEqual(["devices", "meeting_search", "meeting_text", "meetings", "people", "web_sessions"]);
    const ofB = async () => Promise.all(tables.map(async (t) => (await rows(t)).filter((r) => r.user_id === b.userId)));
    const before = await ofB();

    expect((await remove(h, a.device)).status).toBe(200);
    // Every table with a user_id, so one added later can't be forgotten.
    for (const t of tables) expect((await rows(t)).filter((r) => r.user_id === a.userId), t).toEqual([]);
    expect((await rows("users")).map((r) => r.id)).toEqual([b.userId]);
    expect(await grants(a.userId)).toEqual([]);
    expect((await mcp(h, a.mcp, "tools/list")).status).toBe(401);
    expect(h.appleCalls.map((c) => c.path)).toEqual(["/auth/token", "/auth/revoke"]);

    expect(await ofB()).toEqual(before);
    expect((await callTool(h, b.mcp, "get_meeting", { id: "shared-id" })).text).toContain("BRAVO_SECRET");
  });

  it("happens even when Apple can't be reached", async () => {
    const { privateKey } = await generateKeyPair("ES256", { extractable: true });
    const h = harness({ APPLE_PRIVATE_KEY: await exportPKCS8(privateKey) });
    const { body } = await h.fetch("POST", "/v1/auth/apple", { body: {
      identity_token: await identityToken(), nonce: NONCE, authorization_code: "c", device_name: "iPhone", platform: "ios",
    } });
    h.appleDown = true;
    expect((await remove(h, body.token)).status).toBe(200);
    expect(await rows("users")).toHaveLength(0);
  });

  it("ends a connection that was being allowed at that moment", async () => {
    const h = harness();
    const { token, userId } = await h.signIn("alpha@example.com");
    const clientId = await registerApp(h);
    const browser = new Browser(h);
    const back = await signInOnPage(h, browser, await (await browser.get(await authorizePath(clientId))).text(), "alpha@example.com");
    const page = await (await browser.get(back)).text();
    await remove(h, token);
    const res = await browser.post("/authorize", { handle: field(page, "handle"), user: field(page, "user"), decision: "approve" });
    expect(res.status).toBe(400);
    expect(await grants(userId)).toEqual([]);
  });

  it("starts from nothing when the same person comes back", async () => {
    const h = harness();
    const a = await makeUser(h, "alpha");
    await seed(h, a, "ALPHA_SECRET");
    await remove(h, a.device);
    const again = await connect(h, "alpha@example.com");
    expect((await callTool(h, again.access, "list_meetings")).text).toBe("No meetings yet");
    expect((await exchange(h, again.clientId, { grant_type: "refresh_token", refresh_token: a.refresh })).status).toBe(400);
  });
});
