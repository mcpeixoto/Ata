import type { Session } from "../accounts";
import type { Env } from "../env";
import { fail, json, readJson } from "../http";
import { LIMITS, parsePeople } from "../schema/cloud-meeting";
import { UserStore } from "../store";

export async function putPeople(request: Request, env: Env, s: Session): Promise<Response> {
  const saved = await new UserStore(env.DB, s.userId).putPeople(parsePeople(await readJson(request, LIMITS.peopleBytes)));
  return saved ? json({ ok: true }) : fail("unauthorized", 401);
}
