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

  it("only takes the newest code, and not for another address", async () => {
    const h = harness();
    await start(h);
    const old = h.lastCode();
    do { await start(h, "other@example.com"); } while (h.lastCode() === old);
    expect((await verify(h, h.lastCode())).status).toBe(401);
    await start(h);
    if (h.lastCode() !== old) expect((await verify(h, old)).status).toBe(401);
    expect((await verify(h, h.lastCode())).status).toBe(200);
  });

  it("sends three codes in fifteen minutes, and ten in a day", async () => {
    const h = harness();
    let sent = 0;
    for (let window = 0; window < 5; window++) {
      for (let i = 0; i < 4; i++) {
        const res = await start(h);
        if (res.status === 200) sent++;
        else expect([res.status, res.body.error]).toEqual([429, "rate_limited"]);
      }
      if (window === 0) expect(sent).toBe(3);
      h.clock.now += 15 * MINUTE;
      await h.scheduled(); // must not forget the day's count
    }
    expect(sent).toBe(10);
    expect(h.mails).toHaveLength(10);
    h.clock.now += DAY;
    expect((await start(h)).status).toBe(200);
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
