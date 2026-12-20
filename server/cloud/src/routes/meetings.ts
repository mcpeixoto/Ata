import { usageBody, type Session } from "../accounts";
import { readCursor, writeCursor } from "../cursor";
import type { Deps, Env } from "../env";
import { fail, HttpError, json, readJson } from "../http";
import { LIMITS, meetingId, parseMeeting } from "../schema/cloud-meeting";
import { bad, isoTime } from "../schema/strict";
import { UserStore } from "../store";

const MAX_PAGE = 200;
const iso = (t: number) => new Date(t).toISOString();

function idFrom(segment: string): string {
  try {
    return meetingId(decodeURIComponent(segment));
  } catch {
    throw bad("id");
  }
}

export async function putMeeting(request: Request, segment: string, env: Env, deps: Deps, s: Session): Promise<Response> {
  const id = idFrom(segment);
  const meeting = parseMeeting(await readJson(request, LIMITS.bodyBytes));
  if (meeting.id !== id) throw new HttpError("id_mismatch", 400);
  const result = await new UserStore(env.DB, s.userId).putMeeting(meeting, deps.now());
  switch (result.kind) {
    case "saved":
    case "unchanged":
      return json({
        ok: true, updated_at: iso(result.updatedAt), received_at: iso(result.receivedAt), unchanged: result.kind === "unchanged",
      });
    case "stale":
    case "deleted":
      return fail(result.kind, 409, { updated_at: iso(result.updatedAt) });
    case "quota":
      return fail("quota_exceeded", 413);
    case "too_large":
      return fail("payload_too_large", 413);
    case "no_user":
      return fail("unauthorized", 401);
  }
}

export async function deleteMeeting(url: URL, segment: string, env: Env, deps: Deps, s: Session): Promise<Response> {
  const at = url.searchParams.get("updated_at");
  const deletedAt = at === null ? deps.now() : Date.parse(isoTime(at, "updated_at"));
  await new UserStore(env.DB, s.userId).deleteMeeting(idFrom(segment), deletedAt, deps.now());
  return json({ ok: true });
}

export async function getMeeting(segment: string, env: Env, s: Session): Promise<Response> {
  const meeting = await new UserStore(env.DB, s.userId).getMeeting(idFrom(segment));
  return meeting ? json(meeting) : fail("not_found", 404);
}

export async function listChanges(url: URL, env: Env, s: Session): Promise<Response> {
  const since = readCursor(url.searchParams.get("since"), "since");
  const limit = url.searchParams.get("limit") ?? String(MAX_PAGE);
  if (!/^[1-9]\d{0,5}$/.test(limit)) throw bad("limit");
  const changes = await new UserStore(env.DB, s.userId).changes(since, Math.min(Number(limit), MAX_PAGE));
  const last = changes.at(-1);
  return json({
    ok: true,
    meetings: changes.map((c) => ({ id: c.id, updated_at: iso(c.updated_at), deleted: c.deleted, bytes: c.bytes })),
    // With nothing new, the same cursor again, so it can always be kept as it comes.
    next_since: last ? writeCursor({ receivedAt: last.received_at, id: last.id }) : since && writeCursor(since),
    usage: await usageBody(env, s.userId),
  });
}
