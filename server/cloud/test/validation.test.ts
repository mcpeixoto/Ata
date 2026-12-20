import { beforeEach, describe, expect, it } from "vitest";
import { LIMITS } from "../src/schema/cloud-meeting";
import { harness, meeting, resetDB, rows } from "./helpers";

beforeEach(resetDB);

const FORBIDDEN = ["audio", "audio_url", "wav", "embedding", "centroid", "voiceprint", "words", "sample", "__proto__"];
const line = { t: "00:10", speaker: "Rita", text: "Olá" };
const person = { name: "Rita", meetings: 1, last_seen_local: "2025-06-01 13:00" };
/** `{...x, [key]: v}` for any key, __proto__ included, as it arrives in JSON. */
const withKey = (o: object, key: string) => JSON.stringify(o).replace(/\}$/, `,${JSON.stringify(key)}:"x"}`);

async function send(path: string, body: unknown) {
  const h = harness();
  const { token } = await h.signIn("a@example.com");
  const res = await h.fetch("PUT", path, { token, body });
  if (res.status !== 200) for (const t of ["meetings", "meeting_text", "meeting_search", "people"]) expect(await rows(t)).toHaveLength(0);
  return res;
}
const put = (body: unknown) => send("/v1/meetings/agent-mid", body);

describe.each(FORBIDDEN)("a field called %s", (key) => {
  const raw = (o: object, at: string, item: object) => JSON.stringify(o).replace(`"${at}":[]`, `"${at}":[${withKey(item, key)}]`);

  it("is refused in a meeting, at any depth", async () => {
    expect((await put(withKey(meeting(), key))).body).toEqual({ ok: false, error: "unknown_field", field: key });
    expect((await put(raw(meeting({ transcript: [] }), "transcript", line))).body).toEqual({ ok: false, error: "unknown_field", field: `transcript[0].${key}` });
    expect((await put(raw(meeting({ moments: [] }), "moments", { t: "00:10", line: null, note: null }))).body)
      .toEqual({ ok: false, error: "unknown_field", field: `moments[0].${key}` });
  });

  it("is refused in the people list", async () => {
    expect((await send("/v1/people", raw({ schema_version: 1, people: [] }, "people", person))).body)
      .toEqual({ ok: false, error: "unknown_field", field: `people[0].${key}` });
    expect((await send("/v1/people", withKey({ schema_version: 1, people: [] }, key))).status).toBe(400);
  });
});

describe("a meeting's values", () => {
  const x = (n: number) => "x".repeat(n);
  it.each<[string, Record<string, unknown>]>([
    ["title", { title: x(LIMITS.title + 1) }],
    ["title", { title: null }],
    ["title", { title: "a\u0000b" }],
    ["app", { app: x(LIMITS.app + 1) }],
    ["category", { category: "secret" }],
    ["duration_s", { duration_s: -1 }],
    ["duration_s", { duration_s: "600" }],
    ["has_transcript", { has_transcript: 1 }],
    ["participants", { participants: Array(LIMITS.participants + 1).fill("A") }],
    ["participants[0]", { participants: [x(LIMITS.name + 1)] }],
    ["participants[0]", { participants: [{ name: "A" }] }],
    ["summary", { summary: x(LIMITS.summary + 1) }],
    ["notes", { notes: x(LIMITS.notes + 1) }],
    ["moments", { moments: Array(LIMITS.moments + 1).fill({ t: "00:10", line: null, note: null }) }],
    ["moments[0].line", { moments: [{ t: "00:10", line: x(LIMITS.momentLine + 1), note: null }] }],
    ["moments[0].note", { moments: [{ t: "00:10", line: null, note: x(LIMITS.momentNote + 1) }] }],
    ["transcript", { transcript: Array(LIMITS.transcriptLines + 1).fill({ t: "00:10", speaker: "", text: "" }) }],
    ["transcript", { transcript: Array(60).fill({ ...line, text: x(LIMITS.transcriptText) }) }],
    ["transcript[0].text", { transcript: [{ ...line, text: x(LIMITS.transcriptText + 1) }] }],
    ["transcript[0].speaker", { transcript: [{ ...line, speaker: x(LIMITS.name + 1) }] }],
    ["transcript[0].t", { transcript: [{ ...line, t: "10s" }] }],
    ["started_at", { started_at: "2025-06-01 12:00" }],
    ["started_at", { started_at: "2025-02-30T12:00:00Z" }],
    ["started_local", { started_local: "2025-06-01T13:00" }],
    ["updated_at", { updated_at: "yesterday" }],
    ["updated_at", { updated_at: undefined }],
    ["id", { id: "" }],
    ["id", { id: "a/b" }],
    ["id", { id: "a\nb" }],
    ["id", { id: x(LIMITS.id + 1) }],
  ])("%s is checked (%#)", async (field, over) => {
    const res = await put({ ...meeting(), ...over });
    expect([res.status, res.body]).toEqual([400, { ok: false, error: "bad_request", field }]);
  });

  it("are accepted at their limits", async () => {
    const res = await put(meeting({
      title: x(LIMITS.title), participants: Array(LIMITS.participants).fill(x(LIMITS.name)), summary: x(LIMITS.summary), notes: x(LIMITS.notes),
      transcript: Array(48).fill({ t: "1:00:10", speaker: "A", text: x(LIMITS.transcriptText) }),
    }));
    expect(res.status).toBe(200);
  });

  it("may leave out what is null, as Swift does", async () => {
    const { duration_s, app, category, ...rest } = meeting();
    expect((await put({ ...rest, moments: [{ t: "00:10" }] })).status).toBe(200);
  });
});

describe("the request", () => {
  it("must use schema version 1", async () => {
    const want = [400, { ok: false, error: "unsupported_schema" }];
    for (const schema_version of [2, "1", null]) {
      const res = await put({ ...meeting(), schema_version, something_new: 1 });
      expect([res.status, res.body]).toEqual(want);
    }
    const people = await send("/v1/people", { schema_version: 2, people: [] });
    expect([people.status, people.body]).toEqual(want);
  });

  it("can't be over 1,500,000 bytes, whatever its headers say", async () => {
    const body = JSON.stringify(meeting());
    const padded = (n: number) => body + " ".repeat(n - new TextEncoder().encode(body).byteLength);
    expect((await put(padded(LIMITS.bodyBytes))).status).toBe(200);
    await resetDB();
    const res = await put(padded(LIMITS.bodyBytes + 1));
    expect([res.status, res.body.error]).toEqual([413, "payload_too_large"]);
  });

  it.each(["", "{", "[]", "null", "5"])("must be a JSON object, not %j", async (body) => {
    expect((await put(body)).status).toBe(400);
  });

  it("can't carry more than a thousand people", async () => {
    expect((await send("/v1/people", { schema_version: 1, people: Array(1001).fill(person) })).status).toBe(400);
    expect((await send("/v1/people", { schema_version: 1, people: Array(1000).fill(person) })).status).toBe(200);
  });
});
