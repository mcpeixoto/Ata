import { SELF } from "cloudflare:test";
import { describe, expect, it } from "vitest";

describe("the Worker", () => {
  it("answers /health", async () => {
    const res = await SELF.fetch("https://cloud.test/health");
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({ ok: true, service: "ata-cloud" });
  });

  it("answers 404 to anything it doesn't know", async () => {
    const res = await SELF.fetch("https://cloud.test/nothing");
    expect(res.status).toBe(404);
    expect(await res.json()).toEqual({ ok: false, error: "not_found" });
  });
});
