import { env, SELF } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import queries from "../queries.sql?raw";
import worker from "../src/index";
import { html, REPORT } from "../src/report";

const a = "6f1c2a4e-1b2c-4d3e-8f9a-0b1c2d3e4f5a";
const b = "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee";
const url = "https://metrics.test/v1/report";

type Report = Record<"funnel" | "clicks" | "dropoff" | "clients", Record<string, unknown>[]>;

const ago = (days: number) => new Date(Date.now() - days * 86_400_000).toISOString().slice(0, 10);

const ping = (id: string, daysAgo: number, funnel: Record<string, number>, over: Record<string, unknown> = {}) => {
  const p = { app: "ata", version: "5.0.0", meetings: 0, campaign: null, ...over };
  return env.DB.prepare(
    `INSERT INTO pings (app, id, day, platform, version, build, os, locale, meetings, funnel, campaign)
     VALUES (?1, ?2, ?3, 'mac', ?4, '1', '26.1', 'en-US', ?5, ?6, ?7)`,
  ).bind(p.app, id, ago(daysAgo), p.version, p.meetings, JSON.stringify(funnel), p.campaign).run();
};

const get = (query = "", token: string | null = "Bearer test-report") =>
  SELF.fetch(url + query, { headers: token === null ? {} : { Authorization: token } });
const json = () => get().then((r) => r.json<Report>());

describe("GET /v1/report", () => {
  beforeEach(async () => {
    await env.DB.prepare("DELETE FROM pings").run();
    await env.DB.prepare("DELETE FROM clicks").run();
  });

  it.each([undefined, ""])("does not exist while its token is %j", async (token) => {
    const res = await worker.fetch(new Request(url, { headers: { Authorization: "Bearer " } }), {
      DB: env.DB, CLICK_TOKEN: "test-click", REPORT_TOKEN: token,
    });
    expect(res.status).toBe(404);
  });

  it.each([null, "", "Bearer ", "Bearer test-repor", "Bearer test-click"])(
    "refuses the authorization %j", async (token) => {
      const res = await get("", token);
      expect(res.status).toBe(401);
      expect(await res.text()).toBe("");
    });

  it("only answers GET", async () => {
    expect((await SELF.fetch(url, { method: "POST" })).status).toBe(405);
  });

  it("follows installs from setup to the second week", async () => {
    await ping(a, 20, { onboardingStep: 3, onboardingDone: 1 });
    await ping(a, 12, { "aiConnected.localCursor": 1, agentFirstCall: 1 }, { version: "5.0.1" });
    await ping(b, 20, { onboardingStep: 1 });
    await ping(b, 20, { onboardingDone: 1 }, { app: "polaris" });

    const res = await get();
    expect(res.headers.get("Cache-Control")).toBe("no-store");
    const data = await res.json<Report>();
    expect(data.funnel).toHaveLength(1);
    expect(data.funnel[0]).toMatchObject({
      version: "5.0.0", platform: "mac", campaign: "(none)", installs: 2, onboarded: 1, first_transcript: 0,
      account: 0, ai_connected: 1, agent_called: 1, d7_eligible: 2, d7_alive: 1, d7_recording: 0,
    });
    expect(data.dropoff).toEqual([{ version: "5.0.0", platform: "mac", furthest_step: 1, installs: 1 }]);
    expect(data.clients).toEqual([{ client: "localCursor", installs: 1 }]);
    expect(data.clicks).toEqual([]);
  });

  it("counts the second week only once it is over", async () => {
    await ping(a, 8, {});
    await ping(a, 0, {}, { meetings: 1 });
    expect((await json()).funnel[0]).toMatchObject({ installs: 1, d7_eligible: 0, d7_alive: 0, d7_recording: 0 });
  });

  it("keeps a version's numbers apart, and a campaign that arrives later", async () => {
    await ping(a, 20, { onboardingStep: 4 }, { version: "4.1.1" });
    await ping(b, 20, { onboardingStep: 2, firstTranscript: 1, accountCreated: 1 });
    await ping(b, 10, {}, { campaign: "meta-kb-01", meetings: 3 });
    const { funnel, dropoff } = await json();
    expect(funnel).toHaveLength(2);
    expect(funnel.find((r) => r.version === "5.0.0")).toMatchObject({
      campaign: "meta-kb-01", first_transcript: 1, account: 1, d7_alive: 1, d7_recording: 1,
    });
    expect(dropoff.map((r) => [r.version, r.furthest_step])).toEqual([["5.0.0", 2], ["4.1.1", 4]]);
  });

  it("splits clicks into visits and downloads", async () => {
    const click = (kind: string, country: string) => SELF.fetch("https://metrics.test/v1/click", {
      method: "POST",
      headers: { Authorization: "Bearer test-click" },
      body: JSON.stringify({ c: "meta-kb-01", kind, country }),
    });
    await click("visit", "PT");
    await click("visit", "ES");
    await click("download", "PT");
    expect((await json()).clicks).toEqual([{ day: ago(0), campaign: "meta-kb-01", visits: 2, downloads: 1 }]);
  });

  it("renders four tables with no script", async () => {
    await ping(a, 1, { onboardingStep: 1 });
    const res = await get("?format=html");
    expect(res.headers.get("Content-Type")).toBe("text/html; charset=utf-8");
    expect(res.headers.get("Cache-Control")).toBe("no-store");
    expect(res.headers.get("Content-Security-Policy")).toContain("default-src 'none'");
    const page = await res.text();
    expect(page.match(/<table>/g)).toHaveLength(4);
    expect(page).not.toContain("<script");
  });

  it("escapes every value and column name", () => {
    const nasty = `<script>alert("1")</script>&'`;
    const page = html({ funnel: [{ [nasty]: nasty }], clicks: [], dropoff: [], clients: [] });
    expect(page).not.toContain("<script");
    expect(page.split("&lt;script&gt;alert(&quot;1&quot;)&lt;/script&gt;&amp;&#39;")).toHaveLength(3);
  });

  it("runs the same SQL as queries.sql", () => {
    const squash = (s: string) => s.replace(/\s+/g, " ").trim();
    const statements = queries.split(";")
      .map((q) => squash(q.split("\n").filter((l) => !l.startsWith("--")).join("\n")));
    for (const { sql } of Object.values(REPORT)) expect(statements).toContain(squash(sql));
  });
});
