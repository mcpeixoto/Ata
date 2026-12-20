# ata-cloud

The optional account behind Ata: a Cloudflare Worker that keeps the text of the meetings
someone chose to sync, so an AI app they connect can read them. Transcripts, summaries and
notes; never audio, never voice prints. Nothing here is needed to record or transcribe.

Not deployed yet. There is no user-facing address.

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

## Limits

A meeting: 1,500,000 bytes of JSON. An account: 5,000 meetings and 150 MB, counting the
searchable copy. The rest are in `src/schema/cloud-meeting.ts`.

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
