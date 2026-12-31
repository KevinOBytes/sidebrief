---
name: MEMORY.md
description: What agents need to know about this project that the code doesn't show
---
# Sidebrief project memory

Facts and reasons, not permissions. The user's current instructions, `AGENTS.md` and the code come first. No credentials
or meeting content belong here.

## Decisions

- **Recording comes first.** Capture never waits for transcription, the AI service or the network. Each failure is kept in
  `LiveMeeting.problems` and shown until it is over. Nothing is replaced by made-up content.
- **No canned suggestions.** An earlier version showed template answers when a request failed and labelled them as sourced.
  Errors are shown instead.
- **Quotes are checked** (`QuoteCheck`) against the transcript or the memory passage they name. Unproven quotes are dropped.
- **Audio exists only encrypted.** Playback and export decrypt pieces in memory. The one unencrypted file is a WAV the user
  exports.
- **Track IDs start with `mic-` or `system-`**, because a saved piece keeps only the ID, and playback has to know the side.
- **The evidence comes before the response** in `SuggestionAnswer.schema`. Models answer in that order, so the response can be
  shown while the rest is being written, with its quotes already checked. Don't move it back.
- **Voices are suggested, never assigned.** Comparing pitch and five frequency bands gave two people with similar voices one
  name, so that is gone. ElevenLabs separates speakers. The owner approved voice profiles person by person on 2026-12-31: a
  real speaker model compares them, and the user confirms. A wrong name is worse than none.
- **The voice model is used without a package.** FluidAudio runs the same model but brings a prebuilt binary and much else.
  The five files are pinned by commit and SHA-256 in `VoiceModel`. The limits in `VoiceMatcher` aren't tested on real calls yet.
- **The agenda is material, not an instruction.** It can come from someone else's calendar invitation, so it never goes into
  the system prompt. The user's profile and the space's instructions do.
- **Echoes are found by words and time** (`EchoFilter`), and only left out of the transcript. The recording keeps them.
- **Memory is opt-in per space.** Found sources are offered, never connected automatically.
- **Work sources are copied, not queried.** GitHub and Slack are read into memory every ten minutes at most and searched on the
  Mac. What is said in a meeting never becomes a search at a work service. A refused token removes the copy.
- **The hidden 365 days were never a choice.** Earlier versions saved them for each space without showing them, so the first
  start sets them to 0, which keeps recordings.
- **The spending limit never stops recording or transcription.** It stops only what the app asks for by itself.
- **Sync is one-way and keeps ids only.** The outbox never holds content. An entry leaves it only after the server
  confirmed it, and a newer change gets a new entry, so a slow answer can't clear it. Audio is never sent.
- **Paused time doesn't count** (`RecordingClock`), so the transcript, the timer and playback agree.
- **No server by default.** The old default, `localhost:3100`, is also the address of the Honcho console.
- **Tests never open live data.** `AppDataLocation` gives every process except the app a temporary folder and an in-memory
  Keychain.
- **Requests for suggestions begin alike.** Old lines leave the transcript in steps, lines are sent in groups of ten, and the
  body has sorted keys. The AI service charges less for a beginning it has just read, so text that changes goes last.
- **Fast-changing numbers live in `LiveMeters`.** A view that observes `LiveMeeting` is drawn again for each of its changes, so
  levels, the clock and the cost aren't published there.
- **No GitHub Actions for builds.** The owner builds and tests on his own Mac.

## Constraints learned the hard way

- Current Claude and GPT models refuse requests that set `temperature`. Claude can send thinking before its answer, so read
  the last text block.
- ElevenLabs accepts audio only after `session_started`, and needs `commit: true` to return the last words. Speaker labels
  need `scribe_v3_live` with `diarize=true`, and arrive in a message of their own after the words. The numbering starts again
  in a new session.
- A closure written inside a `@MainActor` type is main-actor code in Swift 6. Handed to an audio tap or to
  `SFSpeechRecognizer.requestAuthorization`, it stops the app. Keep those callbacks in types without an actor.
- `AVAudioPlayerNode` raises an exception for a buffer whose format differs from its connection.
- `NSWindow.sharingType = .none` doesn't reliably hide a window from screen sharing. Don't promise it.

## Next

- Email and Drive as memory sources.
- Encryption of the local database.
- Notarization.
