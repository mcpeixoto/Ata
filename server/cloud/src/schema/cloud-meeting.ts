// What the apps send for one meeting, already resolved: names instead of speaker labels,
// times already formatted. There is no field for audio or a voice print, and there must not be.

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
