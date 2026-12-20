import { beforeEach, describe, expect, it } from "vitest";
import { authorizePath, Browser, field, harness, identityToken, NONCE, registerApp, resetDB, rows, signInOnPage } from "./helpers";

beforeEach(resetDB);

const body = async () => ({ identity_token: await identityToken(), nonce: NONCE, device_name: "iPhone", platform: "ios" });

describe.each(["", "<APPLE_SERVICES_ID>"])("without Apple's Services ID (%j)", (APPLE_SERVICES_ID) => {
  it("the page offers only email, and that works", async () => {
    const h = harness({ APPLE_SERVICES_ID });
    const browser = new Browser(h);
    const page = await (await browser.get(await authorizePath(await registerApp(h)))).text();
    expect(page).not.toMatch(/with Apple|\/auth\/apple/);
    expect(page).not.toContain('<p class="muted">or</p>');
    const again = await (await browser.post("/auth/email/start", { flow: field(page, "flow"), email: "nobody" })).text();
    expect(again).not.toMatch(/with Apple|\/auth\/apple/);
    expect((await browser.get(await signInOnPage(h, browser, page, "a@example.com"))).status).toBe(200);
  });

  it("every Apple address says it isn't available", async () => {
    const h = harness({ APPLE_SERVICES_ID });
    const browser = new Browser(h);
    const flow = field(await (await browser.get(await authorizePath(await registerApp(h)))).text(), "flow");
    for (const res of [
      await browser.get(`/auth/apple/start?flow=${flow}`),
      await browser.post("/auth/apple/callback", { state: flow, id_token: await identityToken() }, "https://appleid.apple.com"),
    ]) {
      expect(res.status).toBe(503);
      expect(res.headers.get("Location")).toBeNull();
      expect(await res.text()).toContain("Signing in with Apple isn't available");
    }
    const app = await h.fetch("POST", "/v1/auth/apple", { body: await body() });
    expect([app.status, app.body]).toEqual([503, { ok: false, error: "apple_unavailable" }]);
    expect(await rows("users")).toHaveLength(0);
  });
});

describe("with the Services ID but no private key", () => {
  it("the page offers Apple, and sign-in and deletion work without calling Apple", async () => {
    const h = harness({ APPLE_PRIVATE_KEY: undefined });
    const page = await (await new Browser(h).get(await authorizePath(await registerApp(h)))).text();
    expect(page).toContain("Continue with Apple");
    expect(page).toContain('<p class="muted">or</p>');
    const { status, body: b } = await h.fetch("POST", "/v1/auth/apple", { body: { ...(await body()), authorization_code: "c.code" } });
    expect(status).toBe(200);
    expect((await h.fetch("DELETE", "/v1/account", { token: b.token, headers: { "X-Ata-Confirm": "delete" } })).status).toBe(200);
    expect(h.appleCalls).toEqual([]);
  });
});
