import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { TOMBSTONE_TTL, UserStore } from "../src/store";
import { QUOTA } from "../src/schema/cloud-meeting";
import { addUser, iso, meeting, NOW, resetDB, rows } from "./helpers";

const A = "u_a";
const B = "u_b";
const a = new UserStore(env.DB, A);
const b = new UserStore(env.DB, B);

beforeEach(async () => {
  await resetDB();
  await addUser(A);
  await addUser(B);
});

const counters = async (id: string) => {
  const u = (await rows("users")).find((r) => r.id === id)!;
  return { bytes: u.bytes_used, meetings: u.meeting_count };
};

/** The counters must always equal what the rows add up to. */
async function expectCountersMatch(id: string) {
  const live = (await rows("meetings")).filter((m) => m.user_id === id && m.deleted_at === null);
  expect(await counters(id)).toEqual({ bytes: live.reduce((n, m) => n + m.bytes, 0), meetings: live.length });
}

describe("putMeeting", () => {
  it("gives back exactly what was sent", async () => {
    expect(await a.putMeeting(meeting(), NOW)).toEqual({ kind: "saved", updatedAt: NOW, receivedAt: NOW });
    expect(await a.getMeeting("agent-mid")).toEqual(meeting());
    expect((await rows("meeting_search"))[0].folded).toContain("[00:10] rita almeida: o orcamento ficou aprovado");
    await expectCountersMatch(A);
  });

  it("replaces an older version, and refuses a stale one", async () => {
    await a.putMeeting(meeting(), NOW);
    expect(await a.putMeeting(meeting({ title: "Old", updated_at: iso(NOW - 1) }), NOW)).toEqual({ kind: "stale", updatedAt: NOW });
    expect(await a.putMeeting(meeting(), NOW + 5)).toEqual({ kind: "unchanged", updatedAt: NOW, receivedAt: NOW });
    await a.putMeeting(meeting({ title: "New", summary: "Longer. ".repeat(50), updated_at: iso(NOW + 1) }), NOW);
    expect((await a.getMeeting("agent-mid"))!.title).toBe("New");
    expect(await counters(A)).toMatchObject({ meetings: 1 });
    await expectCountersMatch(A);
  });

  it("settles simultaneous writes on the newest, with the counters right", async () => {
    const versions = [3, 1, 4, 2].map((n) => meeting({ title: `v${n}`, notes: "x".repeat(n * 100), updated_at: iso(NOW + n) }));
    await Promise.all(versions.map((m) => a.putMeeting(m, NOW)));
    expect((await a.getMeeting("agent-mid"))!.title).toBe("v4");
    expect((await rows("meeting_search"))[0].folded).toContain("v4");
    await expectCountersMatch(A);
  });

  it("writes nothing once the account is gone", async () => {
    expect(await new UserStore(env.DB, "u_gone").putMeeting(meeting(), NOW)).toEqual({ kind: "no_user" });
    expect(await rows("meetings")).toHaveLength(0);
  });

  it("keeps two people's meetings apart, even with the same id", async () => {
    await a.putMeeting(meeting({ title: "A's" }), NOW);
    await b.putMeeting(meeting({ title: "B's" }), NOW);
    await a.deleteMeeting("agent-mid", NOW, NOW);
    expect(await a.getMeeting("agent-mid")).toBeNull();
    expect((await b.getMeeting("agent-mid"))!.title).toBe("B's");
    await expectCountersMatch(A);
    await expectCountersMatch(B);
  });
});

describe("quota", () => {
  const fill = (bytes: number, meetings: number) =>
    env.DB.prepare("UPDATE users SET bytes_used = ?1, meeting_count = ?2 WHERE id = ?3").bind(bytes, meetings, A).run();

  it("stops a new meeting past the count or the bytes", async () => {
    await fill(0, QUOTA.meetings);
    expect(await a.putMeeting(meeting(), NOW)).toEqual({ kind: "quota" });
    await fill(QUOTA.bytes, 1);
    expect(await a.putMeeting(meeting(), NOW)).toEqual({ kind: "quota" });
    expect(await rows("meetings")).toHaveLength(0);
  });

  it("still lets a full account make a meeting smaller", async () => {
    await a.putMeeting(meeting({ notes: "x".repeat(1000) }), NOW);
    await fill(QUOTA.bytes + 10, QUOTA.meetings);
    expect(await a.putMeeting(meeting({ notes: "", updated_at: iso(NOW + 1) }), NOW)).toMatchObject({ kind: "saved" });
  });
});

describe("deleteMeeting", () => {
  it("removes the text at once and leaves only the id", async () => {
    await a.putMeeting(meeting(), NOW);
    await a.deleteMeeting("agent-mid", NOW + 1, NOW + 1);
    expect(await rows("meeting_text")).toHaveLength(0);
    expect(await rows("meeting_search")).toHaveLength(0);
    const [row] = await rows("meetings");
    expect(row).toMatchObject({ id: "agent-mid", title: "", participants: "[]", app: null, started_local: "", bytes: 0, deleted_at: NOW + 1 });
    expect(await counters(A)).toEqual({ bytes: 0, meetings: 0 });
  });

  it("happens even when the device's clock is behind", async () => {
    await a.putMeeting(meeting(), NOW);
    await a.deleteMeeting("agent-mid", NOW - 1000, NOW);
    expect(await a.getMeeting("agent-mid")).toBeNull();
    expect(await a.putMeeting(meeting(), NOW)).toEqual({ kind: "deleted", updatedAt: NOW });
  });

  it("twice changes nothing, and a newer version brings the meeting back", async () => {
    await a.putMeeting(meeting(), NOW);
    await a.deleteMeeting("agent-mid", NOW, NOW);
    const [first] = await rows("meetings");
    await a.deleteMeeting("agent-mid", NOW, NOW + 50);
    expect(await rows("meetings")).toEqual([first]);
    expect(await a.putMeeting(meeting({ updated_at: iso(NOW + 1) }), NOW)).toMatchObject({ kind: "saved" });
    await expectCountersMatch(A);
  });

  it("drops the empty row after thirty days, and not before", async () => {
    await a.putMeeting(meeting(), NOW);
    await a.deleteMeeting("agent-mid", NOW, NOW);
    const [{ received_at }] = await rows("meetings");
    await a.purgeTombstones(received_at + TOMBSTONE_TTL - 1);
    expect(await rows("meetings")).toHaveLength(1);
    await a.purgeTombstones(received_at + TOMBSTONE_TTL);
    expect(await rows("meetings")).toHaveLength(0);
    expect((await rows("users")).map((u) => u.purge_after)).toEqual([null, null]);
  });
});

describe("changes", () => {
  it("never skips a write that landed in the same millisecond as the last one read", async () => {
    await a.putMeeting(meeting({ id: "z" }), NOW);
    const [z] = await a.changes(null, 10);
    await a.putMeeting(meeting({ id: "a" }), NOW);
    const next = await a.changes({ receivedAt: z.received_at, id: z.id }, 10);
    expect(next.map((c) => c.id)).toEqual(["a"]);
  });
});

describe("people", () => {
  it("replaces the list and keeps its order", async () => {
    const rita = { name: "Rita Almeida", meetings: 2, last_seen_local: "2025-06-01 13:00" };
    const alex = { name: "Álex \"Al\"", meetings: 1, last_seen_local: "2025-06-02 13:00" };
    await a.putPeople([rita]);
    await a.putPeople([rita, alex]);
    expect(await a.people()).toEqual([rita, alex]);
    expect(await b.people()).toEqual([]);
    await a.putPeople([]);
    expect(await a.people()).toEqual([]);
  });
});
