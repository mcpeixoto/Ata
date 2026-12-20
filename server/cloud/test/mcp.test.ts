import { beforeEach, describe, expect, it } from "vitest";
import { callTool, connect, harness, mcp, meeting, resetDB, type Harness } from "./helpers";

let h: Harness;
let access: string;
let device: string;
const put = (over: Parameters<typeof meeting>[0]) => {
  const m = meeting(over);
  return h.fetch("PUT", `/v1/meetings/${encodeURIComponent(m.id)}`, { token: device, body: m });
};
beforeEach(async () => {
  await resetDB();
  h = harness();
  device = (await h.signIn("rita@example.com")).token;
  ({ access } = await connect(h, "rita@example.com"));
});

describe("the MCP server", () => {
  it.each(["2025-06-18", "2025-03-26"])("answers initialize for %s", async (protocolVersion) => {
    const { body } = await mcp(h, access, "initialize", { protocolVersion, capabilities: {}, clientInfo: { name: "t", version: "0" } });
    expect(body.result).toMatchObject({ protocolVersion, serverInfo: { name: "ata" }, capabilities: { tools: {}, prompts: {} } });
    expect(body.result.instructions).toContain("chose to sync");
  });

  it("refuses an enormous call", async () => {
    expect((await mcp(h, access, "tools/list", {}, { "Content-Length": "1000001" })).status).toBe(413);
  });

  const headers = () => ({ "Content-Type": "application/json", Accept: "application/json, text/event-stream", Host: "cloud.test", Authorization: `Bearer ${access}` });

  it("refuses an enormous call that doesn't say its length", async () => {
    // Chunked: no Content-Length, so only counting the bytes can stop it.
    const chunk = new TextEncoder().encode(" ".repeat(64 * 1024));
    let sent = 0;
    const body = new ReadableStream<Uint8Array>({
      pull(controller) {
        if (sent > 1_100_000) return controller.close();
        controller.enqueue(chunk);
        sent += chunk.byteLength;
      },
    });
    const res = await h.raw("/mcp", { method: "POST", body, headers: headers() });
    expect(res.status).toBe(413);
    expect(await res.json()).toEqual({ ok: false, error: "payload_too_large" });
  });

  it("still answers a call that doesn't say its length", async () => {
    const json = new TextEncoder().encode(JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/list", params: {} }));
    const body = new ReadableStream<Uint8Array>({ start(c) { c.enqueue(json); c.close(); } });
    const res = await h.raw("/mcp", { method: "POST", body, headers: headers() });
    expect(res.status).toBe(200);
    expect(await res.text()).toContain("search_meetings");
  });

  it("marks every tool read-only", async () => {
    const { body } = await mcp(h, access, "tools/list");
    for (const t of body.result.tools) expect(t.annotations).toEqual({ readOnlyHint: true, destructiveHint: false, openWorldHint: false });
  });

  it("lists and fills the three prompts", async () => {
    const { body } = await mcp(h, access, "prompts/list");
    expect(body.result.prompts.map((p: any) => p.name)).toEqual(["daily_brief", "prepare_for_meeting", "open_action_items"]);
    const get = async (name: string, args?: object) => (await mcp(h, access, "prompts/get", { name, arguments: args })).body;
    expect((await get("prepare_for_meeting", { topic: "Rita" })).result.messages[0].content.text).toContain("about: Rita.");
    expect((await get("open_action_items")).result.messages[0].content.text).toContain("7 days ago");
    expect((await get("open_action_items", { days: "500" })).result.messages[0].content.text).toContain("90 days ago");
    for (const [name, args] of [["prepare_for_meeting", {}], ["prepare_for_meeting", { topic: " " }], ["open_action_items", { days: "soon" }], ["nothing", {}]] as const) {
      expect((await get(name, args)).error).toMatchObject({ code: -32602 });
    }
  });

  it("refuses a browser on another site, and needs no Origin from anyone else", async () => {
    expect((await mcp(h, access, "tools/list", {}, { Origin: "https://evil.example" })).status).toBe(403);
    expect((await mcp(h, access, "tools/list", {}, { Origin: "https://claude.ai" })).status).toBe(200);
    expect((await mcp(h, access, "tools/list")).status).toBe(200);
  });
});

describe("the tools", () => {
  it("read what the app synced", async () => {
    await put({});
    expect((await callTool(h, access, "list_meetings")).text)
      .toBe("agent-mid — Budget review — 2025-06-01 13:00 — 10 min — Alex, Rita Almeida — Transcript — Summary");
    expect((await callTool(h, access, "get_meeting", { id: "agent-mid" })).text).toBe([
      "# Budget review", "", "2025-06-01 13:00", "Duration: 10 min", "Participants: Alex, Rita Almeida",
      "", "## Summary", "", "We agreed the next steps.", "", "## Notes", "", "Lembrar de enviar a ata.",
      "", "## Moments you marked", "", "- [00:10] Rita Almeida: O orçamento ficou aprovado — check the budget",
      "", "## Transcript", "[00:10] Rita Almeida: O orçamento ficou aprovado",
    ].join("\n"));
  });

  it("stop seeing a meeting as soon as it's deleted", async () => {
    await put({});
    await h.fetch("DELETE", "/v1/meetings/agent-mid", { token: device });
    expect((await callTool(h, access, "list_meetings")).text).toBe("No meetings yet");
    expect((await callTool(h, access, "search_meetings", { query: "orçamento" })).text).toBe("No meetings match.");
    expect(await callTool(h, access, "get_meeting", { id: "agent-mid" })).toEqual({ text: "No meeting with that id.", isError: true });
  });

  it("cut excerpts by what people see as characters", async () => {
    const family = "👨‍👩‍👧";
    await put({ transcript: [{ t: "00:10", speaker: "A", text: `${family.repeat(150)} Orçamento ${"é".normalize("NFD").repeat(150)}` }] });
    const { text } = await callTool(h, access, "search_meetings", { query: "ORCAMENTO" });
    expect(text.split("\n")[1]).toBe(`- [00:10] A: …${family.repeat(99)} Orçamento ${"é".normalize("NFD").repeat(99)}…`);
  });

  it("take a search of many words, and quotes or percent signs as text", async () => {
    await put({ notes: Array.from({ length: 60 }, (_, i) => `w${i}`).join(" ") });
    expect((await callTool(h, access, "search_meetings", { query: Array.from({ length: 60 }, (_, i) => `w${i}`).join(" ") })).text).toContain("agent-mid");
    expect((await callTool(h, access, "search_meetings", { query: "' OR zz=zz --" })).text).toBe("No meetings match.");
    expect((await callTool(h, access, "search_meetings", { query: "%_%" })).isError).toBe(true);
  });

  it("trim a header that is too long by itself", async () => {
    await put({ notes: "n".repeat(170_000), transcript: [], moments: [], has_transcript: false });
    const { text } = await callTool(h, access, "get_meeting", { id: "agent-mid" });
    expect(text).toHaveLength(150_000);
    expect(text.endsWith("The transcript is cut at about 150,000 characters, through 00:00.")).toBe(true);
  });
});
