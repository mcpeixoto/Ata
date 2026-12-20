import type { Session } from "../accounts";
import type { Env } from "../env";
import { json, readJson } from "../http";
import { LIMITS, parsePeople } from "../schema/cloud-meeting";
import { UserStore } from "../store";

export async function putPeople(request: Request, env: Env, s: Session): Promise<Response> {
  await new UserStore(env.DB, s.userId).putPeople(parsePeople(await readJson(request, LIMITS.peopleBytes)));
  return json({ ok: true });
}
