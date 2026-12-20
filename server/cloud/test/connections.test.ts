import { beforeEach, describe, expect, it } from "vitest";
import { connect, harness, mcp, resetDB } from "./helpers";

beforeEach(resetDB);

describe("/v1/connections", () => {
  it("lists the apps a person connected and disconnects one at once", async () => {
    const h = harness();
    const { token } = await h.signIn("a@example.com");
    const claude = await connect(h, "a@example.com", "Claude");
    const chat = await connect(h, "a@example.com", "ChatGPT");
    const list = async () => (await h.fetch("GET", "/v1/connections", { token })).body.connections;
    const before = await list();
    expect(before.map((c: any) => c.client_name).sort()).toEqual(["ChatGPT", "Claude"]);
    const mine = before.find((c: any) => c.client_name === "Claude");
    expect(mine).toEqual({
      id: expect.any(String), client_id: claude.clientId, client_name: "Claude",
      created_at: expect.stringMatching(/^\d{4}-.*Z$/), expires_at: expect.stringMatching(/^\d{4}-.*Z$/),
    });

    expect((await h.fetch("DELETE", `/v1/connections/${mine.id}`, { token })).body).toEqual({ ok: true });
    expect((await list()).map((c: any) => c.client_name)).toEqual(["ChatGPT"]);
    expect((await mcp(h, claude.access, "tools/list")).status).toBe(401);
    expect((await mcp(h, chat.access, "tools/list")).status).toBe(200);
    expect((await h.fetch("DELETE", "/v1/connections/unknown", { token })).status).toBe(200);
  });
});
