// The words an agent reads. Ported from Sources/Ata/AgentServer.swift, which decides: the
// Mac's local server and this one must answer alike, and Tests/Fixtures/agent-contract.json
// holds both to it.

import { fold } from "../fold";
import type { CloudMeeting, CloudPerson } from "../schema/cloud-meeting";
import type { MeetingLine } from "../store";

export const TEXT_CAP = 150_000;

const segmenter = new Intl.Segmenter("en", { granularity: "grapheme" });
const graphemes = (s: string) => Array.from(segmenter.segment(s), (g) => g.segment);
// Swift counts characters as people see them. Latin text has one per code unit, and
// skipping the segmenter there keeps an hour-long transcript cheap.
const ONE_PER_UNIT = /^[\n\x20-\u02ff\u2010-\u2027]*$/;
const count = (s: string) => {
  if (ONE_PER_UNIT.test(s)) return s.length;
  let n = 0;
  for (const _ of segmenter.segment(s)) n++;
  return n;
};

const minutes = (seconds: number) => `${Math.max(1, Math.round(seconds / 60))} min`;

export const listLine = (m: MeetingLine) => [
  m.id,
  m.title,
  m.started_local,
  m.duration_s === null ? "—" : minutes(m.duration_s),
  m.participants.join(", ") || "—",
  m.has_transcript ? "Transcript" : "No transcript",
  m.has_summary ? "Summary" : "No summary",
].join(" — ");

export const personLine = (p: CloudPerson) =>
  `${p.name} — ${p.meetings} ${p.meetings === 1 ? "meeting" : "meetings"}, latest ${p.last_seen_local}`;

export function meetingText(m: CloudMeeting, transcript: boolean): string {
  const header = [`# ${m.title}`, "", m.started_local];
  if (m.duration_s !== null) header.push(`Duration: ${minutes(m.duration_s)}`);
  if (m.participants.length) header.push(`Participants: ${m.participants.join(", ")}`);
  const summary = m.summary.trim();
  if (summary) header.push("", "## Summary", "", summary);
  const notes = m.notes.trim();
  if (notes) header.push("", "## Notes", "", notes);
  if (m.moments.length) {
    header.push("", "## Moments you marked", "");
    for (const o of m.moments) {
      const note = o.note?.trim();
      header.push(`- [${o.t}]${o.line === null ? "" : ` ${o.line}`}${note ? ` — ${note}` : ""}`);
    }
  }
  const rows: { t: string; line: string }[] = [];
  if (transcript && m.has_transcript) {
    header.push("", "## Transcript");
    for (const r of m.transcript) rows.push({ t: r.t, line: `[${r.t}] ${r.speaker}: ${r.text}` });
  }
  return capped(header.join("\n"), rows);
}

const cutNotice = (time: string) => `\n\nThe transcript is cut at about 150,000 characters, through ${time}.`;

function capped(header: string, rows: { t: string; line: string }[]): string {
  const whole = [header, ...rows.map((r) => r.line)].join("\n");
  // Never fewer code units than characters, so this is certainly short enough.
  if (whole.length <= TEXT_CAP) return whole;

  let size = count(header);
  const kept = [header];
  let last = "00:00";
  for (const row of rows) {
    size += 1 + count(row.line);
    if (size > TEXT_CAP) return kept.join("\n") + cutNotice(last);
    kept.push(row.line);
    last = row.t;
  }
  if (size <= TEXT_CAP) return whole;
  const notice = cutNotice("00:00");
  return graphemes(whole).slice(0, TEXT_CAP - count(notice)).join("") + notice;
}

/** Up to three places where the words are, for a search result. */
export function excerpts(m: CloudMeeting, words: string[]): string[] {
  const out: string[] = [];
  const add = (text: string | null) => {
    const s = text?.trim();
    if (s && out.length < 3 && !out.includes(s)) out.push(s);
  };
  for (const r of m.transcript) {
    if (out.length === 3) break;
    const body = snippet(r.text, words);
    if (body !== null) add(`[${r.t}] ${r.speaker}: ${body}`);
  }
  for (const text of [m.notes, m.summary, m.title]) add(snippet(text, words));
  return out;
}

/** The first of the words that is in the text, with 100 characters each side. */
function snippet(text: string, words: string[]): string | null {
  const whole = fold(text);
  const word = words.find((w) => whole.includes(w));
  if (word === undefined) return null;

  // Folding changes lengths, so find which character each folded one came from.
  const chars = graphemes(text);
  let folded = "";
  const origin: number[] = [];
  chars.forEach((c, i) => {
    const f = fold(c);
    folded += f;
    for (let k = 0; k < f.length; k++) origin.push(i);
  });
  const at = folded.indexOf(word);
  if (at < 0) return null;
  const start = Math.max(0, origin[at] - 100);
  const end = Math.min(chars.length, origin[at + word.length - 1] + 101);
  return (start > 0 ? "…" : "") + chars.slice(start, end).join("") + (end < chars.length ? "…" : "");
}
