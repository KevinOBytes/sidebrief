# Security

## Report a security problem

Please don't open a public issue. Use
[Report a vulnerability](https://github.com/KevinOBytes/sidebrief/security/advisories/new) on GitHub, which only the
maintainer can see.

Say which version you use, what happens, and how to repeat it. Use made-up data. Don't send recordings, transcripts or keys.

## Supported versions

Only the [latest release](https://github.com/KevinOBytes/sidebrief/releases/latest) gets security fixes.

## Good to know

- Recordings are encrypted. The local database with transcripts and summaries is not, so turn on FileVault.
- API keys are kept in the Mac's Keychain.
- The app is not notarized by Apple. Download it only from this repository's releases.
- The optional server in `backend/` can read what is synced to it. Run it over HTTPS with a long, random
  `SIDEBRIEF_API_TOKEN`.
