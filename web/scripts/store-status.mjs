// SPDX-License-Identifier: AGPL-3.0-only
//
// Where each Velorki release stands in the stores, read-only: the App Store
// versions with their review state and the newest TestFlight builds, and
// every Google Play track with its releases. Run by
// .github/workflows/store-status.yml, where the keys are:
//
//   ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_P8_BASE64   App Store Connect API key
//   PLAY_SERVICE_ACCOUNT_JSON                       Google Play service account
//
//   node scripts/store-status.mjs
//
// Nothing is changed in either store: the Play side opens an edit to read
// the tracks and deletes it again. A store whose key is missing or refused is
// reported as such, the other one still is, and the exit code is then 1. It
// never prints a key or a token. With $GITHUB_STEP_SUMMARY set it also writes
// the report there.

import { appendFileSync } from 'node:fs';
import { StoreError, ascSession, playSession } from './prices-api.mjs';
import { APP_STORE_APP_ID } from './prices-lib.mjs';
import { appStoreVersionRows, playTrackRows, report, testFlightRows } from './store-status-lib.mjs';

const ASC_FORBIDDEN =
  'the App Store Connect API key may not read this app; it needs a role with access to it ' +
  '(App Manager, Developer or Admin) under Users and Access → Integrations';
const PLAY_FORBIDDEN =
  'the service account may not read this app; in Play Console → Users and permissions it needs ' +
  '"View app information (read-only)" for this app';

const reason = (error) => {
  if (error instanceof StoreError) return error.message;
  throw error;
};

async function appStore() {
  try {
    const get = ascSession(ASC_FORBIDDEN);
    const versions = await get(
      `/v1/apps/${APP_STORE_APP_ID}/appStoreVersions?filter[platform]=IOS&limit=5` +
        '&fields[appStoreVersions]=versionString,appStoreState,appVersionState,createdDate',
    );
    const builds = await get(
      `/v1/builds?filter[app]=${APP_STORE_APP_ID}&sort=-uploadedDate&limit=5` +
        '&fields[builds]=version,uploadedDate,processingState,preReleaseVersion' +
        '&include=preReleaseVersion&fields[preReleaseVersions]=version',
    );
    return { versions: appStoreVersionRows(versions), builds: testFlightRows(builds) };
  } catch (error) {
    return { error: reason(error) };
  }
}

async function play() {
  try {
    const call = await playSession();
    const edit = await call('POST', '/edits', {}, PLAY_FORBIDDEN);
    try {
      return { tracks: playTrackRows(await call('GET', `/edits/${edit.id}/tracks`, undefined, PLAY_FORBIDDEN)) };
    } finally {
      // An edit nobody commits expires by itself; deleting it is tidier.
      await call('DELETE', `/edits/${edit.id}`, undefined, PLAY_FORBIDDEN).catch(() => {});
    }
  } catch (error) {
    return { error: reason(error) };
  }
}

const [appStoreResult, playResult] = await Promise.all([appStore(), play()]);
const lines = report({ appStore: appStoreResult, play: playResult });
console.log(lines.join('\n'));
if (process.env.GITHUB_STEP_SUMMARY) appendFileSync(process.env.GITHUB_STEP_SUMMARY, `${lines.join('\n')}\n`);
for (const [store, result] of [
  ['App Store Connect', appStoreResult],
  ['Google Play', playResult],
]) {
  if (result.error) console.error(`::error::store-status: ${store}: ${result.error}`);
}
if (appStoreResult.error || playResult.error) process.exit(1);
