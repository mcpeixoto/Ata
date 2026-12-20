// What the apps send for one meeting, already resolved: names instead of speaker labels,
// times already formatted. There is no field for audio or a voice print, and there must not be.

import { HttpError } from "../http";
import { array, bad, isoTime, nullable, object, string } from "./strict";

export interface Moment {
  t: string;
  line: string | null;
  note: string | null;
}

export interface TranscriptLine {
  t: string;
  speaker: string;
  text: string;
}

export interface CloudMeeting {
  schema_version: 1;
  id: string;
  title: string;
  started_at: string;
  started_local: string;
  duration_s: number | null;
  app: string | null;
  category: "work" | "personal" | null;
  participants: string[];
  has_transcript: boolean;
  summary: string;
  notes: string;
  moments: Moment[];
  transcript: TranscriptLine[];
  updated_at: string;
}

export interface CloudPerson {
  name: string;
  meetings: number;
  last_seen_local: string;
}

/** Lengths are in UTF-16 code units (JavaScript's `length`, Swift's `utf16.count`). */
export const LIMITS = {
  bodyBytes: 1_500_000,
  peopleBytes: 500_000,
  id: 200,
  title: 300,
  app: 120,
  participants: 100,
  name: 120,
  summary: 60_000,
  notes: 200_000,
  moments: 500,
  momentLine: 20_200, // "speaker: text"
  momentNote: 20_000,
  transcriptLines: 20_000,
  transcriptText: 20_000,
  transcriptBytes: 1_000_000,
  people: 1_000,
} as const;

export const QUOTA = { meetings: 5_000, bytes: 150_000_000 } as const;

const MEETING_KEYS = ["schema_version", "id", "title", "started_at", "started_local", "duration_s", "app", "category",
  "participants", "has_transcript", "summary", "notes", "moments", "transcript", "updated_at"] as const;
const LOCAL_TIME = /^\d{4}-\d{2}-\d{2} \d{2}:\d{2}$/;
const TIMESTAMP = /^(\d{1,4}:)?\d{2}:\d{2}$/;
const ID = /^[^/\p{Cc}]+$/u;

function version(v: unknown): 1 {
  if (v !== 1) throw new HttpError("unsupported_schema", 400);
  return 1;
}

/**
 * A meeting id is a folder name. macOS and iOS can spell the same accented name in two
 * ways, so ids are kept in one (NFC), or one meeting would be stored twice.
 */
export const meetingId = (v: unknown) =>
  string(typeof v === "string" ? v.normalize("NFC") : v, "id", { min: 1, max: LIMITS.id, pattern: ID });

export function parseMeeting(body: unknown): CloudMeeting {
  // The version is looked at first: a newer app deserves "unsupported", not "unknown field".
  if (typeof body === "object" && body !== null && "schema_version" in body) version(body.schema_version);
  const m = object(body, MEETING_KEYS);
  const t = (v: unknown, path: string) => string(v, path, { max: 12, pattern: TIMESTAMP });

  const duration = nullable(m.duration_s, (v) => {
    if (typeof v !== "number" || !Number.isFinite(v) || v < 0) throw bad("duration_s");
    return v;
  });
  const category = nullable(m.category, (v) => {
    if (v !== "work" && v !== "personal") throw bad("category");
    return v;
  });
  if (typeof m.has_transcript !== "boolean") throw bad("has_transcript");
  const transcript = array(m.transcript, "transcript", LIMITS.transcriptLines, (v, path) => {
    const r = object(v, ["t", "speaker", "text"], path);
    return {
      t: t(r.t, `${path}.t`),
      speaker: string(r.speaker, `${path}.speaker`, { max: LIMITS.name }),
      text: string(r.text, `${path}.text`, { max: LIMITS.transcriptText }),
    };
  });
  if (new TextEncoder().encode(JSON.stringify(transcript)).byteLength > LIMITS.transcriptBytes) throw bad("transcript");

  return {
    schema_version: version(m.schema_version),
    id: meetingId(m.id),
    title: string(m.title, "title", { max: LIMITS.title }),
    started_at: isoTime(m.started_at, "started_at"),
    started_local: string(m.started_local, "started_local", { max: 16, pattern: LOCAL_TIME }),
    duration_s: duration,
    app: nullable(m.app, (v) => string(v, "app", { max: LIMITS.app })),
    category,
    participants: array(m.participants, "participants", LIMITS.participants, (v, path) => string(v, path, { min: 1, max: LIMITS.name })),
    has_transcript: m.has_transcript,
    summary: string(m.summary, "summary", { max: LIMITS.summary }),
    notes: string(m.notes, "notes", { max: LIMITS.notes }),
    moments: array(m.moments, "moments", LIMITS.moments, (v, path) => {
      const o = object(v, ["t", "line", "note"], path);
      return {
        t: t(o.t, `${path}.t`),
        line: nullable(o.line, (x) => string(x, `${path}.line`, { max: LIMITS.momentLine })),
        note: nullable(o.note, (x) => string(x, `${path}.note`, { max: LIMITS.momentNote })),
      };
    }),
    transcript,
    updated_at: isoTime(m.updated_at, "updated_at"),
  };
}

export function parsePeople(body: unknown): CloudPerson[] {
  if (typeof body === "object" && body !== null && "schema_version" in body) version(body.schema_version);
  const b = object(body, ["schema_version", "people"]);
  version(b.schema_version);
  return array(b.people, "people", LIMITS.people, (v, path) => {
    const p = object(v, ["name", "meetings", "last_seen_local"], path);
    if (typeof p.meetings !== "number" || !Number.isSafeInteger(p.meetings) || p.meetings < 0) throw bad(`${path}.meetings`);
    return {
      name: string(p.name, `${path}.name`, { min: 1, max: LIMITS.name }),
      meetings: p.meetings,
      last_seen_local: string(p.last_seen_local, `${path}.last_seen_local`, { max: 16, pattern: LOCAL_TIME }),
    };
  });
}
