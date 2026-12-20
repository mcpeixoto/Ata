// The only file with SQL over meetings, meeting_text, meeting_search and people. A
// UserStore can only be made for one user, and every query in it is bound to that user
// as ?1, so no caller can ask for anyone else's meetings.

import { fold } from "./fold";
import { QUOTA, type CloudMeeting, type CloudPerson } from "./schema/cloud-meeting";

/** How long a deleted meeting's empty row stays, for the person's other devices to see it. */
export const TOMBSTONE_TTL = 30 * 86_400_000;
/** D1 refuses a string over 2,000,000 bytes. */
const MAX_FOLDED_BYTES = 1_900_000;

export interface Cursor {
  receivedAt: number;
  id: string;
}

export interface MeetingChange {
  id: string;
  updated_at: number;
  received_at: number;
  deleted: boolean;
  bytes: number;
}

export interface MeetingLine {
  id: string;
  title: string;
  started_local: string;
  duration_s: number | null;
  participants: string[];
  has_transcript: number;
  has_summary: number;
}

export type PutResult =
  | { kind: "saved" | "unchanged"; updatedAt: number; receivedAt: number }
  /** A newer version, or a later deletion, is already here. */
  | { kind: "stale" | "deleted"; updatedAt: number }
  | { kind: "quota" | "too_large" | "no_user" };

const utf8 = new TextEncoder();
const byteLength = (s: string) => utf8.encode(s).byteLength;

/** Everything a search looks through: the title, the names, the notes, the summary and each line. */
export function foldedText(m: CloudMeeting): string {
  return fold([
    m.title,
    m.participants.join("\n"),
    m.notes,
    m.summary,
    m.transcript.map((r) => `[${r.t}] ${r.speaker}: ${r.text}`).join("\n"),
  ].join("\n"));
}

// Two writes in the same millisecond, or a clock that steps back, must still move the
// cursor forward, or a device could page past a change without seeing it.
const nextReceivedAt = (now: string) =>
  `MAX(${now}, (SELECT COALESCE(MAX(received_at), 0) + 1 FROM meetings WHERE user_id = ?1))`;

export class UserStore {
  constructor(private readonly db: D1Database, private readonly userId: string) {}

  /** Saves `m` if it is newer than what is here. Text, search copy and counters move together. */
  async putMeeting(m: CloudMeeting, now: number): Promise<PutResult> {
    const updatedAt = Date.parse(m.updated_at);
    const participants = JSON.stringify(m.participants);
    const moments = JSON.stringify(m.moments);
    const transcript = JSON.stringify(m.transcript);
    const folded = foldedText(m);
    const foldedBytes = byteLength(folded);
    if (foldedBytes > MAX_FOLDED_BYTES) return { kind: "too_large" };
    const bytes = foldedBytes + [m.title, participants, m.summary, m.notes, moments, transcript]
      .reduce((n, s) => n + byteLength(s), 0);

    // Two devices can write the same meeting at once. The batch only applies if the row is
    // still the one read here; otherwise read again and decide again.
    for (let attempt = 0; attempt < 4; attempt++) {
      const row = await this.db.prepare(
        `SELECT u.bytes_used, u.meeting_count, m.updated_at, m.received_at, m.write_id, m.bytes, m.deleted_at
         FROM users u LEFT JOIN meetings m ON m.user_id = ?1 AND m.id = ?2 WHERE u.id = ?1`,
      ).bind(this.userId, m.id).first<{
        bytes_used: number; meeting_count: number; updated_at: number | null; received_at: number | null;
        write_id: string | null; bytes: number | null; deleted_at: number | null;
      }>();
      if (!row) return { kind: "no_user" };
      if (row.deleted_at !== null) {
        if (updatedAt <= row.deleted_at) return { kind: "deleted", updatedAt: row.deleted_at };
      } else if (row.updated_at !== null) {
        if (updatedAt < row.updated_at) return { kind: "stale", updatedAt: row.updated_at };
        if (updatedAt === row.updated_at) return { kind: "unchanged", updatedAt, receivedAt: row.received_at! };
      }

      const moreBytes = bytes - (row.bytes ?? 0);
      const moreMeetings = row.write_id === null || row.deleted_at !== null ? 1 : 0;
      // Someone over the limit can still make a meeting smaller.
      if (moreMeetings > 0 && row.meeting_count + moreMeetings > QUOTA.meetings) return { kind: "quota" };
      if (moreBytes > 0 && row.bytes_used + moreBytes > QUOTA.bytes) return { kind: "quota" };

      const writeId = crypto.randomUUID();
      const ours = "EXISTS (SELECT 1 FROM meetings WHERE user_id = ?1 AND id = ?2 AND write_id = ?3)";
      const [saved] = await this.db.batch<{ received_at: number }>([
        this.db.prepare(
          `INSERT INTO meetings (user_id, id, write_id, schema_version, title, started_at, started_local, duration_s,
                                 app, category, participants, has_transcript, has_summary, updated_at, received_at, bytes, deleted_at)
           SELECT ?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ${nextReceivedAt("?15")}, ?16, NULL
           WHERE (SELECT write_id FROM meetings WHERE user_id = ?1 AND id = ?2) IS ?17
             AND EXISTS (SELECT 1 FROM users WHERE id = ?1
                         AND (?18 <= 0 OR bytes_used + ?18 <= ?19) AND (?20 <= 0 OR meeting_count + ?20 <= ?21))
           ON CONFLICT (user_id, id) DO UPDATE SET
             write_id = excluded.write_id, schema_version = excluded.schema_version, title = excluded.title,
             started_at = excluded.started_at, started_local = excluded.started_local, duration_s = excluded.duration_s,
             app = excluded.app, category = excluded.category, participants = excluded.participants,
             has_transcript = excluded.has_transcript, has_summary = excluded.has_summary,
             updated_at = excluded.updated_at, received_at = excluded.received_at, bytes = excluded.bytes, deleted_at = NULL
           RETURNING received_at`,
        ).bind(
          this.userId, m.id, writeId, m.schema_version, m.title, Date.parse(m.started_at), m.started_local, m.duration_s,
          m.app, m.category, participants, m.has_transcript ? 1 : 0, m.summary.trim() ? 1 : 0, updatedAt, now, bytes,
          row.write_id, moreBytes, QUOTA.bytes, moreMeetings, QUOTA.meetings,
        ),
        this.db.prepare(
          `UPDATE users SET bytes_used = bytes_used + ?4, meeting_count = meeting_count + ?5 WHERE id = ?1 AND ${ours}`,
        ).bind(this.userId, m.id, writeId, moreBytes, moreMeetings),
        this.db.prepare(
          `INSERT INTO meeting_text (user_id, id, summary, notes, moments, transcript)
           SELECT ?1, ?2, ?4, ?5, ?6, ?7 WHERE ${ours}
           ON CONFLICT (user_id, id) DO UPDATE SET summary = excluded.summary, notes = excluded.notes,
             moments = excluded.moments, transcript = excluded.transcript`,
        ).bind(this.userId, m.id, writeId, m.summary, m.notes, moments, transcript),
        this.db.prepare(
          `INSERT INTO meeting_search (user_id, id, folded) SELECT ?1, ?2, ?4 WHERE ${ours}
           ON CONFLICT (user_id, id) DO UPDATE SET folded = excluded.folded`,
        ).bind(this.userId, m.id, writeId, folded),
      ]);
      if (saved.results.length === 1) return { kind: "saved", updatedAt, receivedAt: saved.results[0].received_at };
    }
    throw new Error("the meeting kept changing");
  }

  /**
   * Deletes the text at once and leaves an empty row with the id. A deletion always wins
   * over what is stored, even from a device whose clock is behind: it must never be the
   * reason someone's meeting stays here.
   */
  async deleteMeeting(id: string, deletedAt: number, now: number): Promise<void> {
    await this.db.batch([
      this.db.prepare(
        `UPDATE users SET bytes_used = bytes_used - (SELECT bytes FROM meetings WHERE user_id = ?1 AND id = ?2 AND deleted_at IS NULL),
           meeting_count = meeting_count - 1, purge_after = COALESCE(purge_after, ?3)
         WHERE id = ?1 AND EXISTS (SELECT 1 FROM meetings WHERE user_id = ?1 AND id = ?2 AND deleted_at IS NULL)`,
      ).bind(this.userId, id, now + TOMBSTONE_TTL),
      this.db.prepare(
        `UPDATE meetings SET deleted_at = MAX(?3, updated_at), updated_at = MAX(?3, updated_at),
           received_at = ${nextReceivedAt("?4")}, write_id = ?5, title = '', participants = '[]', bytes = 0,
           started_at = 0, started_local = '', duration_s = NULL, app = NULL, category = NULL,
           has_transcript = 0, has_summary = 0
         WHERE user_id = ?1 AND id = ?2 AND deleted_at IS NULL`,
      ).bind(this.userId, id, deletedAt, now, crypto.randomUUID()),
      // Already deleted: only a later time matters, for what may bring the meeting back.
      this.db.prepare(
        "UPDATE meetings SET deleted_at = ?3, updated_at = ?3, write_id = ?4 WHERE user_id = ?1 AND id = ?2 AND deleted_at < ?3",
      ).bind(this.userId, id, deletedAt, crypto.randomUUID()),
      this.db.prepare("DELETE FROM meeting_text WHERE user_id = ?1 AND id = ?2").bind(this.userId, id),
      this.db.prepare("DELETE FROM meeting_search WHERE user_id = ?1 AND id = ?2").bind(this.userId, id),
    ]);
  }

  /** What changed after `since`, deletions included, oldest change first. No text. */
  async changes(since: Cursor | null, limit: number): Promise<MeetingChange[]> {
    const { results } = await this.db.prepare(
      `SELECT id, updated_at, received_at, deleted_at IS NOT NULL AS deleted, bytes FROM meetings
       WHERE user_id = ?1 AND (received_at, id) > (?2, ?3) ORDER BY received_at, id LIMIT ?4`,
    ).bind(this.userId, since?.receivedAt ?? -1, since?.id ?? "", limit).all<Omit<MeetingChange, "deleted"> & { deleted: number }>();
    return results.map((r) => ({ ...r, deleted: r.deleted === 1 }));
  }

  async getMeeting(id: string): Promise<CloudMeeting | null> {
    const row = await this.db.prepare(
      `SELECT ${COLUMNS} FROM meetings m JOIN meeting_text t ON t.user_id = ?1 AND t.id = m.id
       WHERE m.user_id = ?1 AND m.id = ?2 AND m.deleted_at IS NULL`,
    ).bind(this.userId, id).first<Row>();
    return row && meetingOf(row);
  }

  /** Meetings for a list, newest first, without their text. `words` are folded, and all must be there. */
  async findMeetings(q: { words?: string[]; from?: number; until?: number; before?: number; limit: number }): Promise<MeetingLine[]> {
    const binds: (string | number)[] = [this.userId];
    const where: string[] = [];
    const add = (condition: (n: string) => string, value: string | number) => where.push(condition(`?${binds.push(value)}`));
    if (q.from !== undefined) add((n) => `m.started_at >= ${n}`, q.from);
    if (q.until !== undefined) add((n) => `m.started_at <= ${n}`, q.until);
    if (q.before !== undefined) add((n) => `m.started_at < ${n}`, q.before);
    // D1 takes 100 values a query. Nobody means more than 32 different words.
    for (const w of [...new Set(q.words)].slice(0, 32)) add((n) => `instr(s.folded, ${n}) > 0`, w);
    const { results } = await this.db.prepare(
      `SELECT m.id, m.title, m.started_local, m.duration_s, m.participants, m.has_transcript, m.has_summary
       FROM meetings m ${q.words?.length ? "JOIN meeting_search s ON s.user_id = ?1 AND s.id = m.id" : ""}
       WHERE m.user_id = ?1 AND m.deleted_at IS NULL ${where.map((w) => `AND ${w}`).join(" ")}
       ORDER BY m.started_at DESC, m.id LIMIT ?${binds.push(q.limit)}`,
    ).bind(...binds).all<Omit<MeetingLine, "participants"> & { participants: string }>();
    return results.map((r) => ({ ...r, participants: JSON.parse(r.participants) }));
  }

  /**
   * Whole meetings for the export, at most `limit` and about `maxBytes` a page (always at
   * least one). A meeting edited while someone pages comes again at the end; none is missed.
   */
  async exportPage(since: Cursor | null, limit: number, maxBytes: number): Promise<{ meetings: CloudMeeting[]; next: Cursor | null }> {
    const { results } = await this.db.prepare(
      `SELECT id, received_at, bytes FROM meetings
       WHERE user_id = ?1 AND (received_at, id) > (?2, ?3) AND deleted_at IS NULL ORDER BY received_at, id LIMIT ?4`,
    ).bind(this.userId, since?.receivedAt ?? -1, since?.id ?? "", limit + 1).all<{ id: string; received_at: number; bytes: number }>();
    const page: typeof results = [];
    let size = 0;
    for (const r of results.slice(0, limit)) {
      size += r.bytes;
      if (page.length > 0 && size > maxBytes) break;
      page.push(r);
    }
    if (page.length === 0) return { meetings: [], next: null };
    const rows = await this.db.prepare(
      `SELECT ${COLUMNS} FROM meetings m JOIN meeting_text t ON t.user_id = ?1 AND t.id = m.id
       WHERE m.user_id = ?1 AND m.deleted_at IS NULL AND m.id IN (${page.map((_, i) => `?${i + 2}`).join(", ")})
       ORDER BY m.received_at, m.id`,
    ).bind(this.userId, ...page.map((r) => r.id)).all<Row>();
    const last = page[page.length - 1];
    return {
      meetings: rows.results.map(meetingOf),
      next: page.length < results.length ? { receivedAt: last.received_at, id: last.id } : null,
    };
  }

  /** Replaces the list. Its order is the order it is read back in. False when the account is gone. */
  async putPeople(people: CloudPerson[]): Promise<boolean> {
    // The account can be deleted after the request was authenticated: the last statement
    // looks in the same transaction, and the insert adds nothing without it.
    const results = await this.db.batch([
      this.db.prepare("DELETE FROM people WHERE user_id = ?1").bind(this.userId),
      this.db.prepare(
        `INSERT INTO people (user_id, position, name, meetings, last_seen_local)
         SELECT ?1, key, json_extract(value, '$.name'), json_extract(value, '$.meetings'), json_extract(value, '$.last_seen_local')
         FROM json_each(?2) WHERE EXISTS (SELECT 1 FROM users WHERE id = ?1)`,
      ).bind(this.userId, JSON.stringify(people)),
      this.db.prepare("SELECT 1 FROM users WHERE id = ?1").bind(this.userId),
    ]);
    return results[2].results.length === 1;
  }

  async people(): Promise<CloudPerson[]> {
    const { results } = await this.db.prepare(
      "SELECT name, meetings, last_seen_local FROM people WHERE user_id = ?1 ORDER BY position",
    ).bind(this.userId).all<CloudPerson>();
    return results;
  }

  /** Drops the empty rows of meetings deleted more than TOMBSTONE_TTL ago. */
  async purgeTombstones(now: number): Promise<void> {
    await this.db.batch([
      this.db.prepare("DELETE FROM meetings WHERE user_id = ?1 AND deleted_at IS NOT NULL AND received_at <= ?2")
        .bind(this.userId, now - TOMBSTONE_TTL),
      this.db.prepare(
        `UPDATE users SET purge_after =
           (SELECT MIN(received_at) + ?2 FROM meetings WHERE user_id = ?1 AND deleted_at IS NOT NULL) WHERE id = ?1`,
      ).bind(this.userId, TOMBSTONE_TTL),
    ]);
  }

  /** For the account deletion's batch: everything this file owns. */
  deleteEverything(): D1PreparedStatement[] {
    return [
      "DELETE FROM meeting_search WHERE user_id = ?1",
      "DELETE FROM meeting_text WHERE user_id = ?1",
      "DELETE FROM meetings WHERE user_id = ?1",
      "DELETE FROM people WHERE user_id = ?1",
    ].map((sql) => this.db.prepare(sql).bind(this.userId));
  }
}

const COLUMNS = `m.id, m.schema_version, m.title, m.started_at, m.started_local, m.duration_s, m.app, m.category,
  m.participants, m.has_transcript, m.updated_at, t.summary, t.notes, t.moments, t.transcript`;

interface Row {
  id: string;
  schema_version: 1;
  title: string;
  started_at: number;
  started_local: string;
  duration_s: number | null;
  app: string | null;
  category: CloudMeeting["category"];
  participants: string;
  has_transcript: number;
  updated_at: number;
  summary: string;
  notes: string;
  moments: string;
  transcript: string;
}

const meetingOf = (r: Row): CloudMeeting => ({
  schema_version: r.schema_version,
  id: r.id,
  title: r.title,
  // Whole seconds lose their fraction: Swift's ISO8601DateFormatter refuses one by default.
  started_at: new Date(r.started_at).toISOString().replace(".000Z", "Z"),
  started_local: r.started_local,
  duration_s: r.duration_s,
  app: r.app,
  category: r.category,
  participants: JSON.parse(r.participants),
  has_transcript: r.has_transcript === 1,
  summary: r.summary,
  notes: r.notes,
  moments: JSON.parse(r.moments),
  transcript: JSON.parse(r.transcript),
  updated_at: new Date(r.updated_at).toISOString(),
});
