import { SELF } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { DAY, harness, MINUTE, resetDB, rows } from "./helpers";

beforeEach(resetDB);

type H = ReturnType<typeof harness>;
const EMAIL = "rita.almeida@example.com";
const start = (h: H, email = EMAIL) => h.fetch("POST", "/v1/auth/email/start", { body: { email } });
const verify = (h: H, code: string, email = EMAIL) =>
  h.fetch("POST", "/v1/auth/email/verify", { body: { email, code, device_name: "Mac", platform: "mac" } });
const wrong = (code: string) => (code === "000000" ? "000001" : "000000");

describe("signing in by email", () => {
  it("sends a code and takes it once", async () => {
    const h = harness();
    expect((await start(h, "  Rita.Almeida@Example.com ")).body).toEqual({ ok: true });
    expect(h.mails[0].to).toBe(EMAIL);
    const code = h.lastCode();
    const res = await verify(h, code);
    expect(res.status).toBe(200);
    expect(res.body).toMatchObject({ ok: true, user: { email_hint: "r***@example.com", has_apple: false } });
    expect((await verify(h, code)).body).toEqual({ ok: false, error: "invalid_code" });
  });

  it("keeps no address, code or token in the database", async () => {
    const h = harness();
    await start(h);
    const pending = JSON.stringify(await rows("email_codes"));
    expect(pending).not.toContain(h.lastCode());
    const { body } = await verify(h, h.lastCode());
    const stored = pending + JSON.stringify([await rows("users"), await rows("devices")]);
    expect(stored).not.toContain("@");
    expect(stored).not.toContain("rita");
    expect(stored).not.toContain(body.token);
  });

  it("allows five tries, then refuses even the right code", async () => {
    const h = harness();
    await start(h);
    const code = h.lastCode();
    for (let i = 0; i < 5; i++) expect((await verify(h, wrong(code))).body.error).toBe("invalid_code");
    const res = await verify(h, code);
    expect([res.status, res.body.error]).toEqual([429, "too_many_attempts"]);
  });

  it("allows no more than five tries when they come at once", async () => {
    const h = harness();
    await start(h);
    const all = await Promise.all(Array.from({ length: 12 }, () => verify(h, wrong(h.lastCode()))));
    expect(all.filter((r) => r.body.error === "invalid_code")).toHaveLength(5);
  });

  it("expires the code after ten minutes", async () => {
    const h = harness();
    await start(h);
    h.clock.now += 10 * MINUTE;
    expect((await verify(h, h.lastCode())).body).toEqual({ ok: false, error: "code_expired" });
  });

  it("keeps the two newest codes, and takes neither for another address", async () => {
    const h = harness();
    const codes: string[] = [];
    for (let i = 0; i < 3; i++) {
      await start(h);
      codes.push(h.lastCode());
    }
    do { await start(h, "other@example.com"); } while (codes.includes(h.lastCode()));
    expect((await verify(h, h.lastCode())).status, "not with the other address's code").toBe(401);
    expect((await verify(h, codes[2])).status).toBe(200);
    // Signing in uses up the other live code too.
    if (codes[1] !== codes[2]) expect((await verify(h, codes[1])).status).toBe(401);
  });

  it("still takes the code already sent when a new one is asked for", async () => {
    const h = harness();
    await start(h);
    const first = h.lastCode();
    await start(h);
    expect((await verify(h, first)).status).toBe(200);
  });

  it("forgets the third code back", async () => {
    const h = harness();
    await start(h);
    const oldest = h.lastCode();
    await start(h);
    await start(h);
    if (![h.mails[1], h.mails[2]].some((m) => m.text.includes(oldest))) {
      expect((await verify(h, oldest)).body.error).toBe("invalid_code");
    }
  });

  it("counts a wrong try against every live code", async () => {
    const h = harness();
    await start(h);
    const first = h.lastCode();
    await start(h);
    const second = h.lastCode();
    const bad = ["000000", "000001", "000002", "000003", "000004", "000005", "000006"].filter((c) => c !== first && c !== second);
    for (let i = 0; i < 5; i++) expect((await verify(h, bad[i])).body.error).toBe("invalid_code");
    expect((await verify(h, first)).body.error).toBe("too_many_attempts");
    expect((await verify(h, second)).body.error).toBe("too_many_attempts");
  });

  it("sends five codes in fifteen minutes, and ten in a day to one requester", async () => {
    const h = harness();
    let sent = 0;
    for (let window = 0; window < 4; window++) {
      for (let i = 0; i < 6; i++) {
        const res = await start(h);
        if (res.status === 200) sent++;
        else expect([res.status, res.body.error]).toEqual([429, "rate_limited"]);
      }
      if (window === 0) expect(sent).toBe(5);
      h.clock.now += 15 * MINUTE;
      await h.scheduled(); // must not forget the day's count
    }
    expect(sent).toBe(10);
    expect(h.mails).toHaveLength(10);
    h.clock.now += DAY;
    expect((await start(h)).status).toBe(200);
  });

  it("doesn't let a stranger lock the owner out for the day", async () => {
    const h = harness({}, { ip: "198.51.100.66" });
    for (let window = 0; window < 3; window++) {
      for (let i = 0; i < 5; i++) await start(h);
      h.clock.now += 15 * MINUTE;
    }
    expect((await start(h)).body.error, "the stranger's own day is over").toBe("rate_limited");
    h.ip = "203.0.113.20";
    expect((await start(h)).status).toBe(200);
    expect((await verify(h, h.lastCode())).status).toBe(200);
  });

  it("closes an address for a day after thirty wrong codes in a week", async () => {
    const h = harness();
    for (let round = 0; round < 6; round++) {
      expect((await start(h)).status).toBe(200);
      for (let i = 0; i < 5; i++) expect((await verify(h, wrong(h.lastCode()))).body.error).toBe("invalid_code");
      h.clock.now += 16 * MINUTE;
    }
    const sent = h.mails.length;
    const refused = await start(h);
    expect([refused.status, refused.body]).toEqual([429, { ok: false, error: "too_many_attempts" }]);
    expect(h.mails).toHaveLength(sent);
    // Nor from somewhere else.
    h.ip = "203.0.113.21";
    expect((await start(h)).status).toBe(429);

    h.clock.now += DAY;
    await h.scheduled();
    expect((await start(h)).status).toBe(200);
    expect((await verify(h, h.lastCode())).status).toBe(200);
  });

  it("forgets the wrong codes after a week", async () => {
    const h = harness();
    for (let round = 0; round < 5; round++) {
      await start(h);
      for (let i = 0; i < 5; i++) await verify(h, wrong(h.lastCode()));
      h.clock.now += 16 * MINUTE;
    }
    h.clock.now += 7 * DAY;
    await h.scheduled();
    for (let round = 0; round < 5; round++) {
      expect((await start(h)).status).toBe(200);
      for (let i = 0; i < 5; i++) await verify(h, wrong(h.lastCode()));
      h.clock.now += 16 * MINUTE;
    }
    expect((await start(h)).status, "25 this week, not 50").toBe(200);
  });

  it("says email is unavailable when nothing can send it, and counts nothing", async () => {
    const h = harness({}, { mail: "none" });
    const res = await start(h);
    expect([res.status, res.body]).toEqual([503, { ok: false, error: "email_unavailable" }]);
    for (const table of ["email_codes", "email_limits", "email_sends"]) expect(await rows(table), table).toEqual([]);
    expect((await h.fetch("GET", "/health")).body.email).toBe(false);
    expect((await harness().fetch("GET", "/health")).body.email).toBe(true);
  });

  it("counts mail the relay refused, by day and without the address", async () => {
    const h = harness({}, { mail: "failing" });
    expect((await start(h)).status).toBe(200);
    await start(h, "other@example.com");
    expect(await rows("email_failures")).toEqual([{ day: "2026-12-20", count: 2 }]);
  });

  it.each(["", "nobody", "a@b", "a b@example.com", "a@example.com\r\nRCPT TO:<x@example.com>", 5, null])("refuses %j as an address", async (email) => {
    const h = harness();
    expect((await h.fetch("POST", "/v1/auth/email/start", { body: { email } })).status).toBe(400);
    expect(h.mails).toHaveLength(0);
  });

  it("refuses to sign anyone in without its secret", async () => {
    const h = harness({ CODE_PEPPER: "" });
    expect((await start(h)).status).toBe(500);
    expect(h.mails).toHaveLength(0);
  });
});

describe("the rate limit", () => {
  it("stops the sixth sign-in call a minute from one address, through the real Worker", async () => {
    const call = (ip: string) => SELF.fetch("https://cloud.test/v1/auth/email/start", {
      method: "POST", headers: { "CF-Connecting-IP": ip }, body: "{}",
    }).then((r) => r.status);
    const statuses: number[] = [];
    for (let i = 0; i < 6; i++) statuses.push(await call("203.0.113.7"));
    expect(statuses).toEqual([400, 400, 400, 400, 400, 429]);
    expect(await call("203.0.113.8")).toBe(400);
  });
});

describe("signing in again", () => {
  it("starts the send counts over once the address has been proved", async () => {
    const h = harness();
    for (let i = 0; i < 12; i++) {
      expect((await start(h)).status, `sign-in ${i + 1}`).toBe(200);
      expect((await verify(h, h.lastCode())).status).toBe(200);
    }
    expect(await rows("email_sends")).toEqual([]);
  });
});
