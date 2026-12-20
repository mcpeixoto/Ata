import { beforeEach, describe, expect, it } from "vitest";
import { exchange, harness, makeUser, mcp, resetDB, rows, type Harness, type Person } from "./helpers";

let h: Harness;
let a: Person;
beforeEach(async () => {
  await resetDB();
  h = harness();
  a = await makeUser(h, "alpha");
});

const challenged = (res: { status: number; headers: Headers }) => {
  expect(res.status).toBe(401);
  const www = res.headers.get("WWW-Authenticate")!;
  expect(www).toContain('resource_metadata="https://cloud.test/.well-known/oauth-protected-resource/mcp"');
  return www;
};
/** The same token with its last character changed. */
const tampered = (t: string) => t.slice(0, -1) + (t.endsWith("A") ? "B" : "A");

describe("tokens work only where they belong", () => {
  it("/mcp asks for sign-in and says where", async () => {
    expect(challenged(await mcp(h, undefined, "tools/list"))).toContain('scope="meetings:read"');
  });

  it("a device token is nothing to /mcp, nor an MCP token to the app's API", async () => {
    challenged(await mcp(h, a.device, "tools/list"));
    for (const token of [a.mcp, a.refresh]) expect((await h.fetch("GET", "/v1/account", { token })).status).toBe(401);
    challenged(await mcp(h, a.refresh, "tools/list"));
  });

  it("a token with one character changed is refused", async () => {
    challenged(await mcp(h, tampered(a.mcp), "tools/list"));
    expect((await h.fetch("GET", "/v1/account", { token: tampered(a.device) })).status).toBe(401);
  });

  it("a token in the address is refused", async () => {
    expect((await h.raw(`/mcp?access_token=${a.mcp}`, { method: "POST", body: "{}" })).status).toBe(401);
    expect((await h.fetch("GET", `/v1/account?token=${a.device}`)).status).toBe(401);
  });
});

describe("taking access away", () => {
  it("disconnecting an app ends its token and its refresh", async () => {
    const { body } = await h.fetch("GET", "/v1/connections", { token: a.device });
    const [{ id, client_id }] = body.connections;
    expect((await mcp(h, a.mcp, "tools/list")).status).toBe(200);
    await h.fetch("DELETE", `/v1/connections/${id}`, { token: a.device });
    challenged(await mcp(h, a.mcp, "tools/list"));
    const refresh = await exchange(h, client_id, { grant_type: "refresh_token", refresh_token: a.refresh });
    expect([refresh.status, refresh.body.error]).toEqual([400, "invalid_grant"]);
  });

  it("logging out ends the device token and leaves the AI app connected", async () => {
    await h.fetch("POST", "/v1/auth/logout", { token: a.device });
    expect((await h.fetch("GET", "/v1/account", { token: a.device })).status).toBe(401);
    expect((await mcp(h, a.mcp, "tools/list")).status).toBe(200);
  });
});

describe("what is stored", () => {
  it("holds no token, code or address, in the database or in KV", async () => {
    const { env } = await import("cloudflare:test");
    let stored = "";
    for (const t of ["users", "devices", "email_codes", "web_sessions", "web_flows", "apple_token_uses"]) stored += JSON.stringify(await rows(t));
    for (const { name } of (await env.OAUTH_KV.list()).keys) stored += name + (await env.OAUTH_KV.get(name));
    for (const secret of [a.device, a.mcp, a.refresh, "alpha@", h.lastCode()]) expect(stored).not.toContain(secret);
  });
});
