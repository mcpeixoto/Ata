import { appleRefreshToken, deleteUser, devicesBody, usageBody, userBody, type Session } from "../accounts";
import { revoke } from "../auth/apple";
import { readCursor, writeCursor } from "../cursor";
import type { Deps, Env } from "../env";
import { HttpError, json } from "../http";
import { revokeAllGrants } from "../oauth";
import { UserStore } from "../store";

const EXPORT_MEETINGS = 20;
const EXPORT_BYTES = 8_000_000;

const accountBody = async (env: Env, s: Session) => {
  const [user, usage, devices] = await Promise.all([userBody(env, s.userId), usageBody(env, s.userId), devicesBody(env, s)]);
  return { user, usage, devices };
};

export const account = async (env: Env, s: Session) => json({ ok: true, ...(await accountBody(env, s)) });

export async function exportAccount(url: URL, env: Env, s: Session): Promise<Response> {
  const store = new UserStore(env.DB, s.userId);
  const { meetings, next } = await store.exportPage(readCursor(url.searchParams.get("cursor"), "cursor"), EXPORT_MEETINGS, EXPORT_BYTES);
  return json({
    ok: true, account: await accountBody(env, s), people: await store.people(), meetings, next_cursor: next && writeCursor(next),
  });
}

export async function deleteAccount(request: Request, env: Env, deps: Deps, s: Session): Promise<Response> {
  if (request.headers.get("X-Ata-Confirm") !== "delete") throw new HttpError("confirm_required", 400);
  // The AI apps lose access first. If this fails nothing is deleted yet, and the person can try again.
  await revokeAllGrants(env, s.userId);
  const apple = await appleRefreshToken(env, s.userId);
  // Apple being down must not keep someone's meetings here.
  if (apple) await revoke(env, deps, apple.clientId, apple.token).catch(() => {});
  await deleteUser(env, s.userId);
  return json({ ok: true });
}
