// SPDX-License-Identifier: AGPL-3.0-only
import { describe, expect, it } from 'vitest';
import {
  appStoreVersionRows,
  humanState,
  playListing,
  playTrackRows,
  releaseStatus,
  report,
  table,
  testFlightRows,
} from '../scripts/store-status-lib.mjs';

describe('humanState', () => {
  it('reads an App Store Connect state as words', () => {
    expect(humanState('WAITING_FOR_REVIEW')).toBe('Waiting for review');
    expect(humanState('PENDING_DEVELOPER_RELEASE')).toBe('Pending developer release');
  });
  it('calls a version on sale live', () => {
    expect(humanState('READY_FOR_DISTRIBUTION')).toBe('Live');
    expect(humanState('READY_FOR_SALE')).toBe('Live');
  });
  it('shows a dash for no state', () => {
    expect(humanState(undefined)).toBe('–');
  });
});

describe('appStoreVersionRows', () => {
  it('lists the newest version first and prefers appVersionState', () => {
    const rows = appStoreVersionRows({
      data: [
        {
          attributes: {
            versionString: '1.2.3',
            appStoreState: 'READY_FOR_SALE',
            appVersionState: 'READY_FOR_DISTRIBUTION',
            createdDate: '2026-11-20T10:00:00.000-08:00',
          },
        },
        {
          attributes: {
            versionString: '1.3.0',
            appStoreState: 'WAITING_FOR_REVIEW',
            appVersionState: 'IN_REVIEW',
            createdDate: '2026-12-15T09:00:00.000-08:00',
          },
        },
      ],
    });
    expect(rows).toEqual([
      { version: '1.3.0', state: 'In review', created: '2026-12-15' },
      { version: '1.2.3', state: 'Live', created: '2026-11-20' },
    ]);
  });
  it('falls back to appStoreState', () => {
    const rows = appStoreVersionRows({
      data: [{ attributes: { versionString: '1.0.0', appStoreState: 'REJECTED', createdDate: '2026-09-28' } }],
    });
    expect(rows[0]?.state).toBe('Rejected');
  });
  it('is empty for an empty answer', () => {
    expect(appStoreVersionRows({})).toEqual([]);
  });
});

describe('testFlightRows', () => {
  it('joins each build to its version', () => {
    const rows = testFlightRows({
      data: [
        {
          attributes: { version: '24', processingState: 'VALID', uploadedDate: '2026-12-15T12:00:00Z' },
          relationships: { preReleaseVersion: { data: { type: 'preReleaseVersions', id: 'p1' } } },
        },
        { attributes: { version: '23', processingState: 'PROCESSING' }, relationships: {} },
      ],
      included: [{ type: 'preReleaseVersions', id: 'p1', attributes: { version: '1.3.0' } }],
    });
    expect(rows).toEqual([
      { build: '24', version: '1.3.0', processing: 'Valid', uploaded: '2026-12-15' },
      { build: '23', version: '–', processing: 'Processing', uploaded: '–' },
    ]);
  });
});

describe('releaseStatus', () => {
  it('gives the rollout share while a release rolls out', () => {
    expect(releaseStatus({ status: 'inProgress', userFraction: 0.2 })).toBe('Rolling out to 20%');
    expect(releaseStatus({ status: 'inProgress' })).toBe('Rolling out');
  });
  it('names the other states', () => {
    expect(releaseStatus({ status: 'completed' })).toBe('Sent');
    expect(releaseStatus({ status: 'halted' })).toBe('Halted');
    expect(releaseStatus({ status: 'draft' })).toBe('Draft');
    expect(releaseStatus({ status: 'statusUnspecified' })).toBe('statusUnspecified');
  });
});

describe('playTrackRows', () => {
  it('puts production first, the testing tracks next and Wear OS last, skipping empty tracks', () => {
    const rows = playTrackRows({
      tracks: [
        { track: 'wear:qa', releases: [{ name: '1.3.0', versionCodes: ['1000024'], status: 'completed' }] },
        { track: 'internal', releases: [{ name: '24 (1.3.0)', versionCodes: ['24'], status: 'completed' }] },
        { track: 'alpha', releases: [] },
        { track: 'custom-track', releases: [{ name: 'x', status: 'draft' }] },
        {
          track: 'production',
          releases: [{ name: '23 (1.2.3)', versionCodes: ['23'], status: 'inProgress', userFraction: 0.5 }],
        },
      ],
    });
    expect(rows).toEqual([
      { track: 'Production', release: '23 (1.2.3)', codes: '23', status: 'Rolling out to 50%' },
      { track: 'Internal testing', release: '24 (1.3.0)', codes: '24', status: 'Sent' },
      { track: 'Wear OS internal testing', release: '1.3.0', codes: '1000024', status: 'Sent' },
      { track: 'custom-track', release: 'x', codes: '–', status: 'Draft' },
    ]);
  });
});

describe('table', () => {
  it('escapes pipes and says so when there are no rows', () => {
    expect(table([['a', 'A']], [{ a: 'x|y' }])).toEqual(['| A |', '| --- |', '| x\\|y |']);
    expect(table([['a', 'A']], [])).toEqual(['_none_']);
  });
});

describe('report', () => {
  it('leads with the newest App Store version and keeps going when one store fails', () => {
    const text = report({
      appStore: {
        versions: [{ version: '1.3.0', state: 'Waiting for review', created: '2026-12-15' }],
        builds: [],
      },
      play: { error: '401 on /token: the credentials were refused' },
    }).join('\n');
    expect(text).toContain('**1.3.0: Waiting for review**');
    expect(text).toContain('Could not ask Google Play: 401 on /token');
    expect(text).not.toContain('Publishing overview');
  });
  it('explains what the Play API cannot tell', () => {
    const text = report({
      appStore: { error: 'missing ASC_KEY_ID' },
      play: {
        tracks: [{ track: 'Production', release: '24', codes: '24', status: 'Sent' }],
        listing: { version: '1.2.3', updated: 'Nov 8, 2026' },
      },
    }).join('\n');
    expect(text).toContain('Could not ask App Store Connect: missing ASC_KEY_ID');
    expect(text).toContain('| Production | 24 | 24 | Sent |');
    expect(text).toContain('Publishing overview');
    expect(text).toContain('**Public listing: 1.2.3**, updated Nov 8, 2026');
  });
  it('says so when the Play page could not be read', () => {
    const text = report({ appStore: { error: 'x' }, play: { tracks: [], listing: null } }).join('\n');
    expect(text).toContain('Public listing: version not readable from the Play page.');
  });
});

describe('playListing', () => {
  it('reads the version and the date off the Play page', () => {
    const html = 'x,[[["1.3.0"]],y <div>Updated on</div><div class="xg1aie">Dec 18, 2026</div>';
    expect(playListing(html)).toEqual({ version: '1.3.0', updated: 'Dec 18, 2026' });
  });
  it('is null for a page without them', () => {
    expect(playListing('<html></html>')).toBeNull();
  });
});
