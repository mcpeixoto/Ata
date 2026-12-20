import { env, SELF } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";

// What each shipped app sends, or could at its limits. A refused ping never
// clears the app's counters and is sent again forever, so these only grow.
const common = {
  id: "6f1c2a4e-1b2c-4d3e-8f9a-0b1c2d3e4f5a",
  platform: "mac",
  version: "4.1.1",
  build: "411",
  os: "26.1",
  locale: "pt-PT",
};
const ata = { ...common, meetings: 2, minutes: 45 };
const other = { ...common, app: "polaris", platform: "ios" };

const post = (body: unknown) =>
  SELF.fetch("https://metrics.test/v1/ping", { method: "POST", body: JSON.stringify(body) });

const keys = (n: number, value = 1) =>
  Object.fromEntries(Array.from({ length: n }, (_, i) => [`event${i}`, value]));

// Funnel.knownNames in Ata 4.0 to 4.1.1.
const released = [
  "onboardingStep", "trialStarted", "limitHit", "firstTranscript",
  "paywallShown.onboarding", "paywallShown.eightyPercent", "paywallShown.firstTranscript", "paywallShown.limit",
  "paywallShown.settings", "paywallShown.feature", "paywallShown.recordHome",
  "purchased.monthly", "purchased.yearly", "purchased.lifetime",
  "featureLocked.askMeetings", "featureLocked.customTemplates", "featureLocked.documentExport",
];
// What the next version adds.
const next = [
  "onboardingDone", "restartStarted", "restartCompleted", "modelDownloadFailed",
  "accountCreated", "agentFirstCall", "agentCalls",
  "testRecording.ok", "testRecording.noMic", "testRecording.noMac", "testRecording.silent",
  "aiConnected.localClaudeDesktop", "aiConnected.localClaudeCode", "aiConnected.localCursor",
  "aiConnected.remoteClaude", "aiConnected.remoteChatGPT", "aiConnected.other",
];
const all = (names: string[], value: number) => Object.fromEntries(names.map((n) => [n, value]));

describe("every payload a released app sends", () => {
  beforeEach(() => env.DB.prepare("DELETE FROM pings").run());

  it.each([
    ["Ata 3.4.0, no funnel or campaign", { ...ata, version: "3.4.0" }],
    ["Ata with zeros", { ...ata, meetings: 0, minutes: 0 }],
    ["Ata with both counters at the cap", { ...ata, meetings: 10_000, minutes: 10_000 }],
    ["Ata 4 with a first step of 0", { ...ata, funnel: { onboardingStep: 0 } }],
    ["Ata 4 with an empty funnel", { ...ata, funnel: {} }],
    ["Ata 4 with every counter it knows", { ...ata, funnel: all(released, 1), campaign: "542370539" }],
    ["Ata 4 from an organic install", { ...ata, platform: "ios", campaign: "organic" }],
    ["24 funnel keys, the old limit", { ...ata, funnel: keys(24, 10_000) }],
    ["another app", { ...other, counts: { plans: 2 } }],
    ["another app with no counters", { ...other, counts: {} }],
    ["another app with eight counters", { ...other, counts: keys(8, 10_000) }],
    ["another app with a funnel and a campaign", { ...other, counts: {}, funnel: { limitHit: 1 }, campaign: "organic" }],
  ])("accepts %s", async (_, body) => {
    expect((await post(body)).status).toBe(204);
    const { results } = await env.DB.prepare("SELECT * FROM pings").all<Record<string, unknown>>();
    expect(results).toHaveLength(1);
    const sent = body as Record<string, unknown>;
    expect(results[0]).toMatchObject({
      app: sent.app ?? "ata",
      meetings: sent.meetings ?? 0,
      minutes: sent.minutes ?? 0,
      campaign: sent.campaign ?? null,
    });
    expect(JSON.parse(results[0].counts as string)).toEqual(sent.counts ?? {});
    expect(JSON.parse(results[0].funnel as string)).toEqual(sent.funnel ?? {});
  });
});

it("accepts the next version's 34 counters, all at the cap", async () => {
  const funnel = all([...released, ...next], 10_000);
  expect(Object.keys(funnel)).toHaveLength(34);
  const body = { ...ata, funnel, campaign: "meta-kb-01" };
  // Over the old 1 KB limit, which is why it went up.
  expect(JSON.stringify(body).length).toBeGreaterThan(1024);
  expect((await post(body)).status).toBe(204);
});
