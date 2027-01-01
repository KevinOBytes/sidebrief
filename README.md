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
| **Transcribe** | Live, with Apple's speech recognition (free, no key), ElevenLabs Scribe, OpenAI Whisper or Groq Whisper. |
| **Name speakers** | With ElevenLabs, the other people get their own labels as they talk. Click a label to name it. Apple and Whisper show everyone else as "Others". For people you choose, Sidebrief can suggest the name in later meetings. |
| **Suggest** | A response when someone asks a question, about every ten seconds while people talk, or when you press Control-Option-Space in any app. You can change the shortcut, pause suggestions, or have them only when you ask. The floating panel opens with the recording and shows one short response; the rest is under More. |
| **Answer** | Ask your own questions about a meeting, during it or any time later, or about all meetings in a space. Suggestions, questions and answers are kept with the meeting. |
| **Know you** | Your role, work and current focus shape what is suggested. Settings, About you. Optional. |
| **Translate** | Shows each sentence in your language under the original, also while it is being said, and what a suggested response means. |
| **Remember** | Searches earlier meetings in the same space, Markdown notes, the AGENTS.md, CLAUDE.md and SOUL.md files of your projects, Hermes memory, Claude Code sessions and notes, a ChatGPT export, a Honcho server, GitHub repositories and Slack channels. |
| **Summarize** | Overview, decisions, actions and open questions, each linked to the moment it was said. You can edit it, tick off actions and correct the transcript. |
| **Export** | PDF, Markdown, plain text, SRT, JSON, and the recording as WAV. |

A response appears as soon as it is written and its quotes are checked, and the alternatives follow. Each quote is compared
with the transcript or the note it names. A quote that isn't there is left out, and an answer without a source is labelled
as the model's own idea.

When something fails, the meeting screen says what and why. Recording goes on without the network, without an API key and
with only one of the two sources working.

## Set it up

1. Open the app. It asks for the microphone, for the Mac's sound (macOS calls this screen recording)
   and for speech recognition. Reopen Sidebrief after you allow the Mac's sound.
2. Choose a transcription service. Apple's needs no key, listens for one language at a time and can't tell the other
   people apart. ElevenLabs can, and is better when people switch languages.
3. Add an API key for suggestions, questions, translation and summaries. OpenRouter covers ChatGPT, Claude and Gemini with
   one key. A local server with an OpenAI-compatible address, such as Ollama, also works.
4. Open Memory and connect the sources you want, then try a search there. Nothing is connected for you, and each source works only in the spaces you
   choose.

Keys are kept in the Keychain. You can import them from a `.env` file in Settings.

## What it costs

Apple's transcription is free. ElevenLabs costs about $0.44 for an hour of meeting. Most of the rest is the automatic
suggestions, because a new one is asked for about every ten seconds while people talk. You can choose a cheaper model for
those alone in Settings, Assistant, or ask for them less often. A monthly limit in the same place stops what Sidebrief asks for by itself. Click the amount at the top of a meeting to see what it has
cost and what an hour costs at that rate.

## Spaces

A space is a kind of meeting, such as work or private. Each one has its own instructions, vocabulary, people, facts, memory
sources and allowed services. A meeting never searches the memory of another space.

## What leaves your Mac

- Audio goes to ElevenLabs, OpenAI or Groq when you choose one of them. Apple's recognition runs on your Mac when macOS supports
  that for your language. Otherwise the audio goes to Apple.
- The recent transcript, notes on the earlier part, the agenda, what you wrote in About you, and short memory passages that
  match go to the AI service you choose. Passages can come from earlier meetings in the same space. Likely passwords and
  keys are removed first. That removal catches common formats, not every secret.
- Search words from the meeting go to your Honcho server when it is connected.
- GitHub and Slack are only read. Sidebrief copies the repositories and channels you name into memory and searches them on
  your Mac, so nothing said in a meeting goes to them.
- When you first let Sidebrief recognize a voice, it downloads a model of 8 MB from Hugging Face. Voice profiles stay on this
  Mac, encrypted, and are never copied to a server.
- Once a day Sidebrief asks GitHub for the number of the newest version. You can turn this off in Settings, General.
- Finished transcripts, summaries and saved facts go to your own Sidebrief server only when you enter its address and
  access token in Settings. That server can read them. Recordings never leave your Mac this way.

Tell people that you are recording. Many places require their consent.

## How long things are kept

Recordings take about 700 MB for an hour. They stay until you delete them, unless you choose a time for a space in Settings,
Spaces. Then older recordings are deleted for good, and their transcripts and summaries stay.

## Voice profiles

In People, open a person and turn on "Recognize this voice in later meetings". Sidebrief makes a profile from recordings in
which you gave that person their name. Later it suggests the name when a speaker sounds alike, and you decide. It needs
ElevenLabs, because the other services don't tell speakers apart. A voice profile is biometric data, so ask the person first.
Turning the switch off, or deleting the person, deletes the profile.

The model is [WeSpeaker ResNet34](https://huggingface.co/pyannote/wespeaker-voxceleb-resnet34-LM) by the WeSpeaker team and
pyannote, converted to Core ML by [Fluid Inference](https://huggingface.co/FluidInference/speaker-diarization-coreml), under
[CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). Sidebrief uses one fixed version and checks its files.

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
| `macOS/Services/Audio` | Recording, playback and export |
| `macOS/Services/Transcription` | Apple, ElevenLabs and Whisper |
| `macOS/Services/Assistance` | Suggestions, questions, translation and summaries |
| `macOS/Services/Memory` | Notes, AI sessions, Honcho, GitHub and Slack |
| `macOS/Stores` | The local database |
| `docs/REQUIREMENTS.md` | What the product should become |

## Report a problem

Open an [issue](https://github.com/KevinOBytes/sidebrief/issues). For a security problem, follow [SECURITY.md](SECURITY.md)
instead. Never attach a recording, a transcript or a key.

## Not there yet

- After a lost connection ElevenLabs can't say who is who, so a person can get a new number. Give both the same name, or let Sidebrief
  recognize the voice.
- On loudspeakers, repeated lines are left out by comparing words and time. Short ones can slip through. Headphones avoid it.
- Email and Google Drive are not used in meetings.
- Transcripts and summaries in the local database are not encrypted by Sidebrief. Use FileVault.

## License

Sidebrief is open source under the [MIT License](LICENSE).
