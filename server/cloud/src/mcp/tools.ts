// The four read-only tools, with the same names, arguments and sentences as the Mac's
// local server (Sources/Ata/AgentServer.swift).

import { fold, words } from "../fold";
import type { UserStore } from "../store";
import { excerpts, listLine, meetingText, personLine } from "./format";

const schema = (properties: Record<string, { type: string; description?: string }>, required?: string[]) =>
  ({ type: "object" as const, properties, ...(required ? { required } : {}) });
const annotations = { readOnlyHint: true, destructiveHint: false, openWorldHint: false };

export const TOOLS = [
  {
    name: "list_meetings", title: "List meetings", description: "List your meetings, newest first.", annotations,
    inputSchema: schema({ limit: { type: "integer" }, after: { type: "string" }, before: { type: "string" }, query: { type: "string" } }),
  },
  {
    name: "get_meeting", title: "Read a meeting", description: "Read one meeting, including its notes and transcript.", annotations,
    inputSchema: schema({
      id: { type: "string" },
      offset: { type: "integer", description: "Only to read on after an answer that was cut: the number it gave." },
      transcript: { type: "boolean" },
    }, ["id"]),
  },
  {
    name: "search_meetings", title: "Search meetings", description: "Search meetings for every word of a query.", annotations,
    inputSchema: schema({ query: { type: "string" }, limit: { type: "integer" } }, ["query"]),
  },
  {
    name: "list_people", title: "List people", description: "List people Ata knows by name.", annotations,
    inputSchema: schema({}),
  },
];

/** A sentence for the agent about what was wrong with its call. */
class ToolError extends Error {}

type Args = Record<string, unknown>;

function boundedInt(name: string, v: unknown, fallback: number, max: number): number {
  if (v === undefined) return fallback;
  // Some agents write a number as text: "5".
  const n = typeof v === "string" && /^\s*[+-]?[0-9]+\s*$/.test(v) ? Number(v) : v;
  if (typeof n !== "number" || !Number.isInteger(n) || Math.abs(n) >= 2 ** 63) throw new ToolError(`The ${name} has to be a whole number.`);
  return Math.min(max, Math.max(0, n));
}

const TIME = /^\s*(\d{4})-(\d{1,2})-(\d{1,2})T(\d{1,2}):(\d{2}):(\d{2})(\.\d+)?(?:Z|([+-])(\d{2})(?::?(\d{2}))?)$/;
const DAY = /^\s*(\d{4})-(\d{1,2})-(\d{1,2})/;

/** A time, or a whole day in UTC. As lenient as Swift's formatter: what follows a day is ignored. */
function parseWhen(v: unknown): { at: number; wholeDay: boolean } | null {
  if (v === undefined || v === "") return null;
  if (typeof v === "string") {
    // Day 0 of the next month is the last day of this one, so 31 February is refused.
    const real = (m: RegExpExecArray) => Number(m[2]) >= 1 && Number(m[2]) <= 12 && Number(m[3]) >= 1
      && Number(m[3]) <= new Date(Date.UTC(+m[1], +m[2], 0)).getUTCDate();
    const t = TIME.exec(v);
    if (t && real(t) && Number(t[4]) <= 24 && Number(t[5]) < 60 && Number(t[6]) < 60) {
      const offset = (t[8] === "-" ? -1 : 1) * (Number(t[9] ?? 0) * 60 + Number(t[10] ?? 0));
      const ms = Math.floor(Number(t[7] ?? 0) * 1000);
      return { at: Date.UTC(+t[1], +t[2] - 1, +t[3], +t[4], +t[5] - offset, +t[6], ms), wholeDay: false };
    }
    const d = DAY.exec(v);
    if (d && real(d)) return { at: Date.UTC(+d[1], +d[2] - 1, +d[3]), wholeDay: true };
  }
  throw new ToolError("That date has to be ISO 8601.");
}

async function listMeetings(store: UserStore, args: Args): Promise<string> {
  const limit = boundedInt("limit", args.limit, 20, 100);
  const after = parseWhen(args.after);
  const before = parseWhen(args.before);
  if (args.query !== undefined && typeof args.query !== "string") throw new ToolError("Say which words to search for.");
  const found = await store.findMeetings({
    words: words(fold(args.query ?? "")),
    from: after?.at,
    until: before && !before.wholeDay ? before.at : undefined,
    before: before?.wholeDay ? before.at + 86_400_000 : undefined, // "before" a day includes that day
    limit,
  });
  if (found.length > 0) return found.map(listLine).join("\n");
  return (await store.findMeetings({ limit: 1 })).length > 0 ? "No meetings match." : "No meetings yet";
}

async function getMeeting(store: UserStore, args: Args): Promise<string> {
  const id = typeof args.id === "string" ? args.id.trim() : "";
  if (!id) throw new ToolError("Say which meeting.");
  if (args.transcript !== undefined && typeof args.transcript !== "boolean") throw new ToolError("That value has to be true or false.");
  const offset = boundedInt("offset", args.offset, 0, Number.MAX_SAFE_INTEGER);
  const meeting = await store.getMeeting(id.normalize("NFC"));
  if (!meeting) throw new ToolError("No meeting with that id.");
  const text = meetingText(meeting, args.transcript ?? true, offset);
  if (text === null) throw new ToolError("There is nothing at that offset: the transcript is shorter.");
  return text;
}

async function searchMeetings(store: UserStore, args: Args): Promise<string> {
  const query = typeof args.query === "string" ? words(fold(args.query)) : [];
  if (query.length === 0) throw new ToolError("Say which words to search for.");
  const hits = await store.findMeetings({ words: query, limit: boundedInt("limit", args.limit, 10, 50) });
  const blocks: string[] = [];
  // One at a time: fifty long transcripts would not fit in memory together.
  for (const hit of hits) {
    const meeting = await store.getMeeting(hit.id);
    if (!meeting) continue;
    blocks.push([`${hit.id} — ${hit.title} — ${hit.started_local}`, ...excerpts(meeting, query).map((e) => `- ${e}`)].join("\n"));
  }
  return blocks.join("\n\n") || "No meetings match.";
}

async function listPeople(store: UserStore): Promise<string> {
  return (await store.people()).map(personLine).join("\n") || "No named people yet.";
}

export async function callTool(store: UserStore, name: string, args: Args): Promise<{ text: string; isError: boolean }> {
  try {
    switch (name) {
      case "list_meetings": return { text: await listMeetings(store, args), isError: false };
      case "get_meeting": return { text: await getMeeting(store, args), isError: false };
      case "search_meetings": return { text: await searchMeetings(store, args), isError: false };
      case "list_people": return { text: await listPeople(store), isError: false };
    }
    return { text: "Ata has no tool by that name.", isError: true };
  } catch (e) {
    if (e instanceof ToolError) return { text: e.message, isError: true };
    throw e;
  }
}
