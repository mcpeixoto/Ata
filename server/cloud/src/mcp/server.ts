import { ProtocolError, ProtocolErrorCode, Server } from "@modelcontextprotocol/server";
import { getMcpAuthContext } from "agents/mcp/server";
import { env } from "cloudflare:workers";
import { UserStore } from "../store";
import { INSTRUCTIONS, PROMPTS, promptText } from "./prompts";
import { callTool, TOOLS } from "./tools";

/**
 * A server for one request, over one person's meetings. The low-level `Server`, not
 * `McpServer`: that one answers bad arguments in its own words, and the Mac's server and
 * this one must say the same.
 */
export function createServer(): Server {
  const userId = getMcpAuthContext()?.props.userId;
  if (typeof userId !== "string" || !userId) throw new Error("no user for this request");
  const store = new UserStore(env.DB, userId);

  const server = new Server({ name: "ata", version: "1.0.0" }, {
    capabilities: { tools: {}, prompts: {} },
    instructions: INSTRUCTIONS,
  });
  server.setRequestHandler("tools/list", () => ({ tools: TOOLS }));
  server.setRequestHandler("tools/call", async ({ params }) => {
    const { text, isError } = await callTool(store, params.name, params.arguments ?? {});
    return { content: [{ type: "text", text }], isError };
  });
  server.setRequestHandler("prompts/list", () => ({ prompts: PROMPTS }));
  server.setRequestHandler("prompts/get", ({ params }) => {
    const text = promptText(params.name, params.arguments ?? {});
    if (text === null) throw new ProtocolError(ProtocolErrorCode.InvalidParams, "Invalid params");
    return {
      description: PROMPTS.find((p) => p.name === params.name)!.description,
      messages: [{ role: "user", content: { type: "text", text } }],
    };
  });
  return server;
}
