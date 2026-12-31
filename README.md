# Sidebrief

Sidebrief is a native macOS app that helps you during a meeting. It records your microphone and the Mac's sound,
writes down what is said, and suggests what you could say next. Afterwards it keeps the recording, the transcript and a
summary.

It needs macOS 15 or later on a Mac with Apple silicon.

## Install it

1. Download `Sidebrief.dmg` from the [latest release](https://github.com/KevinOBytes/sidebrief/releases/latest), open it
   and drag Sidebrief to Applications.
2. Open Sidebrief. The first time, macOS asks whether to open an app from the internet. Choose Open.

You can also [build it yourself](#build-and-test).

## What it does

| | |
| --- | --- |
| **Record** | Two separate tracks: you, and the other people in the call. Saved every two seconds, always encrypted, with the key in your Keychain. |
| **Transcribe** | Live, with Apple's speech recognition (free, no key), ElevenLabs Scribe or OpenAI Whisper. |
| **Name speakers** | Tells voices apart on your Mac. Name someone once and Sidebrief suggests that name next time. A match is a guess. |
| **Suggest** | A response when someone asks a question, about every ten seconds while people talk, or when you press Control-Option-Space in any app. |
| **Answer** | Ask your own questions about the meeting, during it or after it. |
| **Translate** | Shows each finished sentence in your language under the original. |
| **Remember** | Searches Markdown notes (MEMORY.md, AGENTS.md, SOUL.md), Hermes memory, Claude Code sessions, a ChatGPT export and a Honcho server. |
| **Summarize** | Overview, decisions, actions and open questions, each linked to the moment it was said. |
| **Export** | PDF, Markdown, plain text, SRT, JSON, and the recording as WAV. |

Quotes shown with a suggestion are checked against the transcript or the note they name. A quote that isn't there is
left out, and an answer without a source is labelled as the model's own idea.

When something fails, the meeting screen says what and why. Recording goes on without the network, without an API key and
with only one of the two sources working.

## Set it up

1. Open the app. It asks for the microphone, for the Mac's sound (macOS calls this screen recording)
   and for speech recognition. Reopen Sidebrief after you allow the Mac's sound.
2. Choose a transcription service. Apple's needs no key and listens for one language at a time. ElevenLabs is better when
   people switch languages.
3. Add an API key for suggestions, questions, translation and summaries. OpenRouter covers ChatGPT, Claude and Gemini with
   one key. A local server with an OpenAI-compatible address, such as Ollama, also works.
4. Open Memory and connect the sources you want. Nothing is connected for you, and each source works only in the spaces you
   choose.

Keys are kept in the Keychain. You can import them from a `.env` file in Settings.

## What it costs

Apple's transcription is free. ElevenLabs costs about $0.44 for an hour of meeting. Most of the rest is the automatic
suggestions, because a new one is asked for about every ten seconds while people talk. You can choose a cheaper model for
those alone in Settings, Assistant, or ask for them less often. Click the amount at the top of a meeting to see what it has
cost and what an hour costs at that rate.

## Spaces

A space is a kind of meeting, such as work or private. Each one has its own instructions, vocabulary, people, facts, memory
sources and allowed services. A meeting never searches the memory of another space.

## What leaves your Mac

- Audio goes to ElevenLabs or OpenAI when you choose one of them. Apple's recognition runs on your Mac when macOS supports
  that for your language. Otherwise the audio goes to Apple.
- The recent transcript, and short memory passages that match it, go to the AI service you choose. Likely passwords and
  keys are removed first. That removal catches common formats, not every secret.
- Search words from the meeting go to your Honcho server when it is connected.
- Finished transcripts, summaries and saved facts go to your own Sidebrief server only when you enter its address and
  access token in Settings. That server can read them. Recordings never leave your Mac this way.

Tell people that you are recording. Many places require their consent.

## Build and test

You need Xcode or its command line tools, with Swift 6.

```bash
swift build                  # compile
swift test                   # run the tests; they use temporary data, never your own
./scripts/package_app.sh     # create dist/Sidebrief.app
./scripts/package_app.sh --install   # also replace the copy in /Applications
./scripts/build_dmg.sh       # create the installer
```

To measure the slow paths with made-up data, run
`SIDEBRIEF_BENCHMARK=1 swift test -c release -Xswiftc -enable-testing --filter Benchmarks` and look for the lines that start with `BENCH`.

Use the packaged app to record. macOS gives permissions to an app, not to a program started from Terminal.

The optional server in `backend/` is TypeScript with PostgreSQL. See [STACK.md](STACK.md).

## Publish a release

`./scripts/build_dmg.sh --release` signs the app and the installer, has Apple notarize both, and attaches the approval. It
stops if a step fails. You need a paid Apple Developer account, and you set up the Mac once:

1. In Xcode, open Settings, Accounts, and sign in. Under Manage Certificates, add a Developer ID Application certificate.
   Only the Account Holder can do this.
2. Create an app-specific password at [account.apple.com](https://account.apple.com), then save it in the Keychain. The
   command asks for the password:

```bash
xcrun notarytool store-credentials "sidebrief-notary" --apple-id "YOUR_APPLE_ID" --team-id "YOUR_TEAM_ID"
```

## Where things are

| Path | Contents |
| --- | --- |
| `macOS/App` | The app itself: windows, menus and the menu bar item |
| `macOS/Features` | Screens |
| `macOS/Services/Meeting` | `LiveMeeting`, which runs a meeting from start to finish |
| `macOS/Services/Audio` | Recording, playback, export and voices |
| `macOS/Services/Transcription` | Apple, ElevenLabs and Whisper |
| `macOS/Services/Assistance` | Suggestions, questions, translation and summaries |
| `macOS/Services/Memory` | Notes, Claude, ChatGPT and Honcho |
| `macOS/Stores` | The local database |
| `docs/REQUIREMENTS.md` | What the product should become |

## Report a problem

Open an [issue](https://github.com/KevinOBytes/sidebrief/issues). For a security problem, follow [SECURITY.md](SECURITY.md)
instead. Never attach a recording, a transcript or a key.

## Not there yet

- Email, Google Drive, Slack and GitHub are not used in meetings.
- Transcripts and summaries in the local database are not encrypted by Sidebrief. Use FileVault.

## License

Sidebrief is open source under the [MIT License](LICENSE).
