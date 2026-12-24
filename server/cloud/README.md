# ata-cloud

The optional account behind Ata: a Cloudflare Worker that keeps the text of the meetings
someone chose to sync, so an AI app they connect can read them. Transcripts, summaries and
notes; never audio, never voice prints. Nothing here is needed to record or transcribe.

It runs at https://cloud.ata.peixotolabs.com. `npm run deploy` publishes a change.

## What is stored, and how

- D1, created with EU jurisdiction. `src/store.ts` is the only file with SQL over meetings
  and people, and every query in it is bound to one user.
- Email addresses, sign-in codes and tokens are stored only as hashes. The masked address
  shown in the app (`m***@example.com`) and Apple's refresh token, which is needed to revoke
  access when an account is deleted, are encrypted with `DATA_KEY`.
- Deleting a meeting removes its text at once. The id stays for 30 days so the person's
  other devices learn of it.
- Request logs are off and the code logs nothing.
- Search folds case and accents and matches substrings (`src/fold.ts`), as the Mac app does.
  It is not FTS5, which only matches whole words or their beginnings.

D1 keeps its own 30-day history for restores (Time Travel), so deleted text can exist in
Cloudflare's backups for that long.

## For the app

JSON over HTTPS. Errors are `{"ok": false, "error": "<code>"}`, some with more. Every call
under `/v1` except the three sign-in ones needs `Authorization: Bearer <device token>`. A request with a
field not listed here is refused, at any depth: there is no way to send audio or a voice print.
Lengths count UTF-16 code units (`utf16.count` in Swift). Times are ISO 8601 in UTC.

### Account

`platform` is `mac` or `ios`.

| Call | Body | Answer |
| --- | --- | --- |
| `POST /v1/auth/apple` | `{identity_token, nonce, authorization_code?, device_name, platform}` | `{ok, token, device_id, user}` |
| `POST /v1/auth/email/start` | `{email}` | `{ok}`, whether or not the address has an account |
| `POST /v1/auth/email/verify` | `{email, code, device_name, platform}` | `{ok, token, device_id, user}` |
| `POST /v1/auth/logout` | none | `{ok}`; this device's token stops working |
| `GET /v1/account` | | `{ok, user, usage, devices}` |
| `GET /v1/account/export?cursor=` | | `{ok, account: {user, usage, devices}, people, meetings, next_cursor}`, up to 20 meetings a page, fewer when they are long; `next_cursor` is null on the last |
| `DELETE /v1/account` | none; header `X-Ata-Confirm: delete` | `{ok}`; everything is gone, connected AI apps included |

- `user` is `{id, email_hint, has_apple}`; `email_hint` (`m***@example.com`) can be null.
- `usage` is `{meetings, bytes, max_meetings, max_bytes}`.
- `devices` holds `{id, name, platform, last_used_at, current}`.
- `nonce` is the raw value, 16 to 256 characters. Give Apple its SHA-256 in lowercase hex.
  An identity token works once.
- Codes have six digits, last 10 minutes and allow five tries. Asking for a new one doesn't
  stop the last one: the two newest work. An address gets five codes in 15 minutes, and ten a
  day from each IP address, so someone asking for another person's codes only uses up their
  own day. Signing in starts those counts over. After 30 wrong codes in a week, the address gets
  no new code for 24 hours.
- With no mail sender configured, `email/start` answers 503 `email_unavailable` and counts
  nothing. `GET /health` says `email: true|false`. Mail the relay refused is counted by UTC day
  in `email_failures`, without the address.
- A device token has no expiry, but stops after 180 days without use.
- Signing in with Apple joins an existing email account when Apple says it verified the same
  address.

### Connected AI apps

| Call | Answer |
| --- | --- |
| `GET /v1/connections` | `{ok, connections: [{id, client_id, client_name, created_at, expires_at}]}`, newest first; `expires_at` can be null |
| `DELETE /v1/connections/:id` | `{ok}`, also for one that isn't there; that app can't read anything from then on |

### Meetings

| Call | Answer |
| --- | --- |
| `PUT /v1/meetings/:id` | `{ok, updated_at, received_at, unchanged}` |
| `GET /v1/meetings/:id` | the meeting itself, as below, with no `ok` |
| `DELETE /v1/meetings/:id?updated_at=` | `{ok}`, also for a meeting that was never here |
| `GET /v1/meetings?since=&limit=` | `{ok, meetings: [{id, updated_at, deleted, bytes}], next_since, usage}`, at most 200 |
| `PUT /v1/people` | `{ok}`; the body, `{schema_version: 1, people: [{name, meetings, last_seen_local}]}`, replaces the list and its order is kept |

```json
{
  "schema_version": 1,
  "id": "agent-mid",
  "title": "Budget review",
  "started_at": "2025-06-01T12:00:00Z",
  "started_local": "2025-06-01 13:00",
  "duration_s": 600,
  "app": "Zoom",
  "category": "work",
  "participants": ["Alex", "Rita Almeida"],
  "has_transcript": true,
  "summary": "We agreed the next steps.",
  "notes": "Lembrar de enviar a ata.",
  "moments": [{ "t": "00:10", "line": "Rita Almeida: O orçamento ficou aprovado", "note": "check the budget" }],
  "transcript": [{ "t": "00:10", "speaker": "Rita Almeida", "text": "O orçamento ficou aprovado" }],
  "updated_at": "2026-12-20T10:00:00.000Z"
}
```

- `duration_s`, `app`, `category` (`work` or `personal`) and a moment's `line` and `note` can
  be null or left out. Everything else is required.
- `:id` is the percent-encoded id and must equal the one in the body. Ids are folder names, so
  they are stored in Unicode NFC and come back that way.
- The newest `updated_at` wins. The same one again changes nothing (`unchanged: true`).
- `DELETE` always deletes, even when `updated_at` is older than the stored version; without
  `updated_at` the time is now. Only a version newer than the deletion brings a meeting back.
- `since` is opaque: keep `next_since` and send it next time. Page until `meetings` is empty.
  It follows the server's clock, so a device with the wrong time misses nothing.

| Status | `error` | When |
| --- | --- | --- |
| 400 | `bad_request` | malformed, or a value out of its limits; `field` says which |
| 400 | `unknown_field` | a field not listed here; `field` is its path, `transcript[0].audio` |
| 400 | `unsupported_schema` | `schema_version` is not 1 |
| 400 | `id_mismatch` | the id in the address is not the one in the body |
| 400 | `confirm_required` | deleting the account without the header |
| 401 | `unauthorized` | no device token, or one that no longer works |
| 401 | `invalid_token` | Apple's token is not valid, not for Ata, or already used |
| 401 | `invalid_code`, `code_expired` | the emailed code |
| 404 | `not_found` | no such meeting or address |
| 409 | `stale` | a newer version is here; `updated_at` is its time |
| 409 | `deleted` | it was deleted at `updated_at`, which is not older than this version |
| 413 | `payload_too_large` | the body, or its searchable copy, is too big |
| 413 | `quota_exceeded` | the account is full |
| 503 | `apple_unavailable` | Sign in with Apple is not set up on this server; use the emailed code |
| 503 | `email_unavailable` | this server can't send mail; nothing was counted |
| 429 | `rate_limited` | 5 sign-in calls a minute per IP address, 120 calls a minute per account, or too many codes asked for |
| 429 | `too_many_attempts` | from `verify`: five wrong tries of the live codes, ask for a new one; from `start`: 30 wrong codes this week, no new code for 24 hours |
| 500 | `internal_error` | ours; try again |

## For AI apps

`https://<DOMAIN>/mcp` is a remote MCP server, read-only, with OAuth 2.1 (PKCE, dynamic client
registration and client ID metadata documents). Connecting opens `/authorize`: the person
signs in with Apple or an emailed code, sees what the app will be able to read, and allows it
or not. An access token lasts an hour; a connection ends after 90 days without use.

The four tools and three prompts are those of the Mac's local server
(`Sources/Ata/AgentServer.swift`), ported so that both give the same answers.
`Tests/Fixtures/agent-contract.json` holds them to it: the Swift tests and these run the same
calls and expect the same text, and the Swift side decides (`AgentContractTests.swift` says how
to write its answers into the file). One known
difference: the Mac searches its whole `transcript.md`, so a search there can also match that
file's own words, such as "Participants" or the month in its date. This one searches titles,
names, notes, summaries and what was said.

`src/oauth.ts` sets the two OAuth roles up, `src/routes/web.ts` and `src/pages.ts` are the
browser side, and `src/mcp/` is the server. The wording of the pages is a draft until the
owner approves it.

Calls to `/mcp` are limited to 120 a minute per person. `/oauth/*` is not limited by IP, as an
AI company's servers call it for everyone who uses them.

## Limits

A meeting: 1,500,000 bytes of JSON, 300 characters of title, 100 participants of 120, 60,000
of summary, 200,000 of notes, 500 moments, and 20,000 transcript lines of 20,000 each, up to
1,000,000 bytes together. An account: 5,000 meetings, 150 MB counting the searchable copy, and
1,000 people. They are all in `src/schema/cloud-meeting.ts`.

## Sign in with Apple

Off while `APPLE_SERVICES_ID` is empty in `wrangler.toml`: the sign-in page offers only the
emailed code and `POST /v1/auth/apple` answers `apple_unavailable`. To turn it on, fill in the
Apple ids there. Without the `APPLE_PRIVATE_KEY` secret sign-in still works, but deleting an
account can't revoke Ata's access at Apple.

## Development

```bash
npm ci && npm test
cp .dev.vars.example .dev.vars      # then fill it in
npx wrangler d1 migrations apply ata-cloud-test --local --env test
npx wrangler dev --env test
```

## Setting the domain

The address is not decided, and `wrangler.toml` says `<DOMAIN>` in its three places. Set
them together:

```bash
sed -i '' 's/<DOMAIN>/cloud.example.com/g' wrangler.toml
```

`npm run deploy` refuses to run while any `<PLACEHOLDER>` is left. AI apps store the address
when they connect, so changing it later means everyone connects again.
