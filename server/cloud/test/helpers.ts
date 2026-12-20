import { env } from "cloudflare:test";
import type { CloudMeeting } from "../src/schema/cloud-meeting";

export const NOW = Date.parse("2026-12-20T10:00:00.000Z");
export const MINUTE = 60_000;
export const DAY = 86_400_000;

export function meeting(over: Partial<CloudMeeting> = {}): CloudMeeting {
  return {
    schema_version: 1,
    id: "agent-mid",
    title: "Budget review",
    started_at: "2025-06-01T12:00:00Z",
    started_local: "2025-06-01 13:00",
    duration_s: 600,
    app: "Zoom",
    category: "work",
    participants: ["Alex", "Rita Almeida"],
    has_transcript: true,
    summary: "We agreed the next steps.",
    notes: "Lembrar de enviar a ata.",
    moments: [{ t: "00:10", line: "Rita Almeida: O orçamento ficou aprovado", note: "check the budget" }],
    transcript: [{ t: "00:10", speaker: "Rita Almeida", text: "O orçamento ficou aprovado" }],
    updated_at: "2026-12-20T10:00:00.000Z",
    ...over,
  };
}

export const iso = (t: number) => new Date(t).toISOString();

/** Children first: the tables reference users. */
const TABLES = ["meeting_search", "meeting_text", "meetings", "people", "web_sessions", "devices", "users",
  "email_codes", "web_flows", "apple_token_uses"];

export const rows = (table: string) =>
  env.DB.prepare(`SELECT * FROM ${table}`).all<Record<string, any>>().then((r) => r.results);

export async function resetDB() {
  await env.DB.batch(TABLES.map((t) => env.DB.prepare(`DELETE FROM ${t}`)));
}

export async function addUser(id: string) {
  await env.DB.prepare("INSERT INTO users (id, created_at) VALUES (?1, ?2)").bind(id, NOW).run();
}
