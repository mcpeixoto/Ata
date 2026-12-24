<div align="center">

<img src="docs/images/banner.png" alt="Ata — record and transcribe any meeting from your Mac's menu bar" width="100%">

<br>

[![CI](https://github.com/mcpeixoto/Ata/actions/workflows/ci.yml/badge.svg)](https://github.com/mcpeixoto/Ata/actions/workflows/ci.yml)
[![Latest release](https://img.shields.io/github/v/release/mcpeixoto/Ata?label=download&color=7c4dff)](https://github.com/mcpeixoto/Ata/releases/latest)
![macOS 14.2+](https://img.shields.io/badge/macOS-14.2%2B-black?logo=apple)
![Apple Silicon](https://img.shields.io/badge/Apple%20Silicon-arm64-black)
![Swift 5.9](https://img.shields.io/badge/Swift-5.9-F05138?logo=swift&logoColor=white)
[![License: Apache 2.0](https://img.shields.io/badge/license-Apache%202.0-blue.svg)](LICENSE)
[![GitHub stars](https://img.shields.io/github/stars/mcpeixoto/Ata?style=flat&color=7c4dff)](https://github.com/mcpeixoto/Ata/stargazers)
[![Downloads](https://img.shields.io/github/downloads/mcpeixoto/Ata/total?color=7c4dff)](https://github.com/mcpeixoto/Ata/releases)
[![Buy me a coffee](https://img.shields.io/badge/buy%20me%20a%20coffee-ffdd00?logo=buymeacoffee&logoColor=black)](https://buymeacoffee.com/mcpeixoto)

### The open-source alternative to Otter, Granola and Fireflies — transcribed on your Mac, with no bot in the call.

**Ata** is a tiny menu bar app that records your meetings — Slack, Zoom, Meet, Teams, FaceTime,
anything in the browser — and turns them into clean Markdown transcripts.
All of it on your Mac: Whisper for the words, Apple Intelligence for the summary.

[**Download**](https://github.com/mcpeixoto/Ata/releases/latest) ·
[Website](https://ata.peixotolabs.com) ·
[How it works](docs/ARCHITECTURE.md) ·
[Discussions](https://github.com/mcpeixoto/Ata/discussions) ·
[Contributing](CONTRIBUTING.md) ·
[Changelog](CHANGELOG.md)

</div>

---

<table>
<tr>
<td width="50%" align="center">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/menu-recording-dark.png">
  <img src="docs/images/menu-recording-light.png" alt="Ata mid-meeting: timer, live levels for you and the others" width="100%">
</picture>
<br><sub><b>Mid-meeting.</b> Live levels for you and for everyone else, so you know both sides are being captured.</sub>
</td>
<td width="50%" align="center">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/library-insights-dark.png">
  <img src="docs/images/library-insights-light.png" alt="Insights in the library window: hours recorded, meetings per week, who talks" width="100%">
</picture>
<br><sub><b>Insights.</b> What you've recorded, and who did the talking.</sub>
</td>
</tr>
</table>

## Why Ata

- **Works with every meeting app.** It records your microphone and your Mac's own audio, so there's
  no bot joining the call and no per-app integration to break.
- **Private by default.** Whisper runs on your Mac's GPU. Your audio is never sent to Ata's servers,
  and it goes to your own iCloud only if you turn on sync. No account needed, and the only stats
  are an anonymous daily count, sent only if you say yes.
- **Nothing to set up.** Everything Ata needs ships inside the app, except a 1.1 GB Whisper model
  it downloads once.
- **Notices the meeting for you.** When Zoom or Slack grabs the mic, Ata asks if it should record —
  or just starts, if you tell it to.
- **Summaries, if you want them.** An overview and the key points, above the transcript.
- **Knows who said what.** Ata learns the voices in your meetings, on your Mac. Name a voice once
  and every transcript uses the name.
- **See your history.** An Insights tab charts hours recorded, who talks how much, and where your
  meetings happen.
- **Change your mind later.** Re-transcribe any meeting with a different model; the old
  transcript is kept next to the new one.
- **Hard to lose a recording.** Survives switching microphones, sleep, crashes and power loss.
- **Plain files.** Every meeting is a folder with a `transcript.md` and the audio. Grep it, sync it,
  feed it to anything.

## How it compares

| | Ata | Otter | Granola | Fireflies |
|---|:---:|:---:|:---:|:---:|
| Open source | ✅ Apache 2.0 | ❌ | ❌ | ❌ |
| Transcribes on your Mac | ✅ | ❌ cloud | ❌ cloud | ❌ cloud |
| Works without an account | ✅ | ❌ | ❌ | ❌ |
| Stores every meeting as plain files on your disk | ✅ | ❌ | ❌ | ❌ |

<sub>Accurate to the best of our knowledge on 2026-11-27 — if something has changed, a PR with a
source is welcome. Otter, Granola and Fireflies are trademarks of their respective owners.</sub>

## Install

1. Download **`Ata-<version>.dmg`** from the [latest release](https://github.com/mcpeixoto/Ata/releases/latest).
2. Drag Ata into Applications and open it.
3. Grant the microphone and system-audio permissions in the welcome window.

Ata asks for two permissions: the **microphone**, and **System Audio Recording Only** — the
sound your Mac plays, never your screen. Allow both once and Ata restarts itself to start using
them.

Releases are signed with a Developer ID and notarized by Apple, so they open without warnings — and
Ata keeps itself up to date from then on.

**Requirements:** macOS 14.2 Sonoma or later, Apple Silicon.

<details>
<summary><b>Build from source instead</b></summary>

```bash
git clone https://github.com/mcpeixoto/Ata.git
cd Ata
./install.sh
```

You need the Xcode Command Line Tools (`xcode-select --install`). The script builds the app,
installs it in `/Applications` and opens it. There's no Xcode project — it's a plain Swift package.

</details>

<p align="center">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/onboarding-dark.png">
  <img src="docs/images/onboarding-light.png" alt="The welcome window: an example meeting with its summary, and a question about it answered" width="720">
</picture>
</p>

## How it transcribes

Whisper Large, on your Mac. Your audio is never sent to Ata's servers. It takes about 11 minutes
per hour of audio on an M4, per track. Right-click a meeting to **transcribe it again**; earlier
transcripts are kept in the meeting's `versions/` folder.

**Summaries** are written by Apple Intelligence, which needs macOS 26 on a Mac that supports it.
Without it you still get every transcript; only the summary is missing, and it is written once
Apple Intelligence is turned on.

## What is free, and Ata Pro

You can record or import 300 minutes a month for free on the Mac, and another 300 on the iPhone.
Both start again on the first of the month. Transcribing a meeting again, reading it and exporting
its text never count.

**Ata Pro** removes the limit. It also lets you ask a question across all your meetings, write your own
summary formats, and export a meeting as PDF or Word. There are two ways to get it:

- **Subscribe on the iPhone**, through Apple. It unlocks the iPhone and, through iCloud, your Mac.
- **Buy a licence for the Mac**, on the web. It unlocks the Mac, not the iPhone.

## What you get

Each meeting lands in `~/Documents/Meetings/<date> <app>/`:

```
2026-10-20 14.02.11 Zoom/
├── transcript.md
├── meeting.mp3      ← the whole meeting in one file, to listen to or share
├── mic.m4a          ← you
├── system.m4a       ← everyone else
├── notes.md         ← your own notes, if you wrote any
├── meeting.json     ← times, app, and every transcription: model, minutes, cost
└── versions/        ← earlier transcripts, if you re-transcribed
```

```markdown
# Zoom — October 20, 2026 at 2:02 PM

Duration: 47 min · Participants: Alex, Others

## Summary

**Overview** — Agreed to ship the beta on the 3rd and move billing to the next sprint.
**Key points**
- Alex will send the beta invite list by Thursday

---

**[00:00] Alex:** Okay, I think everyone's here. Let's start with the launch date.

**[00:06] Others:** We're good for the third if billing slips a sprint.
```

**Audio is kept by default**, compressed to m4a — about a tenth of the raw size — so you can always
re-transcribe or listen back. Ata also mixes both tracks into one `meeting.mp3` (about 21 MB an
hour) that opens anywhere. Turn either off, or have Ata delete audio after 7, 30 or 90 days, in
**Settings → Storage** and **Settings → Advanced**.

## Every meeting in its own window

Click a meeting in the menu to open it:

- **Listen** to the whole meeting, with ±15 s skips and 1×–2× speed, on a waveform of who spoke
  when: the others above, you below. Click any **word** of the transcript to jump to that
  moment; the word being said is highlighted as you listen.
- **Notes**: the AI summary, an overview and the key points, written on your Mac by Apple
  Intelligence on macOS 26. No summary yet? **Write notes** creates one from the
  transcript text. Below it is space for your own notes, saved as `notes.md`.
- **Transcript**, searchable.
- **People**: every voice in this meeting, with a play button and a name field. Name a voice here
  even if Ata has only heard it once, and every transcript uses the name.
- **Share** the audio, the transcript or the notes through AirDrop, Mail, Messages or any app —
  named after the meeting — or drag the MP3 out of the player.
- Copy the transcript or notes, **Save as MP3…**, transcribe again with another model, or delete.

Meetings recorded before Ata 2.4 work the same way: their MP3 is made in the background after
the update, from whatever audio is still kept.

The menu bar icon while recording is yours to choose in **Settings → Advanced**: a record dot,
a waveform, a microphone or Ata's glyph; in the menu bar's colour, red or your accent colour;
with or without the timer; pulsing or still.

## Who said what

<p align="center">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/library-people-dark.png">
  <img src="docs/images/library-people-light.png" alt="People in the library window: voices to name and people already named" width="640">
</picture>
</p>

Turn on voice recognition in **People** and Ata splits the other participants apart —
"Others" becomes Voice 1, Voice 2… — and learns each voice across meetings. Once it has heard
a voice in two meetings it asks who it is: play a few seconds, type a name. From then on that
person is named in every transcript, including the ones already written.

- Runs entirely on your Mac, on the Neural Engine, about 100× faster than real time.
- Voice fingerprints and samples never leave the Mac, except into
  your own iCloud, with your meetings, if you turn on **Keep meetings in iCloud**.
- On by default. Needs macOS 15. Downloads 21 MB of models the first time.

<details>
<summary><b>See every setting</b></summary>
<br>
<p align="center">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/settings-dark.png">
  <img src="docs/images/settings-light.png" alt="Ata's settings window" width="460">
</picture>
</p>
</details>

## Built to not lose your meeting

| When… | Ata… |
|---|---|
| you plug in AirPods mid-call | keeps recording into the same file |
| the microphone stops responding | restarts it on its own |
| your Mac sleeps, or system capture drops | reconnects |
| a track restarts mid-meeting | pads with silence so both tracks stay aligned |
| the app crashes or the battery dies | already has the audio on disk (header rewritten every 3 s) and transcribes it on next launch |
| you quit while recording | closes the files properly and transcribes when you're back |
| transcription fails | keeps the audio and shows **Try again** |
| you're not wearing headphones | takes the others out of your microphone before transcribing, using what your Mac played, so their words never come out as yours |
| two people talk in one Whisper segment | splits the line word by word at the change of speaker |

## Updates

Ata checks this repository's releases once a day and offers the update in the menu. Before anything
is swapped in, the download is verified with `codesign`, Gatekeeper is asked for its verdict, and
the Team ID must match the running app's — a tampered or re-signed download is refused, and your
working copy is put back if the install fails halfway.

## Privacy

Ata talks to the network to download models once (Whisper, and the
voice-recognition models if you turn that on), to ask the GitHub API for the latest release
once a day, and to send one anonymous usage ping a day. Three more things do, only if you use them:

- **A Mac licence.** Its key and your Mac's name go to Ata's licence server, which is asked again
  from time to time whether the licence is still valid.
- **An Ata account.** Your sign-in, your device's name and the text of the meetings you choose go to
  Ata's server, in the EU. Never the audio.
- **iCloud sync.** Your meetings go to your own iCloud Drive.

The ping is the whole of it: a random id made for this purpose alone, the platform, app and OS
version, your language setting, and how many meetings and minutes you recorded since the last
one. It also carries a few counts of what happened in the app and the name of the ad you came
from, if any, all listed in [`docs/privacy.md`](docs/privacy.md). Nothing is sent until you have
answered the question about it in setup.
The server reads your country from the connection and never stores your IP address.
Turn it off in Settings → "Share anonymous usage stats"; that also forgets the id. The server
is in [`metrics/`](metrics/).

> **Always tell people you're recording.** The law differs by country — and it's the decent thing
> to do either way.

## Connect your AI

Claude, Claude Code and Cursor can list, search and read your meetings: the summary, your notes and
the transcript. Open Settings, AI apps on this Mac, and press Connect next to the app. Ata adds itself to
that app's settings and keeps a copy of the old file first. Test the connection says how many
meetings the app can see. If you move Ata, the same page offers to repair the link.

An agent can only read. It cannot change or delete a meeting.
Ata itself sends nothing; what an agent reads, the agent may send to its own AI provider.

Three ready-made prompts come with it: a daily brief, preparing for a meeting with someone or about
something, and open action items from the last days.

From a meeting's Copy menu, "Ask Claude about this meeting" opens Claude with the meeting, and
"Copy for ChatGPT" puts it on the clipboard with a question ready.

To add it by hand to Claude Code, with Ata in Applications:

```
claude mcp add --scope user ata -- "/Applications/Ata.app/Contents/MacOS/Ata" --mcp
```

For other apps, "Set up another app by hand" in the same page shows the configuration.

### From the web or your phone: the Ata account

To ask Claude on claude.ai or in the Claude app on your phone, create an Ata account in Settings,
Connect AI (an emailed 6-digit code, no password). Ata then keeps the text of the meetings you
choose in your account: titles, summaries, notes and transcripts. Your audio and voice fingerprints
are never sent to Ata's servers. Copy the connector link, add it to Claude as a custom connector,
and sign in once. The account is optional; everything above works without it. See the
[privacy policy](docs/privacy.md) for what is kept, where, and for how long.

## Ata for iPhone

The iPhone app is in TestFlight and waiting for App Store review. It records
conversations in person or a call on a speaker, with the screen locked, for hours; starts from the
Action button, Control Center, Siri or a widget; and shows the recording on the lock screen with
Stop and Bookmark buttons. The meeting screen, People and Insights are the Mac's own. Transcription
runs on the iPhone, and meetings sync with the Mac through iCloud Drive.

To build it you need Xcode 26 and [XcodeGen](https://github.com/yonaskolb/XcodeGen):
`./ios/generate.sh`, then open `ios/Ata.xcodeproj`. To run it on your own iPhone, copy
`ios/Local.xcconfig.example` to `ios/Local.xcconfig` and put your team ID in it.

## Roadmap

Ideas with an issue attached are up for grabs — see
[good first issues](https://github.com/mcpeixoto/Ata/issues?q=is%3Aopen+label%3A%22good+first+issue%22).

- [x] Tell remote speakers apart ([#5](https://github.com/mcpeixoto/Ata/issues/5)) — 2.3
- [ ] Global keyboard shortcut to start and stop ([#2](https://github.com/mcpeixoto/Ata/issues/2))
- [ ] Subtitles (`.srt`) and plain text next to each transcript ([#3](https://github.com/mcpeixoto/Ata/issues/3))
- [ ] More languages — Spanish first ([#4](https://github.com/mcpeixoto/Ata/issues/4))
- [ ] A transcript window with search across meetings ([#6](https://github.com/mcpeixoto/Ata/issues/6)) — each meeting has its own window with search since 2.4; search across meetings is still to do

## Contributing

Bug reports, translations and pull requests are all welcome — [CONTRIBUTING.md](CONTRIBUTING.md)
has the five-minute setup, and [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) explains how the
pieces fit. Please read the [code of conduct](CODE_OF_CONDUCT.md) first, and report security issues
[privately](SECURITY.md). Questions and ideas go to
[Discussions](https://github.com/mcpeixoto/Ata/discussions).

<a href="https://github.com/mcpeixoto/Ata/graphs/contributors">
  <img src="https://contrib.rocks/image?repo=mcpeixoto/Ata" alt="Contributors">
</a>

## Credits

Ata stands on [whisper.cpp](https://github.com/ggerganov/whisper.cpp) by Georgi Gerganov and
contributors, OpenAI's [Whisper](https://github.com/openai/whisper) models, and
[FluidAudio](https://github.com/FluidInference/FluidAudio) by FluidInference with its
pyannote and WeSpeaker speaker models, and the [LAME](https://lame.sourceforge.io) MP3 encoder.
Licences are listed in [NOTICE](NOTICE).

## License

[Apache License 2.0](LICENSE) © Miguel Peixoto

Free for personal use, study, research and non-profits. Using Ata or its code in a
business, or selling anything built from it, needs a separate licence: open an issue
on this repository to ask for one.

Versions up to and including 3.4.0 were released under the MIT licence, and those
copies stay under it.

## Star history

If Ata is useful to you, a ⭐ helps other people find it — and **Watch → Custom → Releases**
tells you the moment a new version ships.

<a href="https://star-history.com/#mcpeixoto/Ata&Date">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/svg?repos=mcpeixoto/Ata&type=Date&theme=dark">
    <img src="https://api.star-history.com/svg?repos=mcpeixoto/Ata&type=Date" alt="Star history chart" width="600">
  </picture>
</a>

<p align="center">
If Ata saved you from taking notes, <a href="https://buymeacoffee.com/mcpeixoto">buy me a coffee</a> ☕
</p>
