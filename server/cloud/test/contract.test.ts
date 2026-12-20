// The same calls as Tests/AtaTests/AgentContractTests.swift, against the same file: an AI
// app has to get the same answer from the Mac's local server and from this one. The Swift
// side decides. When this fails after the file changed, the fix goes in src/mcp/.

import { env } from "cloudflare:test";
import { beforeAll, describe, expect, it } from "vitest";
import { sha256Hex } from "../src/auth/tokens";
import { callTool, harness, makeUser, mcp, resetDB, type Harness, type Person } from "./helpers";

interface Call {
  name: string;
  tool: string;
  arguments: object;
  surfaces: string[];
  is_error: boolean;
  text?: string;
  text_bytes?: number;
  text_sha256?: string;
}
interface Fixture {
  meetings: { cloud: Record<string, any> }[];
  people_cloud: object[];
  tools: object[];
  prompts: object[];
  calls: Call[];
  prompt_calls: { name: string; prompt: string; arguments: object; text?: string; error_code?: number }[];
}
const fixture: Fixture = JSON.parse(env.CONTRACT_FIXTURES);

let h: Harness;
let who: Person;

const timestamp = (ms: number) => {
  const s = Math.floor(ms / 1000);
  const two = (n: number) => String(n).padStart(2, "0");
  return (s >= 3600 ? `${Math.floor(s / 3600)}:` : "") + `${two(Math.floor((s % 3600) / 60))}:${two(s % 60)}`;
};

beforeAll(async () => {
  await resetDB();
  h = harness();
  who = await makeUser(h, "contract");
  for (const { cloud: { repeat, ...meeting } } of fixture.meetings) {
    // The long meeting is written as one line and how often it comes.
    for (let i = 0; i < (repeat?.count ?? 0); i++) {
      meeting.transcript.push({ t: timestamp(i * repeat.every_ms), speaker: repeat.speaker, text: repeat.text });
    }
    const res = await h.fetch("PUT", `/v1/meetings/${encodeURIComponent(meeting.id)}`, { token: who.device, body: meeting });
    expect(res.body, meeting.id).toMatchObject({ ok: true });
  }
  const people = await h.fetch("PUT", "/v1/people", { token: who.device, body: { schema_version: 1, people: fixture.people_cloud } });
  expect(people.status).toBe(200);
});

describe("the contract with the Mac's server", () => {
  it.each(fixture.calls.filter((c) => c.surfaces.includes("remote")))("$name", async (call) => {
    const { text, isError } = await callTool(h, who.mcp, call.tool, call.arguments);
    expect(isError).toBe(call.is_error);
    expect(text).toBe(text.normalize("NFC"));
    if (call.text !== undefined) return expect(text).toBe(call.text);
    expect(new TextEncoder().encode(text).byteLength).toBe(call.text_bytes);
    expect(await sha256Hex(text)).toBe(call.text_sha256);
  });

  it("the tools and their arguments", async () => {
    const { body } = await mcp(h, who.mcp, "tools/list");
    expect(body.result.tools.map(({ name, inputSchema }: any) => ({ name, inputSchema }))).toEqual(fixture.tools);
  });

  it("the prompts", async () => {
    const { body } = await mcp(h, who.mcp, "prompts/list");
    expect(body.result.prompts).toEqual(fixture.prompts);
  });

  it.each(fixture.prompt_calls)("$name", async (call) => {
    const { body } = await mcp(h, who.mcp, "prompts/get", { name: call.prompt, arguments: call.arguments });
    expect(body.error?.code).toBe(call.error_code);
    expect(body.result?.messages[0].content.text).toBe(call.text);
  });
});
