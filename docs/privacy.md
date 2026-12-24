---
title: Ata — Privacy Policy
permalink: /privacy/
---

# Privacy Policy

_Last updated: 24 December 2026_

Ata records meetings and turns them into transcripts. It is built so that
your recordings belong to you and nobody else, including us.

## What we collect

One anonymous count a day, so we know how many people use Ata and on which
versions. Each device sends:

- a random id created only for this, not linked to you, your Apple Account or
  your meetings;
- whether it is the Mac or the iPhone app, the app version and build, and the
  system version;
- your language setting;
- how many meetings were recorded on it since the last count, and how many
  minutes they add up to;
- counts of what happened in the app since the last count: the furthest
  onboarding step reached, how often the Pro screen was shown and what opened
  it, a trial, a purchase, hitting the free limit, and the same kind of count
  when a locked feature was tapped, and whether setup finished. On the Mac
  also: what its ten-second sound test heard (both sides, one, or none), the
  restart that allowing Mac audio takes, a failed model download, which kind of
  AI app you connected (Claude, Cursor or another) and how many times it asked,
  never what it asked. These are numbers. They do not include a recording, a
  transcript, a title or a name;
- whether an Ata account was created, and which kind of AI app was connected
  to your Ata account;
- on iPhone, the Apple Search Ads campaign id for this install, or the word
  "organic" when the install did not come from one of those ads. The id names
  the campaign, not you. Ata asks Apple once, after setup, and only if this
  count is turned on;
- on the Mac, the short name of one of our ads, only when you open Ata from the
  link on the page that ad led to. It names the ad, not you.

Nothing is sent until you have answered this question in setup. What Ata
counted on your device before then is deleted if you say no.

Our server reads the country from the connection and keeps that, not your IP
address. Turn it off in Settings with "Share anonymous usage stats"; the app
then sends nothing more and forgets the id, the campaign and the counts.

In the App Store privacy label this is Usage Data, not linked to you and not
used to track you. The privacy manifest lists it as product interaction (the
funnel counts) and other usage data (the rest of the daily count, including
the campaign id), both for analytics, with linked and tracking set to false.

That is all. Ata has no crash reporting service. The Ata account and the Mac
licence below are optional, and without them nothing else reaches us. The app
does not show ads; the campaign id above only says which Search Ads campaign
an install came from, when it came from one. Without an Ata account, we never receive your audio,
your transcripts, your notes, meeting titles or the names of the people in
them.

## Where your meetings live

- **On your device.** Recordings, transcripts, notes, summaries and the voice
  fingerprints Ata uses to recognise who is speaking are stored on your iPhone
  or Mac.
- **In your own iCloud, if you turn on iCloud sync.** Ata then keeps the same
  files in your iCloud Drive so your devices can share them. They are stored by
  Apple under your Apple Account; we cannot read them.

You can delete any meeting from the app. On iPhone, deleting the app removes
what it stored on the device. On the Mac, deleting the app leaves
the meetings in `~/Documents/Meetings` (and in iCloud Drive if sync is on)
until you delete that folder.

## Agents

Agent access is off by default. When you turn it on, an agent app on the same
Mac can read your meetings through Ata. Ata opens no network port and sends
no meeting anywhere. The agent app may send what it reads to its own AI provider, under
that provider's policy. You can turn it off in Settings at any time.

## Ata account (optional)

You only need an Ata account to ask an AI on the web or on your phone, such as
Claude, about your meetings. Without one, Ata works as before and none of this
applies.

**What we keep.** With an account and sync turned on, Ata sends the text of your
meetings to our server: the title, date, length, app, category, participants'
names, summary, your notes, bookmarks and the transcript with speaker names. You
choose which meetings: all of them, only some categories, or only the ones you
pick. Your audio and the voice fingerprints are never sent to Ata's servers.

**Your email.** We use it to send you a 6-digit sign-in code. We store a one-way
hash of it and an encrypted short hint (like m***@gmail.com), not the address
itself. The code is sent through our email provider, SMTP2GO.

**Your device.** When you sign in, Ata sends the name of your device and whether
it is a Mac or an iPhone. On a Mac that is the computer name from System
Settings, which often includes your own, like "Ana's MacBook Air". An iPhone
normally says only "iPhone". We keep the name with that sign-in, to tell your
devices apart, until you sign out on that device, it goes 180 days without use,
or you delete the account.

**Where.** On Cloudflare, in a database kept in the European Union. The sign-in
tokens of your connected AI apps are stored only as hashes.

**Who reads it.** Only you, and the AI apps you connect and approve. An AI app
reads your meetings when you ask it to and may send what it reads to its
provider, under that provider's policy. You can see and disconnect your AI apps
in Ata at any time. We do not read your meetings, sell them or use them to train
any model.

**How long.** Until you delete them. Deleting a meeting removes its text from our
server at once; its id stays for 30 days so your other devices know it was
deleted. A device that has not been used for 180 days is signed out. Cloudflare
keeps backups of the database for up to 30 days, then they are gone.

**Deleting your account.** In Ata, choose Delete account. Your account, every
meeting text and every connected AI app are removed from our server at once, and
the backups age out within 30 days. The meetings on your devices are not
touched. To get a copy of what we hold, write to ata@peixotolabs.com.

## What leaves your device

- **Transcription and summaries run on your device** with Apple's speech
  recognition, Apple Intelligence or a local Whisper model.
- **Model downloads.** The first time it needs them, Ata downloads speech and
  speaker models from Hugging Face. Nothing about you is sent with the request.
- **Updates on the Mac.** The Mac app checks GitHub for new releases.
- **Licence check on the Mac.** If you turn on a licence, Ata sends its key and the
  name of your Mac (the computer name from System Settings) to our licence server.
  We keep the name with the key until you deactivate the licence on that Mac.
  Afterwards Ata sends the key and the id it was given, to check that the licence
  is still valid. If you ask for your key by email, Ata sends the address you type;
  we store the buyer's address only as a one-way hash. The payment is handled by
  Stripe; we never see your card details.
- **Your Ata account,** if you create one: your sign-in and your device's name, and
  the meeting text once you turn on sync, as described above.
- **The daily count** described above, unless you turn it off.

## Purchases

The optional Ata Pro subscription on iPhone is sold and managed by Apple. We
receive no payment details; Apple only tells the app whether a subscription is
active. A licence for the Mac is sold on the web and paid through Stripe.

## Recording other people

The law on recording conversations differs between countries. Ask the people
you record for their consent first.

## Children

Ata is not directed at children.

## Contact

Questions about this policy: ata@peixotolabs.com. The controller is Peixoto Labs.

If this policy changes, the new version will be published here with a new
date.
