# Technology

## The Mac app

- Swift 6 with SwiftUI, for macOS 15 and later. AppKit for the floating panel, menus and the global shortcut.
- `AVAudioEngine` records the microphone. `ScreenCaptureKit` records the Mac's sound. Each is its own track.
- `CryptoKit` (AES-GCM) encrypts audio before it is written. The keys are in the Keychain.
- SQLite stores meetings, transcripts, summaries and facts. The database itself isn't encrypted.
- Transcription: Apple's Speech framework, ElevenLabs (WebSocket) or OpenAI Whisper.
- AI: OpenRouter, Anthropic, OpenAI, or any server that speaks the OpenAI format, such as Ollama.
- Memory: Markdown files, Claude Code sessions, a ChatGPT export and a Honcho server.
- No third-party Swift packages.

## The optional server (`backend/`)

- TypeScript with Hono on Node, and PostgreSQL. Row-level security keeps spaces apart.
- `POST /api/v1/sync` takes finished meetings, facts and deletions. Sending the same thing twice changes nothing, and
  deleted items stay deleted.
- `POST /api/v1/search` and `GET /api/v1/memory` read them. All three need `SIDEBRIEF_API_TOKEN`.
- The server can read what is copied to it. Audio is never sent.
- Licenses use Stripe Checkout with signed webhooks. Email goes through Resend or SMTP.
- `npm test` runs the tests. The database tests run only when `TEST_DATABASE_URL` names an empty test database.

## The website (`website/`)

Plain HTML and CSS without scripts.
