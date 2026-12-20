import { env } from "cloudflare:test";
import { exportPKCS8, generateKeyPair, jwtVerify } from "jose";
import { beforeEach, describe, expect, it } from "vitest";
import { harness, identityToken, NONCE, NOW, resetDB, rows } from "./helpers";

beforeEach(resetDB);

type H = ReturnType<typeof harness>;
const signIn = (h: H, identity_token: string, over: Record<string, unknown> = {}) =>
  h.fetch("POST", "/v1/auth/apple", { body: { identity_token, nonce: NONCE, device_name: "iPhone", platform: "ios", ...over } });

describe("POST /v1/auth/apple", () => {
  it("signs in and answers the agreed shape", async () => {
    const h = harness();
    const res = await signIn(h, await identityToken());
    expect(res.status).toBe(200);
    expect(res.body).toEqual({
      ok: true,
      token: expect.stringMatching(/^ata_dt_[A-Za-z0-9_-]{43}$/),
      device_id: expect.stringMatching(/^[0-9a-f-]{36}$/),
      user: { id: expect.stringMatching(/^u_[0-9A-Za-z]{22}$/), email_hint: null, has_apple: true },
    });
    expect((await h.fetch("GET", "/v1/account", { token: res.body.token })).status).toBe(200);
    expect(JSON.stringify(await rows("devices"))).not.toContain(res.body.token);
  });

  it("is the same account the next time", async () => {
    const h = harness();
    const first = await signIn(h, await identityToken());
    const second = await signIn(h, await identityToken());
    expect(second.body.user.id).toBe(first.body.user.id);
    expect(await rows("users")).toHaveLength(1);
  });

  it.each([
    ["another app's token", { aud: "com.example.other" }],
    ["another issuer", { iss: "https://evil.example" }],
    ["an expired token", { exp: NOW / 1000 - 1 }],
    ["another nonce", { nonce: "0".repeat(64) }],
    ["no nonce", { nonce: undefined }],
    ["no expiry", { exp: undefined }],
    ["several audiences", { aud: ["ai.interactive.ata", "com.example.other"] }],
  ])("refuses %s", async (_, claims) => {
    const res = await signIn(harness(), await identityToken(claims));
    expect([res.status, res.body]).toEqual([401, { ok: false, error: "invalid_token" }]);
    expect(await rows("users")).toHaveLength(0);
  });

  it("refuses a token signed by someone else, and text that isn't a token", async () => {
    const { privateKey } = await generateKeyPair("RS256");
    expect((await signIn(harness(), await identityToken({}, { key: privateKey }))).status).toBe(401);
    expect((await signIn(harness(), "not.a.token")).status).toBe(401);
  });

  it("refuses the same token twice", async () => {
    const h = harness();
    const token = await identityToken();
    expect((await signIn(h, token)).status).toBe(200);
    expect((await signIn(h, token)).status).toBe(401);
    expect(await rows("devices")).toHaveLength(1);
  });

  it("refuses unknown fields and a missing device", async () => {
    const h = harness();
    expect((await signIn(h, await identityToken(), { email: "a@b.com" })).body).toEqual({ ok: false, error: "unknown_field", field: "email" });
    expect((await signIn(h, await identityToken(), { platform: "windows" })).body).toEqual({ ok: false, error: "bad_request", field: "platform" });
    expect((await signIn(h, await identityToken(), { device_name: "  " })).status).toBe(400);
  });

  it("joins the account that already has the address, only if Apple checked it", async () => {
    const h = harness();
    const { userId } = await h.signIn("rita@example.com");
    const unchecked = await signIn(h, await identityToken({ sub: "x", email: "rita@example.com", email_verified: false }));
    expect(unchecked.body.user.id).not.toBe(userId);
    const checked = await signIn(h, await identityToken({ email: "Rita@example.com", email_verified: "true" }));
    expect(checked.body.user).toEqual({ id: userId, email_hint: "r***@example.com", has_apple: true });
    // The account now has its Apple ID; another one with the same address gets its own.
    const other = await signIn(h, await identityToken({ sub: "y", email: "rita@example.com", email_verified: true }));
    expect(other.body.user).toMatchObject({ email_hint: null, has_apple: true });
    expect(other.body.user.id).not.toBe(userId);
  });

  it("keeps Apple's refresh token encrypted, and revokes it when the account goes", async () => {
    const { privateKey, publicKey } = await generateKeyPair("ES256", { extractable: true });
    const h = harness({ APPLE_PRIVATE_KEY: await exportPKCS8(privateKey) });
    const { body } = await signIn(h, await identityToken(), { authorization_code: "c.code" });
    expect(h.appleCalls[0]).toMatchObject({
      path: "/auth/token", form: { client_id: "ai.interactive.ata", grant_type: "authorization_code", code: "c.code" },
    });
    const secret = await jwtVerify(h.appleCalls[0].form.client_secret, publicKey, {
      issuer: "TEAM000000", audience: "https://appleid.apple.com", subject: "ai.interactive.ata", currentDate: new Date(NOW),
    });
    expect(secret.protectedHeader).toMatchObject({ alg: "ES256", kid: "KEY0000000" });

    const [user] = await rows("users");
    expect(user.apple_refresh_enc).toBeTruthy();
    expect(JSON.stringify(user)).not.toContain("apple-refresh");

    expect((await h.fetch("DELETE", "/v1/account", { token: body.token, headers: { "X-Ata-Confirm": "delete" } })).status).toBe(200);
    expect(h.appleCalls[1]).toMatchObject({
      path: "/auth/revoke", form: { client_id: "ai.interactive.ata", token: "r.apple-refresh", token_type_hint: "refresh_token" },
    });
  });

  it("accepts a token made for the web sign-in", async () => {
    expect((await signIn(harness(), await identityToken({ aud: env.APPLE_SERVICES_ID }))).status).toBe(200);
  });
});
