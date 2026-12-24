# Changelog

## Next

- **The menu bar icon no longer hides behind the notch.** On a full menu bar, macOS put Ata's icon at the far left and hid it there. It now starts next to the clock. Drag it with ⌘ to put it anywhere else, and it stays there.
- **Meetings have names.** Click a meeting's title, or choose Rename in its menu, instead of living with a list of "Zoom, Zoom, Slack". With Apple Intelligence on, a new meeting gets a short name from its summary. A calendar meeting keeps its calendar title, and a name you type is never replaced.
- **The app a meeting was in** shows under its name, and searching for it still finds the meeting.
- **Tidier Mac windows.** Every search field looks the same and can be cleared, the buttons at the top of a meeting share one colour, and AI apps on this Mac says what agents can do instead of hiding it behind ⓘ.
- **Send a recap.** A meeting's summary has a Send recap button: edit the text, then share it by email or message.
- **A recording you start yourself is yours to stop.** Another app using the microphone and letting it go no longer ends it. When Ata does stop a recording by itself, because the call ended, it tells you.
- **Problems during a recording reach you.** A full disk, a silent microphone or lost Mac audio now send a notification, once each, instead of waiting in the menu.
- **A transcript with no words never costs you the audio**, even with "Keep the audio" off.
- **A full disk at Stop** no longer leaves the meeting unsaved until you reopen Ata. It tells you and keeps trying.
- **Updates:** quitting Ata soon after an update no longer brings the old version back.
- **Mac licence:** checked while Ata runs, not only when it opens, so a Mac that starts without internet doesn't lose Pro. Deactivating asks first.
- **iPhone: deleting a meeting frees its audio.** Without iCloud it stayed hidden on the phone. Copies left by earlier versions go 30 days after you deleted them.
- **iPhone: clearer about what you buy.** Setup's offer shows the period, how it renews and how to cancel. Ata Pro lists only what your iPhone can run, and the trial promises a reminder only when it can send one.
- **iPhone: says before you record** if the phone can't write transcripts, or if Apple's speech recognition doesn't know its language.
- **Your AI reads long meetings to the end**, and hears "No meetings match" instead of "No meetings yet" when a filter finds nothing.
- **Plainer promises.** A Mac licence unlocks the Mac, and the app says so. The usage-stats sentence lists everything that is counted, and the privacy policy says when your device's name is sent.

## 5.0.0

- **Ask Claude about your meetings from anywhere.** An optional Ata account lets Claude on the web or on your phone read the meetings you choose. Sign in with a 6-digit code sent to your email, pick what syncs (every meeting, some categories, or only the ones you mark), copy the connector link into Claude, and approve it once. You can see and disconnect your AI apps, sign out or delete the account in Settings, Connect AI.
- **Only text leaves.** The account keeps titles, summaries, your notes and transcripts, in the EU. Your audio and voice fingerprints are never sent to Ata's servers. Without an account nothing changes.
- **New iPhone setup.** The sound test starts when you tap, there is one Continue, it says when it heard nothing or the speech model for your language is missing, a failed purchase says why, and turning notifications off explains what the trial reminder needs. A new step connects your AI.
- **Mac setup** shows the account in its last step, without repeating the title.
- **Plainer promises.** The sign-in and settings say Claude, since ChatGPT takes custom connectors only on its Business, Enterprise and Edu plans, and the iPhone microphone card no longer says the audio stays on the phone, which is not true with iCloud sync.

## 4.2.1

- **Recording works without Mac audio.** If you said no to Mac audio, Ata refused to record at all and opened the setup window in the middle of your call. Now it records your microphone and says how to add the other side.
- **"Yesterday" means yesterday where you are.** The ready-made prompts asked for meetings by date in UTC, so in Tokyo a morning meeting went missing and in New York the evening before crept in.
- **Repairing Claude Code can't leave you with less.** If the new connection fails, the old one is put back.
- **Lost Mac audio stays reported.** After you allow it again in System Settings, Ata no longer reconnects in a loop for the rest of the meeting; it keeps asking you to restart.
- **Microphones with several capsules** no longer trigger a false "can't hear your microphone" warning.
- **"Never for this app"** can no longer hide almost every app when an app's name starts with "helper".
- **A download resumed the next day** starts again cleanly instead of failing.
- **Setup:** closing the window during the sound test turns the microphone off, and the Restart button is never greyed out.

## 4.2.0

- **Connect your AI in one click.** Settings has a Connect AI page: press Connect next to Claude, Claude Code or Cursor and Ata adds itself to that app, keeping a copy of its old settings. Test the connection says how many meetings the app can see.
- **Repair after moving Ata.** If the app moved, Connect AI says so and fixes the link.
- **Ready-made prompts** for your AI: a daily brief, preparing for a meeting, and open action items.
- **Ask Claude about this meeting** and **Copy for ChatGPT**, in a meeting's Copy menu. Copy for ChatGPT is on the iPhone too.
- **Export as text (.txt) or subtitles (.srt)**, free.
- **Usage stats wait for your answer.** Nothing is sent until you have answered the stats question in setup, and saying no deletes what was counted.

## 4.1.2

- **Downloads try again.** When GitHub or the model's server has a bad moment, Ata retries for about a minute instead of giving up, and an update can also come by a second route. The Whisper model is checked when it arrives, so a damaged download is never installed.
- **Microphones with three or more channels are recorded whatever format they use.** 4.1.1 fixed this for the most common format only.
- **Losing system audio says so.** If permission is taken away during a meeting, Ata keeps recording your microphone and tells you what to do, instead of showing "Reconnecting" until you stop. Changing microphones many times in a long meeting no longer piles up restarts.
- **Fewer false meetings.** ChatGPT, Claude, dictation apps, Loom and OBS no longer count as a meeting, and the banner has "Never for this app" for any other. Change your mind in Settings, Recording.
- **Transcribing during the meeting starts switched off on Macs with less than 16 GB of memory**, where Whisper would compete with your call. If you had set the switch yourself, it stays as you left it.
- **A waiting meeting says why**: a call in progress, another meeting first, audio still in iCloud.
- **Quitting during a recording** counts its minutes like stopping does, and an empty recording no longer sits in the queue.
- **iPhone: the Meetings list and search stay smooth** with a large library.
- **iPhone: stopping from the Lock Screen** no longer ends in a failed transcript. If iOS won't let Ata continue in the background, the meeting waits and a notification asks you to open Ata.
- **Your AI agent sees every summary and participant**, also in meetings written up while Ata was in another language.

## 4.1.1

- **Your microphone no longer goes silent during calls.** When another app turned on Apple's voice processing (a WhatsApp or browser call, a dictation app), the MacBook's microphone reached Ata as three separate channels, and Ata saved them as silence for as long as the call lasted, so the transcript had only the other side. They are now mixed into one track and recorded.

## 4.1.0

- **Transcribed while you talk.** During a meeting, Ata transcribes what has been said every few minutes, so when you stop only the last minutes are left. On the Mac and the iPhone; you can turn it off in Settings.
- **Transcription gives way to your calls.** During a call, transcription runs at low priority on half the performance cores, older meetings wait until the call ends, and voice recognition stays off the GPU. Saving the MP3 and compressing audio wait for the call to end too.

## 4.0.1

- **Your own summary formats work on the iPhone**: "Rewrite summary with" is under a meeting's summary, as on the Mac.

## 4.0.0

A redesign of both apps, a proper welcome, and Ata Pro on the Mac.

- **A real first run.** The Mac walks you through six short steps: what Ata does, one permission at a time, your name and language, a ten-second test recording, and where to find Ata in the menu bar. The iPhone does the same in six steps, including a short clip to check that Ata can hear you. Nothing you record in the test is kept.
- **The iPhone Record tab is a home now**: a greeting, your week in numbers, the record button, what is being transcribed, your last three meetings, and how many free minutes are left.
- **The Mac menu leads with Record.** Recent meetings sit under it, and a new library window (⤢ or See all) has search across titles and transcripts, meetings grouped by day, Insights and People.
- **Settings on the Mac has a sidebar**: General, Recording, Transcription, Storage, Ata Pro, Agent, Advanced and About.
- **An example meeting** shows what a finished transcript and summary look like until you record your own. Delete it with one tap; it never comes back and never counts toward your minutes.
- **The Mac has the same 300 free minutes a month as the iPhone.** An Ata Pro subscription on your iPhone unlocks the Mac too, through iCloud. If you only use the Mac, you can buy Ata Pro for Mac in the app: monthly, yearly, or once for good.
- **Ata Pro, yearly with a 7-day free trial**, or monthly. If you already subscribe, your price does not change.
- **New in Ata Pro**: your own summary formats, asking a question across all your meetings (Apple Intelligence), and exporting a meeting to PDF or Word. Everything that was free before is still free.

## 3.10.0

- **300 free minutes a month on iPhone**, instead of 5 meetings. The counter shows whole minutes, rounded up. A recording already going finishes even past 300; the next one asks for Ata Pro. The Mac stays free with no limit for now.
- **Audio shared to Ata at the limit waits** in the inbox instead of reopening the Ata Pro sheet every time you come back to the app. The Meetings list says how many are waiting.

## 3.9.0

Ata is open source again, this time under the Apache License 2.0.

- **The licence is now [Apache 2.0](LICENSE)**, a recognised open source licence: use it, change it, ship it, commercially or not, with an express patent grant. Versions 3.5.0 to 3.8.0 were PolyForm Noncommercial, and everything up to 3.4.0 was MIT.
- **[NOTICE](NOTICE) records the licence history** and spells out that LAME is taken under version 3 of the LGPL, which the Apache licence is compatible with.

## 3.8.0

A new coat of paint. Nothing moved; everything matches.

- **One colour for Ata, taken from its icon**, on the Mac and the iPhone. The Mac no longer borrows the accent colour from System Settings, and the iPhone is no longer blue.
- **Colours mean one thing each.** Red is recording; a failure is red with a warning sign; orange is a warning; marked moments are yellow. You are the same colour everywhere, in the transcript and in People.
- **Banners, cards, section labels, empty states and play buttons look the same wherever they appear**, and meeting rows on the iPhone now show the app tile, like the Mac.
- **The meeting window** puts the people in the meeting as chips under the title, and the player in a card.
- **The iPhone Record tab** is calmer: one card for the mode and your free meetings, a clearer timer and level meter while recording.
- **Onboarding**: the iPhone permissions step shows two clear cards; the Mac's last step points at Ata in the menu bar.
- Save as MP3 has its own icon instead of sharing Import's, and the coffee link moved from the menu to Settings.

## 3.7.2

Thirty small things that made Ata feel unreliable, on the Mac and the iPhone.

**Mac**
- **Delete and Transcribe again say why they are waiting** while a meeting's audio is still being saved, instead of doing nothing. The meeting window no longer closes on a delete that didn't happen.
- **Meeting windows stop reloading over and over** when the voice list is read again, and they show a rename or merge made elsewhere.
- **Naming a voice from a meeting window no longer freezes the app**; the other meetings update in the background. So does Forget all.
- **"Ata can't hear your microphone" goes away once you unmute**, and only warnings that are being retried show a spinner.
- **An update or the system-audio restart waits for a transcription to finish** instead of starting it over.
- **Quitting right after Stop finishes saving the meeting first.**
- A meeting deleted while it plays stops playing and keeps the notes you just typed. Only one meeting plays at a time.
- **Shortening "Delete saved audio after" asks first**, and the sizes update afterwards.
- The welcome window no longer keeps checking permissions after it closes.
- The menu's footer fits on one line.

**iPhone**
- **The Meetings list shows when it is filtered**, with a way back to All, and Insights no longer filters it.
- **Play works again after switching tabs**, there is sound after recording your voice in People, and the play button follows AirPods, calls and Control Center.
- **Renaming a voice can be cancelled.**
- **Warnings and errors appear where they happen and go away** when the problem does.
- The recording in progress can't be deleted from its own screen.
- The home screen widget says Paused while paused.
- Insights opens its animation once, the empty Meetings screen no longer covers an import, and larger text sizes no longer crush speaker rows.
- Typing no longer lags while recording or transcribing.

## 3.7.1

Fixes found while getting Ata ready to launch.

- **An agent is told when macOS blocks it.** If the app that starts Ata is not allowed into the Documents folder, the agent used to hear "no meetings yet". It now gets the reason and where to allow it.
- **Clearer words about agents.** Ata itself sends nothing, but an agent may send what it reads to its own AI provider. Settings, the README and the privacy policy now say so.
- **Starting from Siri, Control Center or a widget at the free limit opens Ata** and shows why, instead of doing nothing and showing the paywall the next time you open the app. The same when the microphone is not allowed.
- **Starting a recording on iPhone pauses a transcription in progress**, and it carries on after you stop.
- **The home screen widget's timer stops while a recording is paused.**
- Acknowledgements for the open-source software Ata uses are in Settings.
- Settings warns when Ata is not in the Applications folder, because the path an agent is given would stop working if the app moved.

## 3.7.0

Your own AI agent can read your meetings. Ata itself sends nothing; what an agent reads, the agent may send to its own AI provider.

- **Connect your agent.** Claude, Cursor and other agents that speak MCP can list, search and read your meetings: the summary, your notes and the transcript with each speaker's name. Turn it on in Settings, under Connect your agent, and paste the configuration shown there into your agent.
- **On this Mac only.** The agent starts Ata itself and talks to it directly. Nothing listens on the network. Ata itself sends nothing; what an agent reads, the agent may send to its own AI provider.
- **Read-only.** An agent cannot change or delete a meeting.
- Off until you switch it on.

## 3.6.0

The iPhone app, gone over as someone would meet it for the first time.

- **Opening a meeting on iPhone no longer freezes the app.** 3.5.2 broke it: the meeting screen kept reloading itself and never finished drawing.
- **A first launch in three steps.** What Ata does, then the microphone and notifications, then your name and the language of your meetings. Skipping the microphone no longer brings the sheet back every time you open Ata.
- **Ata asks what language your meetings are in.** Automatic only chooses among your iPhone's own languages, so a Portuguese meeting on an English iPhone came out as English.
- **A recording under 30 seconds does not use a free meeting.** Neither does one with no audio. Trying the button costs nothing.
- **Storage full is no longer silent.** The recording stops with everything it had written, and Ata says why on screen and in a notification. With under 200 MB free, it says so before starting.
- **A recording paused by another app tells you.** A notification when Ata is not in front, and it carries on when you come back. If the microphone is still taken, the screen stays on Paused instead of showing Recording.
- **A microphone that stops delivering is started again.**
- **Force-quitting Ata no longer leaves "Recording" on the Lock Screen.** It clears within two minutes.
- **The first transcript without a connection waits instead of failing.** The speech model has to be downloaded once; the meeting says it is waiting and is tried again when you open Ata. While it downloads, the bar says so.
- **Moments you mark are saved as you mark them**, so a crash keeps them.
- **Clearer words when a recording can't start**, and the whole message when a transcript fails.
- Terms of Use is in Settings, beside the Privacy Policy.

## 3.5.2

Ata keeps up with a long history and a busy day of calls.

- **Stopping a recording no longer hangs on "Wrapping up…".** Ata is ready for the next meeting the moment you press Stop: the recording just made is filed in the background, within seconds even when the Mac is busy transcribing.
- **The menu bar stays responsive with hundreds of meetings.** Reading the library, finding the next meeting to transcribe and clearing old audio no longer run on the main thread, and the window no longer redraws the whole list twelve times a second while recording.
- **With iCloud on, a transcription no longer reloads the library every second.** Ata used to treat each file it wrote while transcribing as a library change.
- **The next meeting starts sooner.** Writing the MP3 and compressing a finished meeting's audio happen beside the queue instead of holding it up.
- **The list says what Ata is doing, and how long it has left.** Under the meeting being transcribed: preparing the audio, detecting languages, transcribing, recognising voices, then writing the summary, with the time left worked out from how fast this Mac did your last meetings and how fast this one is going. The bar moves at an even pace and no longer sits at 97 %.
- **Summaries no longer hold up the queue.** The transcript is saved as soon as it is ready and the next meeting starts; the summary follows a little later.
- **Detecting the languages of a call takes a fraction of the time.** Neighbouring stretches of speech are checked together, up to 30 seconds at a time, instead of one by one: an hour-long call went from over 400 checks to under 150.

## 3.5.1

iCloud sync reaches the Mac.

- **The Mac now syncs with iCloud.** Until this version, iCloud Drive on the Mac never downloaded anything Ata put in iCloud, because the Mac app wasn't allowed to use Ata's iCloud storage. Meetings recorded on the iPhone never showed up on the Mac. Ata for Mac now has that permission, so it sees what the iPhone uploads and uploads its own meetings too.
- **The Mac can turn iCloud on by itself.** It no longer waits for the iPhone to go first.
- **Settings follow you between Mac and iPhone** while iCloud is on, as they already did between iPhones.

## 3.5.0

Turning on iCloud on the iPhone says where the switch is, and finishes by itself.

- **Keep meetings in iCloud can always be tapped.** If iCloud Drive is off for Ata, a short sheet shows the four steps in the iPhone's Settings. iOS has no permission prompt for iCloud Drive, so this is the closest Ata can get.
- **Come back and it's on.** Once iCloud Drive is on for Ata, sync turns on and starts copying your meetings on its own, even if Ata was closed in between.
- **Ata's code is now under the PolyForm Noncommercial licence.** Free for personal use, research and non-profits. Versions up to 3.4.0 stay MIT.

## 3.4.0

Ata now sends one anonymous count a day, so we know how many people use it.

- **What it sends:** a random id made only for this, Mac or iPhone, the app and system version, your language setting, and how many meetings and minutes you recorded since the day before. The server reads your country from the connection and never stores your IP address.
- **What it never sends:** audio, transcripts, notes, titles, names or voices.
- **Off in one switch.** Settings → Share anonymous usage stats. Turning it off also forgets the id. Setup shows the same switch before anything is sent.
- The server is in `metrics/` in this repository, and the [privacy policy](https://mcpeixoto.github.io/Ata/privacy/) lists exactly what it keeps.
- **No more Apple Watch app.** Ata on the iPhone no longer installs one. Meetings you recorded on the Watch stay in your library as they are.

## 3.3.5

The iPhone's first screen asks for the microphone the way the App Store requires.

- **Continue, not Allow.** The buttons that lead to the microphone and notification prompts say Continue. The choice is made in the system's own prompt that follows. App Review turned down 3.1.2 over this.

## 3.3.4

Clicking a word on the Mac plays that word.

- **Word times match the audio.** Whisper skips the silences in a recording, and the time of every word after a pause came out early, by more the longer the meeting ran. Clicking a word played something said earlier, and the highlight ran ahead of the voice. The iPhone was never affected.
- **Voices split in the right place.** A line shared by two people is cut by word times too, so those cuts land where the speaker changes again.
- **Meetings transcribed before this update** keep their old times. Use Transcribe again on one to fix it.

## 3.3.3

Apple Intelligence summaries say less, and what they say is closer to what was said.

- **An overview and the key points.** Decisions, action items and open questions are gone from new summaries. Asked for them, the on-device model filled them with things nobody said. Summaries you already have stay as they are.
- **The overview covers the whole meeting,** not mostly its first part.
- **Swearing no longer costs you the summary.** A part the model still refuses is left out, and the summary says so.
- **Follow-up drafts** from new summaries carry the overview, with no next steps.

## 3.3.2

Two more fixes for long lists of voices.

- **Ata's window resizes.** Drag it to the size you want. Its tabs scroll inside it, and People fills the window.
- **Same person as is searchable.** It used to be a menu of every name. Now it opens a list with a search box, on the Mac, the iPhone and in a meeting's own window: the calendar's guesses first, then everyone by name.
- **Merging takes two steps.** Pick a name, then press Merge, because merging deletes a voice.

## 3.3.1

The People tab, rebuilt on the Mac and the iPhone.

- **One line per voice.** Play, name, how often and when you last heard them. Nothing else until you open a row.
- **One open row at a time.** Opening a voice with no name puts you straight in its name field, with suggestions from your calendar and every other action in plain sight: Same person as, This is me, Don't ask, Leave out, Forget. They used to sit behind a right-click on the Mac.
- **It fits.** On the Mac the list scrolls inside the menu and the window instead of running off the screen. Once there are six voices or more, a search box finds anyone, including hidden voices and ones the list holds back, and ignores accents.
- **It keeps up.** Naming or merging a voice from this tab updates the list at once and rewrites its transcripts in the background.
- **Forget this voice now asks twice,** now that it is one tap away.

## 3.3.0

Ata on the Mac is simpler to set up, and tells you when something is wrong.

- **Nothing to install.** Transcription now ships inside the app, so Homebrew is no longer needed. Only the Whisper Large model downloads, once, and a quit or a dropped connection no longer starts it over.
- **OpenAI is gone.** Everything runs on your device. If you once added an OpenAI API key, Ata deletes its copy on this Mac; revoke the key at OpenAI if you no longer use it. Old transcripts and meetings are untouched.
- **Always Whisper Large.** There is no model to choose. Older models can be removed in Settings.
- **Three steps to set up.** Allow recording, Apple Intelligence if your Mac has it, done, with an optional 10-second test of both sides.
- **Closing and quitting.** ⌘Q and ⌘W close windows, and Ata stays in the menu bar. Quit Ata in its menu stops it, and asks first if that would interrupt a recording or a transcription. Opening Ata always shows a window.
- **Summaries catch up.** Meetings transcribed while Apple Intelligence was off get their summary once it's on.
- **Recording is easier to see and reach.** The menu bar icon is red while recording, and ⌃⌥⌘R starts or stops from anywhere. Clicking a "meeting detected" banner now opens Ata; only its Record button records.
- **Clearer problems.** Ata now says when the disk is full during a recording, when your microphone is silent, and why a meeting is still queued. A Mac with no microphone can record the call's sound.
- **Safer updates.** If a new version doesn't start, the previous one comes back by itself.
- **Note templates** steer what the summary focuses on. They no longer change its headings.

## 3.2.0

Ata on the Mac is a menu bar app, and a new install is ready without a pile of choices.

- **Menu bar, not the Dock.** Ata stays in the menu bar. Closing a window closes that window and leaves the icon where it is. Quit Ata, from the menu bar, is what stops it. An older install that had the Dock icon on is put back in the menu bar once; the Dock can be turned on again in Settings when the menu bar has no room.
- **Whisper Large, on this Mac.** Transcription no longer offers OpenAI. Recordings are transcribed with Whisper Large. Nothing you record is uploaded.
- **Summaries use Apple Intelligence.** They are on by default. Setup asks you to turn Apple Intelligence on when it is off, and a summary is never sent out to be written.
- **First launch does the obvious things.** The Whisper Large model starts downloading, Ata offers to open at login, and the welcome window says that closing it does not quit Ata.

## 3.1.2

The rest of the screen review.

- **Text follows your iPhone's text size.** The meeting, People and Insights
  screens now grow with the size set in Settings, and never get smaller than
  11 pt. At the largest sizes Insights stacks into one column and the Record
  screen scrolls. The Mac looks the same as before.
- **"Mark" everywhere.** The iPhone, Watch, Live Activity and Siri now say
  "Mark this moment", like the Mac. The Siri phrase is "Mark this moment in
  Ata".
- **The Record screen says what it is doing.** "Recording · In person", or
  "Paused", sits above the timer, and the empty band above it is gone.
- **Clearer Insights.** "Who talks" shows each person's share next to their
  name, and every "Where" bar shows its time.
- **Summaries.** A long action item wraps under its own text, not under the
  bullet.
- **Mac Settings.** The Apple Intelligence hint no longer shows when OpenAI
  writes the summaries, and the "Record from anywhere" shortcut lines up with
  its label.
- **Easier to read in dark mode** on iPhone: the faintest grey text is
  brighter where it was too faint to read.

## 3.1.1

A pass over the screens, mostly the iPhone's and mostly small.

- **A calmer meeting header on iPhone.** It now holds the category, Share and
  More. Copy transcript, Copy notes, Save as MP3 and Show in Files moved to
  the top of More, and the icons are easier to hit.
- **Copying says so.** Copying the transcript or notes, saving an MP3 and
  copying a follow-up draft now show a short confirmation that clears itself,
  instead of nothing or an orange warning.
- **VoiceOver names every icon button** in the meeting window, the player,
  People and the menu bar popover.
- **iPhone onboarding and Settings.** The name field is labelled, and "Not
  now" no longer competes with "Allow" for the microphone.
- **Portuguese.** "A Ata" throughout, "reunião" instead of "meeting",
  "subscrição" instead of "assinatura", and a handful of smaller fixes.

## 3.1.0

Ata for iPhone goes to the App Store. This release gets it ready, and fixes
what a full review of the Mac app and the iCloud sync turned up.

- **Work and personal meetings.** Every meeting can be filed as work or
  personal. On the Mac, map each calendar to one or the other in Settings,
  and calls from Zoom, Teams or Slack count as work and FaceTime or WhatsApp
  as personal unless you say otherwise. Change it from the meeting's header,
  and filter the list, the iPhone's meetings and Insights by either.
- **Ata Pro on iPhone.** Five new meetings a month recorded or imported on
  the iPhone are free; Ata Pro removes the limit for €2.99 a month. A
  recording in progress always finishes, imports are never refused, and
  meetings recorded on the Mac never count. The Mac app stays free.
- **iCloud sync is careful when iCloud goes away.** Signing out of iCloud, or
  turning iCloud Drive off, used to leave Ata writing into a folder that no
  longer synced while it still said "in iCloud". It now notices and switches
  to this device. Turning sync off copies every meeting back to the device
  first, so the list no longer comes back empty on an iPhone.
- **Two devices no longer undo each other's work.** A device that lost its
  claim on a meeting can't save over the other's transcript any more; the
  end of a run re-reads the meeting and only adds the transcript, so a title
  or category changed meanwhile survives. A meeting whose audio hadn't
  downloaded yet is retried instead of failing for good, and resolved iCloud
  conflict copies are deleted instead of using up storage.
- **Tracks an earlier repair slowed by mistake are restored.** 3.0.0 to 3.0.3
  could judge a healthy call recording corrupt and slow it down. When the
  original kept beside it is healthy, it is put back and the meeting is
  transcribed again. The check now runs in the background, so the first
  launch after updating no longer freezes, and it only looks at meetings
  recorded before this version.
- **The other side's words stay in the transcript.** In a room recording, a
  remote participant with steady background noise could lose every line.
- Cancelling a transcription now stops the engine at once; a failed write
  can no longer leave a meeting without its transcript; a calendar meeting
  that failed to start recording is retried.
- iPhone: privacy manifests, a privacy policy and help page, and Apple
  Intelligence messages that no longer mention a Mac.

## 3.0.5

- **One microphone is a meeting in the room.** A recording on the laptop's
  built-in microphone, or the only microphone there is, has everyone in the
  room on that one track. Ata tells those voices apart instead of labelling
  the whole track as you. When the Mac also played a real other side, those
  people stay on the system track. A chime or a video is not that other side,
  and it is no longer subtracted from the only recording of the room.

## 3.0.4

- **A stuck transcription can no longer jam the queue.** Transcription runs
  one meeting at a time, and the engine is a helper process: if it ever
  wedged, every later meeting waited behind it until the app was quit. The
  engine writes progress as it works, so ten minutes of silence from it now
  ends the run — that meeting is marked failed with the reason, and the
  queue moves on.
- **The damage check no longer mistakes quiet for corrupt.** Deciding that
  a pre-3.0 system track is the double-speed corruption used to rest on one
  signal, which also fits a healthy track that only carried a few short
  notification sounds. It must now also match the broken writer's signature
  — the tenth-of-a-second silences it left between sounds — before anything
  is rewritten.
- **TestFlight releases sign again.** The automated iOS release had started
  failing before it built anything: each run made Xcode create fresh
  signing certificates until the account reached its limit. The build now
  archives unsigned and lets the export step do all the signing, as it
  already did.

## 3.0.3

- **A repaired recording is not slowed a second time.** 3.0.1 kept the original
  beside the fixed file, then on the next launch looked for that original under
  the fixed file's extension. The original was often an m4a and the fixed file
  a wav, so the launch never saw it and slowed the wav again. This launch
  rebuilds from the original it kept, once. A folder it has already judged —
  healthy or repaired — is not decoded again every time Ata opens. A few stray
  samples a decoder leaves in a silent gap no longer hide the corruption, and
  a stretch that was already longer than a second is still left as recorded.

## 3.0.2

- **The launch crash is fixed, properly this time.** 3.0.0 crashed when it
  opened, and 3.0.1 — which rewrote the recording-repair scan — kept the same
  fault in the new code: the scan tested `abs(sample)` on 16-bit samples, and
  a sample at the very bottom of the range (one loud moment, clipped, in
  three ordinary meetings) has no absolute value, so the app trapped before
  its window opened, on every launch. The scan compares magnitudes now, and a
  regression test with a clipped sample stands guard. Those meetings were
  always healthy; nothing about them is repaired or renamed.

## 3.0.1

- **A corrupted recording is marked, and only its short pieces are slowed.** A
  healthy system track keeps nearly all of its sound in stretches longer than a
  second. One that Ata 2.11 sped up has almost none. Under 5% in those long
  stretches, the meeting is flagged in the window and at the top of the
  transcript. The short pieces are slowed back to the speed they were spoken;
  a stretch that was already longer than a second is left as recorded.

## 3.0.0

Two calls came back wrong — one with only your side in it, one with the other
side garbled — and nothing anywhere said so. This release is about that, plus
three things borrowed from Granola.

- **The other side of a call no longer comes out at double speed.** Since 2.11
  the system-audio track could play at about 2× while the file stayed the right
  length: each buffer held about half as many frames as the time since the last
  one, and the silence used to keep the two tracks in step filled the rest. The
  length check compared that padded file with the clock, so it never noticed.
  A buffer is now read in the layout it actually has — one the tap's format
  doesn't describe used to be dropped, which left a stretch of the track empty —
  and when the frames in an ordinary callback don't fill the time that just
  passed they are written at the rate they really arrived. The check looks at
  that, before any silence is added.   `Ata --diagnose` no longer quits the copy
  of Ata you already have open. Language-detection pieces left behind when a
  transcription stopped are removed the next time Ata starts. Recordings
  already on disk from 2.11 are repaired the next time Ata opens: the padding
  comes out, the speech is put back to the speed it was spoken, and the
  original file is kept as `system.corrupted`. Those meetings are transcribed
  again. The half of each buffer 2.11 never wrote is still gone.
- **One working microphone is a meeting in the room.** When the system-audio
  track is silent, Ata already tells the voices on your microphone apart. It
  now does the same when that track is loud but almost none of it comes back
  as words — the other side was never really captured, so the conversation is
  the one the microphone heard, and it is split into its speakers instead of
  all being filed as you. The lines that track did produce are left out: they
  are not the other participants.

- **A side of a call can no longer go missing in silence.** A system-audio tap
  pointed at an output the call is not using delivers perfect digital silence
  forever: buffers arrive, the file is the right length, every check Ata had
  passed. Now, half a minute into a recording where you have clearly been
  heard and their side has never risen above silence, Ata says so in the menu
  while the call can still be saved. And after transcription, if a track was
  present but held no sound, the transcript says so at the top and the meeting
  window shows it, with where to check. The echo canceller is also skipped
  against a silent reference — there is no echo to find, and it is the most
  expensive pass in the run.
- **Note templates.** Settings → Transcription: Standard (the shape Ata has
  always written), One-to-one, Sales call, Team standup, Interview. Templates
  apply when notes are written or rewritten.
- **Names and words to spell right.** A dictionary in Settings, with everyone
  you have named in People included automatically. With OpenAI the words go
  with the audio as spelling hints — "Copilot", not "copado" — and both
  summary writers are told to spell them as written.
- **Copy follow-up draft.** A button under a meeting's summary copies a
  follow-up email — subject, the overview, the action items as next steps —
  ready to paste into any mail app.

## 2.11.1

Ata as it stands:

- Records any meeting from the menu bar — your microphone and everything your
  Mac plays, two tracks, no bot joining the call — and notices meetings on its
  own when another app takes the microphone.
- Transcribes on this Mac with whisper.cpp or Apple speech recognition, or
  through the OpenAI API if you give it a key. Per-track languages, mixed
  languages in one call, re-transcription with a different model, and the old
  transcript kept beside the new one.
- Summaries with an overview, decisions, action items and open questions,
  written on this Mac by Apple Intelligence or by OpenAI.
- Knows who said what: voices are learned on this Mac, named once, and used in
  every transcript — including ones already written.
- Calendar-aware: offers to record before a meeting starts, files the
  recording under the meeting's own title, and suggests the invited people
  when it asks whose voice it heard.
- Every meeting is a plain folder of Markdown and audio, kept in iCloud if you
  turn that on, with an Insights view over all of them.
- iPhone and Apple Watch companions record in person and sync through iCloud.
- Recordings survive microphone switches, sleep, crashes and power loss;
  audio that comes out the wrong length is caught and reported, in plain
  words, instead of transcribing into nonsense quietly.
