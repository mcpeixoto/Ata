import { beforeEach, describe, expect, it } from "vitest";
import {
  authorizePath, Browser, CLAUDE_REDIRECT, connect, exchange, field, harness, identityToken, mcp, MINUTE, registerApp, resetDB,
  rows, signInOnPage, VERIFIER,
} from "./helpers";

beforeEach(resetDB);

const EMAIL = "rita@example.com";
const text = (r: Response) => r.text();

describe("discovery", () => {
  it("tells an AI app where to sign in and how", async () => {
    const h = harness();
    const { body } = await h.fetch("GET", "/.well-known/oauth-authorization-server");
    expect(body).toMatchObject({
      issuer: "https://cloud.test",
      authorization_endpoint: "https://cloud.test/authorize",
      token_endpoint: "https://cloud.test/oauth/token",
      registration_endpoint: "https://cloud.test/oauth/register",
      client_id_metadata_document_supported: true,
      authorization_response_iss_parameter_supported: true,
    });
    expect(body.code_challenge_methods_supported).toContain("S256");
    expect(body.token_endpoint_auth_methods_supported).toContain("none");
    const resource = await h.fetch("GET", "/.well-known/oauth-protected-resource/mcp");
    expect(resource.body).toMatchObject({ resource: "https://cloud.test/mcp", authorization_servers: ["https://cloud.test"], resource_name: "Ata" });
  });
});

describe("connecting an AI app", () => {
  it("goes from registration to a token that lists the tools", async () => {
    const h = harness();
    const clientId = await registerApp(h);
    const browser = new Browser(h);
    const signIn = await browser.get(await authorizePath(clientId));
    expect(signIn.status).toBe(200);
    const back = await signInOnPage(h, browser, await text(signIn), EMAIL);
    expect(back).toBe(await authorizePath(clientId));

    const consent = await text(await browser.get(back));
    for (const s of ["Let Claude read your meetings?", "claude.ai", "full transcripts", "never gets audio", "r***@example.com"]) expect(consent).toContain(s);
    const done = await browser.post("/authorize", { handle: field(consent, "handle"), user: field(consent, "user"), decision: "approve" });
    expect(done.status).toBe(302);
    const to = new URL(done.headers.get("Location")!);
    expect(to.origin + to.pathname).toBe(CLAUDE_REDIRECT);
    expect(to.searchParams.get("state")).toBe("app-state");
    expect(to.searchParams.get("iss")).toBe("https://cloud.test");

    const form = { grant_type: "authorization_code", code: to.searchParams.get("code")!, redirect_uri: CLAUDE_REDIRECT };
    expect((await exchange(h, clientId, { ...form, code_verifier: "w".repeat(64) })).status).toBe(400);
    // The wrong verifier may have used the code up, so connect again for the good path.
    const { access, refresh } = await connect(h, EMAIL);
    const { body } = await mcp(h, access, "tools/list");
    expect(body.result.tools.map((t: any) => t.name)).toEqual(["list_meetings", "get_meeting", "search_meetings", "list_people"]);
    expect(refresh).toBeTruthy();
  });

  it("refreshes", async () => {
    const h = harness();
    const { clientId, refresh } = await connect(h, EMAIL);
    const { status, body } = await exchange(h, clientId, { grant_type: "refresh_token", refresh_token: refresh });
    expect(status).toBe(200);
    expect((await mcp(h, body.access_token, "tools/list")).status).toBe(200);
  });

  it("sends the person back with access_denied when they say no", async () => {
    const h = harness();
    const clientId = await registerApp(h);
    const browser = new Browser(h);
    const back = await signInOnPage(h, browser, await text(await browser.get(await authorizePath(clientId))), EMAIL);
    const consent = await text(await browser.get(back));
    const res = await browser.post("/authorize", { handle: field(consent, "handle"), user: field(consent, "user"), decision: "deny" });
    expect(new URL(res.headers.get("Location")!).searchParams.get("error")).toBe("access_denied");
  });

  it("reaches the same account as the app, by email or by Apple", async () => {
    const h = harness();
    const { userId } = await h.signIn(EMAIL);
    const clientId = await registerApp(h);
    const browser = new Browser(h);
    const page = await text(await browser.get(await authorizePath(clientId)));
    const start = await browser.get(`/auth/apple/start?flow=${field(page, "flow")}`);
    const apple = new URL(start.headers.get("Location")!);
    expect(Object.fromEntries(apple.searchParams)).toMatchObject({
      client_id: "ai.interactive.ata.web", redirect_uri: "https://cloud.test/auth/apple/callback",
      response_type: "code id_token", response_mode: "form_post", scope: "email",
    });
    const id_token = await identityToken({
      aud: "ai.interactive.ata.web", nonce: apple.searchParams.get("nonce")!, email: EMAIL, email_verified: true,
    });
    const res = await browser.post("/auth/apple/callback", { state: apple.searchParams.get("state")!, id_token }, "https://appleid.apple.com");
    expect(res.status).toBe(303);
    expect(field(await text(await browser.get(res.headers.get("Location")!)), "user")).toBe(userId);
    expect(await rows("users")).toHaveLength(1);
  });

  it("speaks Portuguese to a browser that does", async () => {
    const h = harness();
    const page = await text(await new Browser(h, "pt-PT,pt;q=0.9,en;q=0.5").get(await authorizePath(await registerApp(h))));
    expect(page).toContain('lang="pt"');
    expect(page).toContain("Entrar na Ata");
  });

  it("shows a wrong code on the page and lets the person try again", async () => {
    const h = harness();
    const browser = new Browser(h);
    const flow = field(await text(await browser.get(await authorizePath(await registerApp(h)))), "flow");
    await browser.post("/auth/email/start", { flow, email: EMAIL });
    const code = h.lastCode();
    const bad = await browser.post("/auth/email/verify", { flow, email: EMAIL, code: code === "000000" ? "000001" : "000000" });
    expect(bad.status).toBe(401);
    expect(await text(bad)).toContain("That code isn't right");
    expect((await browser.post("/auth/email/verify", { flow, email: EMAIL, code })).status).toBe(303);
  });
});

describe("email sign-in on the page when it can't work", () => {
  it("says so when no mail can be sent, instead of asking for a code", async () => {
    const h = harness({}, { mail: "none" });
    const browser = new Browser(h);
    const flow = field(await text(await browser.get(await authorizePath(await registerApp(h)))), "flow");
    const res = await browser.post("/auth/email/start", { flow, email: EMAIL });
    const page = await text(res);
    expect(res.status).toBe(503);
    expect(page).toContain("Signing in by email isn't available right now.");
    expect(page).not.toContain("six-digit code");
  });

  it("says when to come back after too many wrong codes", async () => {
    const h = harness();
    for (let round = 0; round < 6; round++) {
      await h.fetch("POST", "/v1/auth/email/start", { body: { email: EMAIL } });
      const wrong = h.lastCode() === "000000" ? "000001" : "000000";
      for (let i = 0; i < 5; i++) {
        await h.fetch("POST", "/v1/auth/email/verify", { body: { email: EMAIL, code: wrong, device_name: "Mac", platform: "mac" } });
      }
      h.clock.now += 16 * MINUTE;
    }
    const browser = new Browser(h, "pt-PT");
    const flow = field(await text(await browser.get(await authorizePath(await registerApp(h)))), "flow");
    const res = await browser.post("/auth/email/start", { flow, email: EMAIL });
    expect(res.status).toBe(429);
    expect(await text(res)).toContain("Tenta outra vez amanhã");
  });
});

describe("what /authorize refuses", () => {
  it("an app or an address it doesn't know, without redirecting there", async () => {
    const h = harness();
    const clientId = await registerApp(h);
    for (const path of [await authorizePath("nobody"), await authorizePath(clientId, { redirect_uri: "https://evil.example/cb" })]) {
      const res = await new Browser(h).get(path);
      expect(res.status).toBe(400);
      expect(res.headers.get("Location")).toBeNull();
    }
  });

  it("a sign-in finished in another browser than the one that began it", async () => {
    const h = harness();
    const attacker = new Browser(h);
    const flow = field(await text(await attacker.get(await authorizePath(await registerApp(h)))), "flow");
    await attacker.post("/auth/email/start", { flow, email: "attacker@example.com" });
    const victim = new Browser(h);
    const res = await victim.post("/auth/email/verify", { flow, email: "attacker@example.com", code: h.lastCode() });
    expect(res.status).toBe(400);
    expect(victim.cookies.size).toBe(0);
  });

  it("a form posted from another site", async () => {
    const h = harness();
    const browser = new Browser(h);
    const flow = field(await text(await browser.get(await authorizePath(await registerApp(h)))), "flow");
    for (const origin of ["https://evil.example", "null", null]) {
      expect((await browser.post("/auth/email/start", { flow, email: EMAIL }, origin)).status).toBe(403);
    }
    expect(h.mails).toHaveLength(0);
  });

  it("consent for an account other than the one on the page, or without a session", async () => {
    const h = harness();
    const path = await authorizePath(await registerApp(h));
    const browser = new Browser(h);
    const page = await text(await browser.get(await signInOnPage(h, browser, await text(await browser.get(path)), EMAIL)));
    const answer = { handle: field(page, "handle"), user: field(page, "user"), decision: "approve" };
    expect((await browser.post("/authorize", { ...answer, user: "u_someone" })).status).toBe(400);
    h.clock.now += 61 * MINUTE;
    expect((await browser.post("/authorize", answer)).status).toBe(400);
  });

  it("to go anywhere but /authorize after switching accounts", async () => {
    const h = harness();
    const path = await authorizePath(await registerApp(h));
    const browser = new Browser(h);
    const back = await signInOnPage(h, browser, await text(await browser.get(path)), EMAIL);
    expect((await browser.post("/auth/switch", { return_to: "https://evil.example" })).status).toBe(400);
    expect((await browser.post("/auth/switch", { return_to: "//evil.example" })).status).toBe(400);
    expect((await browser.post("/auth/switch", { return_to: back })).headers.get("Location")).toBe(back);
    expect(await rows("web_sessions")).toHaveLength(0);
    expect(await text(await browser.get(back))).toContain("Sign in to Ata");
  });
});

describe("the pages", () => {
  it("show an AI app's own words as text, and can't be framed", async () => {
    const h = harness();
    const clientId = await registerApp(h, "<script>alert(1)</script>");
    const browser = new Browser(h);
    const first = await browser.get(await authorizePath(clientId));
    const page = await browser.get(await signInOnPage(h, browser, await text(first), EMAIL));
    const html = await text(page);
    expect(html).not.toContain("<script>");
    expect(html).toContain("&#60;script&#62;");
    for (const res of [first, page]) {
      expect(res.headers.get("X-Frame-Options")).toBe("DENY");
      expect(res.headers.get("Content-Security-Policy")).toContain("frame-ancestors 'none'");
      expect(res.headers.get("Content-Security-Policy")).toContain("default-src 'none'");
      expect(res.headers.get("Cache-Control")).toBe("no-store");
    }
  });
});
