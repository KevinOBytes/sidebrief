// backend/src/updates.ts

export interface UpdateInfo {
  hasUpdate: boolean;
  currentVersion: string;
  latestVersion: string;
  releaseDate: string;
  downloadUrl: string;
  releaseNotes: string;
  minimumOsVersion: string;
  mandatory: boolean;
}

export const LATEST_RELEASE = {
  version: '1.1.0',
  releaseDate: '2026-12-24',
  file: 'Sidebrief.dmg',
  minimumOsVersion: '15.0',
  mandatory: false,
  releaseNotes: [
    'Live transcription of your microphone and the other side of the call, on your Mac or with ElevenLabs',
    'Suggested answers, live translation and questions about the meeting as it happens',
    'Encrypted recordings you can play back and export',
    'Memory from Claude sessions, a ChatGPT export, Honcho, Hermes and your own notes',
  ].join('\n'),
};

/**
 * Compares two semantic version strings (e.g. "1.0.1" vs "1.0.0").
 * Returns true if remoteVersion is strictly greater than currentVersion.
 */
export function isNewerVersion(remoteVersion: string, currentVersion: string): boolean {
  const cleanRemote = remoteVersion.replace(/^[vV]/, '').trim();
  const cleanCurrent = currentVersion.replace(/^[vV]/, '').trim();

  const rParts = cleanRemote.split('.').map(n => parseInt(n, 10) || 0);
  const cParts = cleanCurrent.split('.').map(n => parseInt(n, 10) || 0);

  const length = Math.max(rParts.length, cParts.length);
  for (let i = 0; i < length; i++) {
    const r = rParts[i] || 0;
    const c = cParts[i] || 0;
    if (r > c) return true;
    if (r < c) return false;
  }
  return false;
}

/** Offers an update only when it is newer and its file is on this server. */
export function checkUpdate(clientVersion: string, baseUrl: string, available: boolean): UpdateInfo {
  return {
    hasUpdate: available && isNewerVersion(LATEST_RELEASE.version, clientVersion),
    currentVersion: clientVersion,
    latestVersion: LATEST_RELEASE.version,
    releaseDate: LATEST_RELEASE.releaseDate,
    downloadUrl: `${baseUrl}/downloads/${LATEST_RELEASE.file}`,
    releaseNotes: LATEST_RELEASE.releaseNotes,
    minimumOsVersion: LATEST_RELEASE.minimumOsVersion,
    mandatory: LATEST_RELEASE.mandatory,
  };
}

/** The same release as a feed. It is empty while there is nothing to download. */
export function getAppcastFeed(baseUrl: string, available: boolean): object {
  return {
    version: '1.0',
    title: 'Sidebrief updates',
    feed_url: `${baseUrl}/api/v1/updates/appcast.json`,
    items: available
      ? [
          {
            version: LATEST_RELEASE.version,
            title: `Sidebrief ${LATEST_RELEASE.version}`,
            pub_date: LATEST_RELEASE.releaseDate,
            url: `${baseUrl}/downloads/${LATEST_RELEASE.file}`,
            short_version: LATEST_RELEASE.version,
            release_notes: LATEST_RELEASE.releaseNotes,
            minimum_system_version: LATEST_RELEASE.minimumOsVersion,
          },
        ]
      : [],
  };
}
