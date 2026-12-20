import { env, SELF } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import worker from "../src/index";

const good = { c: "meta-kb-01", kind: "download", country: "PT" };
const url = "https://metrics.test/v1/click";

const request = (body: unknown, token: string | null = "Bearer test-click"): RequestInit => ({
  method: "POST",
  headers: token === null ? {} : { Authorization: token },
  body: typeof body === "string" ? body : JSON.stringify(body),
});
const post = (body: unknown, token?: string | null) => SELF.fetch(url, request(body, token));

const rows = () =>
  env.DB.prepare("SELECT * FROM clicks ORDER BY campaign, kind, country")
    .all<Record<string, unknown>>().then((r) => r.results);

describe("POST /v1/click", () => {
  beforeEach(() => env.DB.prepare("DELETE FROM clicks").run());

  it.each([undefined, ""])("does not exist while its token is %j", async (token) => {
    for (const authorization of ["Bearer test-click", "Bearer ", "Bearer undefined"]) {
      const res = await worker.fetch(new Request(url, request(good, authorization)), {
        DB: env.DB, CLICK_TOKEN: token, REPORT_TOKEN: "test-report",
      });
      expect(res.status).toBe(404);
    }
    expect(await rows()).toHaveLength(0);
  });

  it.each([null, "", "Bearer ", "test-click", "Bearer test-clic", "Bearer test-click2", "Bearer test-report"])(
    "refuses the authorization %j", async (token) => {
      expect((await post(good, token)).status).toBe(401);
      expect(await rows()).toHaveLength(0);
    });

  it("adds up, by campaign, kind and country", async () => {
    expect((await post(good)).status).toBe(204);
    expect((await post(good)).status).toBe(204);
    await post({ ...good, kind: "visit" });
    await post({ ...good, country: "??" });
    const day = new Date().toISOString().slice(0, 10);
    expect(await rows()).toEqual([
      { day, campaign: "meta-kb-01", kind: "download", country: "??", n: 1 },
      { day, campaign: "meta-kb-01", kind: "download", country: "PT", n: 2 },
      { day, campaign: "meta-kb-01", kind: "visit", country: "PT", n: 1 },
    ]);
  });

  it.each([
    ["not json", "nope"],
    ["a list", [good]],
    ["null", null],
    ["no campaign", { kind: "visit", country: "PT" }],
    ["a campaign in capitals", { ...good, c: "Meta" }],
    ["a campaign that starts with a digit", { ...good, c: "542370539" }],
    ["a campaign over 32 characters", { ...good, c: "a".repeat(33) }],
    ["a campaign with a trailing newline", { ...good, c: "meta\n" }],
    ["another kind", { ...good, kind: "open" }],
    ["a lowercase country", { ...good, country: "pt" }],
    ["no country", { ...good, country: null }],
    ["an extra field", { ...good, ip: "203.0.113.1" }],
  ])("refuses %s", async (_, body) => {
    expect((await post(body)).status).toBe(400);
    expect(await rows()).toHaveLength(0);
  });

  it("refuses a large body and any other method", async () => {
    expect((await post(" ".repeat(5000))).status).toBe(413);
    expect((await SELF.fetch(url)).status).toBe(405);
  });
});
