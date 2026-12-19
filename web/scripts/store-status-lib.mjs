// SPDX-License-Identifier: AGPL-3.0-only
//
// The pure half of store-status.mjs: turns App Store Connect's and Google
// Play's answers into rows and a Markdown report. No network, no keys.

const STATE_WORDS = {
  READY_FOR_DISTRIBUTION: 'Live',
  READY_FOR_SALE: 'Live',
};

/**
 * 'WAITING_FOR_REVIEW' → 'Waiting for review'.
 * @param {string | undefined} state
 * @returns {string}
 */
export function humanState(state) {
  if (!state) return '–';
  if (STATE_WORDS[state]) return STATE_WORDS[state];
  const words = state.toLowerCase().replaceAll('_', ' ');
  return words.charAt(0).toUpperCase() + words.slice(1);
}

const day = (iso) => (iso ? iso.slice(0, 10) : '–');

/**
 * /v1/apps/{id}/appStoreVersions → [{ version, state, created }], newest
 * first. appVersionState is the current field; appStoreState the older one.
 * @param {any} response
 * @returns {{ version: string, state: string, created: string }[]}
 */
export function appStoreVersionRows(response) {
  return (response?.data ?? [])
    .map(({ attributes: a = {} }) => ({
      version: a.versionString ?? '–',
      state: humanState(a.appVersionState ?? a.appStoreState),
      created: a.createdDate ?? '',
    }))
    .sort((x, y) => y.created.localeCompare(x.created))
    .map((row) => ({ ...row, created: day(row.created) }));
}

/**
 * /v1/builds with include=preReleaseVersion → [{ build, version, processing, uploaded }].
 * @param {any} response
 * @returns {{ build: string, version: string, processing: string, uploaded: string }[]}
 */
export function testFlightRows(response) {
  const versions = new Map(
    (response?.included ?? [])
      .filter((item) => item.type === 'preReleaseVersions')
      .map((item) => [item.id, item.attributes?.version]),
  );
  return (response?.data ?? []).map(({ attributes: a = {}, relationships: r = {} }) => ({
    build: a.version ?? '–',
    version: versions.get(r.preReleaseVersion?.data?.id) ?? '–',
    processing: humanState(a.processingState),
    uploaded: day(a.uploadedDate),
  }));
}

const TRACK_NAMES = {
  production: 'Production',
  beta: 'Open testing',
  alpha: 'Closed testing',
  internal: 'Internal testing',
  'wear:production': 'Wear OS production',
  'wear:beta': 'Wear OS open testing',
  'wear:alpha': 'Wear OS closed testing',
  'wear:qa': 'Wear OS internal testing',
};
const TRACK_ORDER = Object.keys(TRACK_NAMES);

/**
 * A Play release's status in words, with the rollout share while it rolls out.
 * @param {{ status?: string, userFraction?: number }} release
 * @returns {string}
 */
export function releaseStatus(release) {
  switch (release.status) {
    case 'completed':
      return 'Sent';
    case 'inProgress':
      return release.userFraction ? `Rolling out to ${Math.round(release.userFraction * 100)}%` : 'Rolling out';
    case 'halted':
      return 'Halted';
    case 'draft':
      return 'Draft';
    default:
      return release.status ?? '–';
  }
}

/**
 * edits.tracks.list → [{ track, release, codes, status }], production first,
 * then the testing tracks, then the Wear OS ones; tracks with no release are
 * left out.
 * @param {any} response
 * @returns {{ track: string, release: string, codes: string, status: string }[]}
 */
export function playTrackRows(response) {
  const rank = (track) => {
    const i = TRACK_ORDER.indexOf(track);
    return i === -1 ? TRACK_ORDER.length : i;
  };
  return (response?.tracks ?? [])
    .slice()
    .sort((a, b) => rank(a.track) - rank(b.track) || a.track.localeCompare(b.track))
    .flatMap(({ track, releases = [] }) =>
      releases.map((release) => ({
        track: TRACK_NAMES[track] ?? track,
        release: release.name ?? '–',
        codes: (release.versionCodes ?? []).join(', ') || '–',
        status: releaseStatus(release),
      })),
    );
}

/**
 * The version and "Updated on" date on the public Play listing page, or null
 * where the page does not show them (Google changes its markup now and then).
 * @param {string} html
 * @returns {{ version: string | null, updated: string | null } | null}
 */
export function playListing(html) {
  const version = /\[\[\["(\d+(?:\.\d+)+)"\]\]/.exec(html)?.[1] ?? null;
  const updated = /Updated on<\/div><div[^>]*>([^<]+)</.exec(html)?.[1] ?? null;
  return version || updated ? { version, updated } : null;
}

const cell = (value) => String(value).replaceAll('|', '\\|');

/**
 * A Markdown table; `columns` is [[key, heading], …].
 * @param {[string, string][]} columns
 * @param {Record<string, unknown>[]} rows
 * @returns {string[]}
 */
export function table(columns, rows) {
  if (rows.length === 0) return ['_none_'];
  return [
    `| ${columns.map(([, heading]) => heading).join(' | ')} |`,
    `| ${columns.map(() => '---').join(' | ')} |`,
    ...rows.map((row) => `| ${columns.map(([key]) => cell(row[key])).join(' | ')} |`),
  ];
}

/**
 * The whole report as Markdown lines. `appStore` and `play` are either
 * { versions, builds } / { tracks } of rows, or { error } with a message.
 * `play.listing` is what playListing read off the public page (null: not read).
 * @param {{ appStore: any, play: any }} results
 * @returns {string[]}
 */
export function report({ appStore, play }) {
  const lines = ['## Store status', ''];

  lines.push('### App Store', '');
  if (appStore.error) {
    lines.push(`Could not ask App Store Connect: ${appStore.error}`);
  } else {
    const newest = appStore.versions[0];
    if (newest) lines.push(`**${newest.version}: ${newest.state}**`, '');
    lines.push(
      ...table(
        [
          ['version', 'Version'],
          ['state', 'State'],
          ['created', 'Created'],
        ],
        appStore.versions,
      ),
      '',
      'TestFlight builds:',
      '',
      ...table(
        [
          ['build', 'Build'],
          ['version', 'Version'],
          ['processing', 'Processing'],
          ['uploaded', 'Uploaded'],
        ],
        appStore.builds,
      ),
    );
  }

  lines.push('', '### Google Play', '');
  if (play.error) {
    lines.push(`Could not ask Google Play: ${play.error}`);
  } else {
    lines.push(
      ...table(
        [
          ['track', 'Track'],
          ['release', 'Release'],
          ['codes', 'Version codes'],
          ['status', 'Status'],
        ],
        play.tracks,
      ),
      '',
      play.listing?.version
        ? `**Public listing: ${play.listing.version}**${play.listing.updated ? `, updated ${play.listing.updated}` : ''}`
        : 'Public listing: version not readable from the Play page.',
      '',
      '"Sent" means the release is on the track. Whether Google still reviews it, or it waits for ' +
        'Publish, only Play Console → Publishing overview shows; the public listing is what people get.',
    );
  }
  return lines;
}
