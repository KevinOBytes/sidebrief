# Show HN Submission Copy

## Submission Details

- **Title:** `Show HN: Sidebrief – Native macOS meeting copilot with dual capture and local encryption`
- **URL (optional, or submit as Text):** `https://github.com/KevinOBytes/sidebrief`
  *(Note: Text submissions allow you to provide the explanatory post below directly on HN. Text submissions usually perform better for Show HNs because they explain the architecture, motivation, and installation commands).*

---

## Post Body (Markdown)

Hi HN,

I built Sidebrief (https://github.com/KevinOBytes/sidebrief) because I wanted a reliable, real-time meeting copilot on macOS without the privacy and UX compromises of existing tools.

Most meeting assistants today fall into two categories:
1. **Third-party bots:** They require inviting a bot (e.g. `Otter / Fireflies / Read.ai has joined the meeting`) that announces itself, records everyone to a vendor’s cloud, and annoys clients or coworkers.
2. **Electron web wrappers:** High CPU and memory usage right when your Mac is already working hard on video conferencing, combined with $20–$35/month recurring subscriptions.

Sidebrief is built in Swift 6, SwiftUI, and AppKit specifically for macOS.

### Key Architecture & Invariants

- **Dual-Stream System & Mic Capture:** Uses Apple's ScreenCaptureKit alongside AVFoundation to capture both physical microphone input and macOS system audio as independent, synchronized tracks on a monotonic timeline. No bot joins your Zoom, Teams, or Google Meet calls. Remote speaker audio is downmixed to 16kHz mono in real-time.
- **Local Authenticated Encryption:** Temporary and finalized audio chunks are authenticated and encrypted using CryptoKit AES-GCM with keys managed in the macOS Keychain. Recordings are encrypted before they are written to disk. Transcripts and summaries are not encrypted by Sidebrief, so use FileVault.
- **Multi-STT Options (Including On-Device):** Supports macOS native `Speech.framework` (Apple Speech) for zero-cost, zero-API-key transcription, on-device where macOS supports it for your language. Also includes streaming adapters for ElevenLabs Scribe (low-latency WebSocket) and Whisper.
- **Executive Copilot with Strategic Alternatives:** Runs about every ten seconds during substantive speech, with immediate event-driven triggers when a direct question or decision point is detected. Rather than generating a single wall of text, it outputs a concise recommended answer and up to two distinct strategic alternatives (e.g. conservative approach vs. direct pushback).
- **Offline-First & Optional Sync:** Recording works offline, with a local SQLite store. Suggestions need an AI service, which can be a model on your own Mac. If you run your own Sidebrief server, transcripts, summaries, and saved facts can sync to its PostgreSQL database. Audio is never sent to it.
- **Focus Invariant:** Floating assistant cards never steal keyboard focus, resize unexpectedly, or rewrite text while you are actively reading or selecting it.

### Getting Started

You can download the DMG from GitHub Releases (Apple silicon, macOS 15 or later):
https://github.com/KevinOBytes/sidebrief/releases/latest

It is not notarized by Apple yet, so macOS asks you to approve it in System Settings the first time.

The source code and architecture documentation are available at:
https://github.com/KevinOBytes/sidebrief

### Questions / Feedback

I'd love to hear your thoughts, especially from folks working with macOS audio pipelines:
1. What suggestion frequency or UI placement feels least intrusive during live calls?
2. Are there specific edge cases you've encountered with ScreenCaptureKit audio loopback on macOS Sequoia or later?

Happy to answer questions about the capture pipeline, local encryption model, or prompt debounce heuristics.
