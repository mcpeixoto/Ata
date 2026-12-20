import { beforeAll, describe, expect, it } from "vitest";
import { callTool, harness, iso, makeUser, mcp, meeting, resetDB, rows, seed, type Harness, type Person } from "./helpers";

// Two people with a meeting of the same id. Nothing one of them does may show or touch the
// other's.
const ALPHA = "ALPHA_SECRET";
const BRAVO = "BRAVO_SECRET";
let h: Harness;
let a: Person;
let b: Person;

beforeAll(async () => {
  await resetDB();
  h = harness();
  a = await makeUser(h, "alpha");
  b = await makeUser(h, "bravo");
  await seed(h, a, ALPHA);
  await seed(h, b, BRAVO);
});

/** Puts A's meeting back after each call, newer than whatever the call left. */
let version = Date.parse("2031-01-01T00:00:00.000Z");
const restoreA = (token: string) => h.fetch("PUT", "/v1/meetings/shared-id", {
  token, body: meeting({ id: "shared-id", title: `${ALPHA} title`, updated_at: iso(version += 1000) }),
});

const asB = async () => ({
  meeting: (await h.fetch("GET", "/v1/meetings/shared-id", { token: b.device })).body,
  people: (await callTool(h, b.mcp, "list_people")).text,
  connections: (await h.fetch("GET", "/v1/connections", { token: b.device })).body.connections,
});

describe("the app's API", () => {
  it.each<[string, string, unknown?]>([
    ["GET", "/v1/account"],
    ["GET", "/v1/account/export"],
    ["GET", "/v1/meetings"],
    ["GET", "/v1/meetings/shared-id"],
    ["GET", "/v1/connections"],
    ["PUT", "/v1/meetings/shared-id", meeting({ id: "shared-id", title: `${ALPHA} edited`, updated_at: "2030-01-01T00:00:00.000Z" })],
    ["PUT", "/v1/people", { schema_version: 1, people: [{ name: ALPHA, meetings: 1, last_seen_local: "2025-06-01 13:00" }] }],
    ["DELETE", "/v1/meetings/shared-id"],
    ["DELETE", "/v1/connections/of-b"],
    ["POST", "/v1/auth/logout"],
  ])("%s %s shows and changes only the caller's data", async (method, path, body) => {
    const before = await asB();
    expect(before.meeting.title).toBe(`${BRAVO} title`);
    const { token } = await h.signIn("alpha@example.com");
    const res = await h.fetch(method, path.replace("of-b", before.connections[0].id), { token, body });
    expect(res.status).toBe(200);
    expect(res.text).not.toContain(BRAVO);
    expect(res.text).not.toContain(b.userId);
    expect(res.text).not.toContain("b***");
    expect(await asB()).toEqual(before);
    expect((await mcp(h, b.mcp, "tools/list")).status).toBe(200);
    if (method === "DELETE") expect((await restoreA(a.device)).status).toBe(200);
  });
});

describe("the AI app's side", () => {
  it.each<[string, object]>([
    ["list_meetings", {}],
    ["list_meetings", { query: BRAVO }],
    ["search_meetings", { query: BRAVO }],
    ["search_meetings", { query: "secret" }],
    ["get_meeting", { id: "shared-id" }],
    ["list_people", {}],
  ])("%s %j answers only from the caller's meetings", async (name, args) => {
    const { text } = await callTool(h, a.mcp, name, args);
    expect(text).not.toContain(BRAVO);
    if (JSON.stringify(args).includes(BRAVO)) expect(text).toMatch(/^(No meetings match\.|No meetings yet)$/);
    else expect(text).toContain(ALPHA);
  });

  it.each([["daily_brief", {}], ["prepare_for_meeting", { topic: "x" }], ["open_action_items", {}]])("%s carries nobody's data", async (name, args) => {
    expect((await mcp(h, a.mcp, "prompts/get", { name, arguments: args })).text).not.toMatch(/_SECRET/);
  });

  it("keeps simultaneous requests apart", async () => {
    const all = await Promise.all(Array.from({ length: 10 }, (_, i) => callTool(h, (i % 2 ? b : a).mcp, "get_meeting", { id: "shared-id" })));
    all.forEach(({ text }, i) => {
      expect(text).toContain(i % 2 ? BRAVO : ALPHA);
      expect(text).not.toContain(i % 2 ? ALPHA : BRAVO);
    });
  });
});

describe("refused input", () => {
  it.each(["audio", "audio_url", "wav", "embedding", "centroid", "voiceprint", "words", "sample"])("with %s writes nothing", async (key) => {
    const before = await rows("meetings");
    const body = { ...meeting({ id: "bad" }), [key]: "x" };
    expect((await h.fetch("PUT", "/v1/meetings/bad", { token: a.device, body })).status).toBe(400);
    expect(await rows("meetings")).toEqual(before);
  });
});
