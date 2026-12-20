import { env } from "cloudflare:test";
import { describe, expect, it } from "vitest";

const files = Object.entries(env.SOURCES);
const OWNED = /\b(?:FROM|JOIN|INTO|UPDATE)\s+(?:meetings|meeting_text|meeting_search|people)\b/i;

/** Every string literal handed to the database in a file. */
const queries = (source: string) =>
  [...source.matchAll(/`(?:[^`\\]|\\.)*`|"(?:[^"\\\n]|\\.)*"/g)].map(([s]) => s).filter((s) => /\b(?:SELECT|INSERT|UPDATE|DELETE)\b/.test(s));

describe("the source", () => {
  it("is all here", () => {
    expect(files.map(([name]) => name)).toEqual(expect.arrayContaining(["index.ts", "store.ts", "mcp/tools.ts", "routes/web.ts"]));
  });

  it("touches meetings and people only in store.ts", () => {
    expect(files.filter(([name, source]) => name !== "store.ts" && OWNED.test(source)).map(([name]) => name)).toEqual([]);
  });

  it("binds every query in store.ts to one user", () => {
    const all = queries(env.SOURCES["store.ts"]);
    expect(all.length).toBeGreaterThan(15);
    // An insert names the user in its first value instead; `users` rows are found by id.
    const bound = (q: string) => (OWNED.test(q.replace(/INTO\s+\w+/i, ""))
      ? /user_id = \?1/.test(q)
      : /SELECT \?1,/.test(q) || /WHERE (?:u\.)?id = \?1/.test(q));
    expect(all.filter((q) => !bound(q))).toEqual([]);
    expect(all.filter((q) => /INSERT INTO/.test(q) && !/SELECT \?1,/.test(q))).toEqual([]);
  });

  it("logs nothing", () => {
    expect(files.filter(([, source]) => /\bconsole\s*\./.test(source)).map(([name]) => name)).toEqual([]);
  });
});
