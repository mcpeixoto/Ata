import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import type { CloudMeeting } from "../src/schema/cloud-meeting";
import { harness, iso, meeting, NOW, resetDB } from "./helpers";

let h: ReturnType<typeof harness>;
let token: string;
let userId: string;
beforeEach(async () => {
  await resetDB();
  h = harness();
  ({ token, userId } = await h.signIn("a@example.com"));
});

const path = (id: string) => `/v1/meetings/${encodeURIComponent(id)}`;
const put = (over: Partial<CloudMeeting> = {}, as = token) => {
  const m = meeting(over);
  return h.fetch("PUT", path(m.id), { token: as, body: m });
};
const changes = (query = "") => h.fetch("GET", `/v1/meetings${query}`, { token }).then((r) => r.body);

describe("PUT and GET /v1/meetings/:id", () => {
  it("saves a meeting and gives it back as it was", async () => {
    const res = await put();
    expect([res.status, res.body]).toEqual([200, { ok: true, updated_at: iso(NOW), received_at: iso(NOW), unchanged: false }]);
    expect(res.headers.get("Cache-Control")).toBe("no-store");
    const got = await h.fetch("GET", path("agent-mid"), { token });
    expect(got.body).toEqual(meeting());
  });

  it("does nothing the second time", async () => {
    await put();
    h.clock.now += 1000;
    expect((await put()).body).toEqual({ ok: true, updated_at: iso(NOW), received_at: iso(NOW), unchanged: true });
  });

  it("refuses an older version", async () => {
    await put();
    const res = await put({ updated_at: iso(NOW - 1) });
    expect([res.status, res.body]).toEqual([409, { ok: false, error: "stale", updated_at: iso(NOW) }]);
  });

  it("takes folder names with spaces and accents, spelled either way", async () => {
    const id = "2025-06-01 Reunião às 14h (50%)";
    expect((await put({ id: id.normalize("NFD") })).status).toBe(200);
    expect((await h.fetch("GET", path(id.normalize("NFC")), { token })).body.id).toBe(id.normalize("NFC"));
    expect((await changes()).meetings).toHaveLength(1);
  });

  it("refuses a body for another id, and an address that isn't an id", async () => {
    const res = await h.fetch("PUT", path("other"), { token, body: meeting() });
    expect([res.status, res.body.error]).toEqual([400, "id_mismatch"]);
    expect((await h.fetch("GET", "/v1/meetings/%E0%A4%A", { token })).status).toBe(400);
    expect((await h.fetch("GET", "/v1/meetings/a%2Fb", { token })).status).toBe(400);
  });

  it("answers 404 to an unknown meeting, and to someone else's", async () => {
    expect((await h.fetch("GET", path("nope"), { token })).body).toEqual({ ok: false, error: "not_found" });
    await put();
    const other = await h.signIn("b@example.com");
    expect((await h.fetch("GET", path("agent-mid"), { token: other.token })).status).toBe(404);
    await h.fetch("DELETE", path("agent-mid"), { token: other.token });
    expect((await h.fetch("GET", path("agent-mid"), { token })).status).toBe(200);
  });

  it("stops at the quota", async () => {
    await env.DB.prepare("UPDATE users SET meeting_count = 5000 WHERE id = ?1").bind(userId).run();
    const res = await put();
    expect([res.status, res.body]).toEqual([413, { ok: false, error: "quota_exceeded" }]);
  });
});

describe("DELETE /v1/meetings/:id", () => {
  it("deletes, tells the other devices, and lets a newer version come back", async () => {
    await put();
    const { next_since } = await changes();
    const gone = await h.fetch("DELETE", `${path("agent-mid")}?updated_at=${iso(NOW + 5)}`, { token });
    expect([gone.status, gone.body]).toEqual([200, { ok: true }]);
    expect((await h.fetch("GET", path("agent-mid"), { token })).status).toBe(404);
    const after = await changes(`?since=${encodeURIComponent(next_since)}`);
    expect(after.meetings).toEqual([{ id: "agent-mid", updated_at: iso(NOW + 5), deleted: true, bytes: 0 }]);
    expect(after.usage).toMatchObject({ meetings: 0, bytes: 0 });

    const old = await put({ updated_at: iso(NOW + 5) });
    expect([old.status, old.body]).toEqual([409, { ok: false, error: "deleted", updated_at: iso(NOW + 5) }]);
    expect((await put({ updated_at: iso(NOW + 6) })).status).toBe(200);
    expect((await changes()).meetings).toMatchObject([{ id: "agent-mid", deleted: false }]);
  });

  it("is fine with a meeting it never had, and needs a real time", async () => {
    expect((await h.fetch("DELETE", path("nope"), { token })).body).toEqual({ ok: true });
    expect((await changes()).meetings).toEqual([]);
    expect((await h.fetch("DELETE", `${path("nope")}?updated_at=soon`, { token })).status).toBe(400);
  });
});

describe("GET /v1/meetings", () => {
  it("pages to the end and then waits at the same place", async () => {
    for (let i = 0; i < 5; i++) await put({ id: `m${i}` });
    const ids: string[] = [];
    let since = "";
    for (;;) {
      const page = await changes(`?limit=2${since && `&since=${encodeURIComponent(since)}`}`);
      if (page.meetings.length === 0) {
        expect(page.next_since).toBe(since);
        break;
      }
      ids.push(...page.meetings.map((m: any) => m.id));
      since = page.next_since;
    }
    expect(ids).toEqual(["m0", "m1", "m2", "m3", "m4"]);
    // An edit moves a meeting past the cursor again.
    await put({ id: "m1", updated_at: iso(NOW + 1) });
    expect((await changes(`?since=${encodeURIComponent(since)}`)).meetings.map((m: any) => m.id)).toEqual(["m1"]);
  });

  it("carries no text", async () => {
    await put();
    expect(Object.keys((await changes()).meetings[0]).sort()).toEqual(["bytes", "deleted", "id", "updated_at"]);
  });

  it("starts with no cursor, and refuses a broken one", async () => {
    expect((await changes()).next_since).toBeNull();
    for (const q of ["?since=abc", "?since=1~*", "?limit=0", "?limit=x"]) {
      expect((await h.fetch("GET", `/v1/meetings${q}`, { token })).status, q).toBe(400);
    }
  });
});

describe("routes", () => {
  it("answer 404 to a method or path that doesn't exist", async () => {
    for (const [method, p] of [["POST", "/v1/meetings/x"], ["GET", "/v1/people"], ["GET", "/v1/meetings/a/b"], ["GET", "/v1/nothing"]]) {
      expect((await h.fetch(method, p, { token })).status, `${method} ${p}`).toBe(404);
    }
  });
});
