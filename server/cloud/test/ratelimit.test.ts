import { env, SELF } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { harness, makeUser, mcp, resetDB } from "./helpers";

beforeEach(resetDB);

// Through the real Worker and the limits in wrangler.toml. Miniflare counts exactly; in
// production the count is per location and approximate.
const times = async (n: number, call: () => Promise<{ status: number }>) => {
  const out: number[] = [];
  for (let i = 0; i < n; i++) out.push((await call()).status);
  return out;
};
const from = (ip: string, path: string, init: RequestInit = {}) =>
  SELF.fetch(`https://cloud.test${path}`, { ...init, headers: { "CF-Connecting-IP": ip, ...(init.headers as object) } });

describe("limits", () => {
  it("sign-in: five a minute from one address", async () => {
    const start = (ip: string, i = 0) => from(ip, "/v1/auth/email/start", { method: "POST", body: JSON.stringify({ email: `p${i}@example.com` }) });
    let i = 0;
    // The test Worker has no mail sender, so every call the limiter lets through is a 503.
    expect(await times(6, () => start("198.51.100.1", i++))).toEqual([503, 503, 503, 503, 503, 429]);
    expect(await (await start("198.51.100.1")).json()).toEqual({ ok: false, error: "rate_limited" });
    expect((await start("198.51.100.2", 9)).status).toBe(503);
  });

  it("guessing device tokens: thirty a minute from one address", async () => {
    const statuses = await times(31, () => from("198.51.100.3", "/v1/account", { headers: { Authorization: `Bearer ata_dt_${"A".repeat(43)}` } }));
    expect(statuses.slice(0, 30)).toEqual(Array(30).fill(401));
    expect(statuses[30]).toBe(429);
  });

  it("an account: 120 calls a minute, and the AI app's calls counted apart", async () => {
    const h = harness({ LIMITER_USER: env.LIMITER_USER });
    const a = await makeUser(h, "alpha");
    const statuses = await times(121, () => h.fetch("GET", "/v1/account", { token: a.device }));
    expect(statuses.filter((s) => s === 200)).toHaveLength(120);
    expect(statuses[120]).toBe(429);
    expect((await mcp(h, a.mcp, "tools/list")).status).toBe(200);
  });
});
