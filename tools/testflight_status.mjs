// Report Apple status or fill missing text in the App Store draft.
import { createPrivateKey, sign } from 'node:crypto';
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';

const buildNumber = process.env.NN_STATUS_BUILD;
const checkICloud = process.env.NN_STATUS_ICLOUD === 'true';
const uploadScreenshots = process.env.NN_UPLOAD_STORE_SCREENSHOTS === 'true';
const prepareStoreDraft = process.env.NN_PREPARE_STORE_DRAFT === 'true' || uploadScreenshots;
if (checkICloud && prepareStoreDraft) throw new Error('Choose a single Apple operation');
if (!checkICloud && !prepareStoreDraft && !/^\d{1,10}$/.test(buildNumber ?? '')) throw new Error('A numeric build number is required');
for (const key of ['NN_ASC_KEY_BASE64', 'NN_ASC_KEY_ID', 'NN_ASC_ISSUER_ID']) {
  if (!process.env[key]) throw new Error(`Missing ${key}`);
}
const encode = value => Buffer.from(JSON.stringify(value)).toString('base64url');
const now = Math.floor(Date.now() / 1000);
const header = encode({ alg: 'ES256', kid: process.env.NN_ASC_KEY_ID, typ: 'JWT' });
const payload = encode({ iss: process.env.NN_ASC_ISSUER_ID, iat: now - 30, exp: now + 600, aud: 'appstoreconnect-v1' });
const input = `${header}.${payload}`;
const key = createPrivateKey(Buffer.from(process.env.NN_ASC_KEY_BASE64, 'base64'));
const signature = sign('sha256', Buffer.from(input), { key, dsaEncoding: 'ieee-p1363' }).toString('base64url');
const token = `${input}.${signature}`;
async function request(path, params = {}, update, method = update ? 'PATCH' : 'GET') {
  const url = new URL(`https://api.appstoreconnect.apple.com/v1/${path}`);
  url.search = new URLSearchParams(params).toString();
  const headers = { Authorization: `Bearer ${token}` };
  if (update) headers['Content-Type'] = 'application/json';
  const response = await fetch(url, {
    method, headers,
    body: update ? JSON.stringify(update) : undefined, signal: AbortSignal.timeout(30000)
  });
  const body = await response.json();
  if (!response.ok) throw new Error(`${path}: HTTP ${response.status}: ${JSON.stringify(body.errors?.map(e => ({ code: e.code, detail: e.detail })))}`);
  return body;
}
const get = (path, params) => request(path, params);

function saveReport(report) {
  mkdirSync('.verification', { recursive: true });
  writeFileSync('.verification/testflight-status.json', JSON.stringify(report, null, 2));
  console.log(JSON.stringify(report, null, 2));
}

if (prepareStoreDraft) {
  const apps = await get('apps', { 'filter[bundleId]': 'com.lorenzominichilli.neuralnotes' });
  if (apps.data.length !== 1) throw new Error('Expected exactly one NeuralNotes app');
  const versions = await get(`apps/${apps.data[0].id}/appStoreVersions`, { 'filter[platform]': 'IOS', limit: '50' });
  const stateOf = version => version.attributes.appVersionState ?? version.attributes.appStoreState;
  const exact = versions.data.filter(({ attributes }) => attributes.versionString === '1.0.0');
  const initialDrafts = versions.data.filter(version =>
    ['1.0', '1'].includes(version.attributes.versionString) && stateOf(version) === 'PREPARE_FOR_SUBMISSION');
  const candidates = exact.length ? exact : initialDrafts;
  const report = { checkedAt: new Date().toISOString(), version: '1.0.0', locale: 'it',
    state: null, blocked: null, updated: [], existing: [],
    versions: versions.data.map(version => ({ version: version.attributes.versionString, state: stateOf(version) })) };
  if (candidates.length !== 1) {
    report.blocked = 'No unique editable App Store draft for the first version';
  } else {
    const version = candidates[0];
    report.version = version.attributes.versionString;
    report.state = stateOf(version);
    if (report.state !== 'PREPARE_FOR_SUBMISSION') {
      report.blocked = 'Version is outside the editable preparation state';
    } else {
      const localizations = await get(`appStoreVersions/${version.id}/appStoreVersionLocalizations`);
      const italian = localizations.data.filter(entry => ['it', 'it-IT'].includes(entry.attributes.locale));
      if (italian.length !== 1) {
        report.blocked = 'Expected a single Italian localization';
      } else {
        const draft = italian[0];
        const markdown = readFileSync('release/APP_STORE_IT.md', 'utf8');
        const proposed = {
          description: markdown.match(/### Descrizione\s*\r?\n([\s\S]*?)\r?\n### Testo promozionale/)?.[1].trim(),
          promotionalText: markdown.match(/### Testo promozionale\s*\r?\n([\s\S]*?)\r?\n## Screenshot iPad/)?.[1].trim(),
          keywords: markdown.match(/^\| Parole chiave \| (.+) \|\r?$/m)?.[1].trim(),
          supportUrl: markdown.match(/^\| URL di assistenza \| (https:\/\/[^\s]+) \|\r?$/m)?.[1],
        };
        if (!proposed.description || proposed.description.length > 4000 ||
            !proposed.promotionalText || proposed.promotionalText.length > 170 ||
            !proposed.keywords || Buffer.byteLength(proposed.keywords) > 100) {
          throw new Error('Invalid Italian App Store metadata source');
        }
        const attributes = Object.fromEntries(Object.entries(proposed).filter(([field]) => !draft.attributes[field]?.trim()));
        report.existing = Object.keys(proposed).filter(field => !(field in attributes));
        if (Object.keys(attributes).length) {
          const path = `appStoreVersionLocalizations/${draft.id}`;
          await request(path, {}, { data: { id: draft.id, type: 'appStoreVersionLocalizations', attributes } });
          const readback = await get(path);
          for (const [field, value] of Object.entries(attributes)) {
            if (readback.data.attributes[field] !== value) throw new Error(`Store draft readback mismatch for ${field}`);
          }
          report.updated = Object.keys(attributes);
        }
        if (uploadScreenshots) {
          const { uploadIPadScreenshots } = await import('./app_store_screenshots.mjs');
          report.screenshots = await uploadIPadScreenshots(apps.data[0].id, draft.id, {
            get,
            create: (path, data) => request(path, {}, { data }, 'POST'),
            update: (path, data) => request(path, {}, { data }),
          });
        }
      }
    }
  }
  saveReport(report);
  if (report.blocked) process.exitCode = 1;
} else if (checkICloud) {
  const bundleID = 'com.lorenzominichilli.neuralnotes';
  const identifiers = await get('bundleIds', { 'filter[identifier]': bundleID });
  if (identifiers.data.length !== 1) throw new Error('Expected exactly one NeuralNotes bundle ID');
  const capabilities = await get(`bundleIds/${identifiers.data[0].id}/bundleIdCapabilities`);
  const relevant = capabilities.data.map(capability => capability.attributes).filter(attributes =>
    ['ICLOUD', 'SIGN_IN_WITH_APPLE', 'APPLE_ID_AUTH'].includes(attributes.capabilityType));
  const report = { checkedAt: new Date().toISOString(), bundleID, capabilities: relevant };
  saveReport(report);
} else {
  const apps = await get('apps', { 'filter[bundleId]': 'com.lorenzominichilli.neuralnotes' });
  if (apps.data.length !== 1) throw new Error('Expected exactly one NeuralNotes app');
  const app = apps.data[0];
  const builds = await get('builds', { 'filter[app]': app.id, 'filter[version]': buildNumber, include: 'preReleaseVersion,buildBetaDetail', limit: '200' });
  const groups = await get('betaGroups', { 'filter[app]': app.id, limit: '200' });
  const report = { checkedAt: new Date().toISOString(), app: { id: app.id, name: app.attributes.name, bundleId: app.attributes.bundleId }, buildNumber, builds: [], groups: [] };
  const uploads = await get(`apps/${app.id}/buildUploads`, {
    'filter[cfBundleVersion]': buildNumber, 'filter[platform]': 'IOS',
    'fields[buildUploads]': 'cfBundleShortVersionString,cfBundleVersion,uploadedDate,state', limit: '200'
  });
  report.uploads = uploads.data.map(upload => upload.attributes);
  for (const build of builds.data) {
    const related = name => builds.included?.find(v => v.id === build.relationships[name]?.data?.id && v.type === build.relationships[name]?.data?.type)?.attributes;
    report.builds.push({ id: build.id, ...build.attributes, preReleaseVersion: related('preReleaseVersion'), betaDetail: related('buildBetaDetail') });
  }
  for (const group of groups.data) {
    const linked = await get(`betaGroups/${group.id}/builds`, { limit: '200' });
    report.groups.push({ id: group.id, name: group.attributes.name, isInternalGroup: group.attributes.isInternalGroup, hasAccessToAllBuilds: group.attributes.hasAccessToAllBuilds, matchingBuildIDs: linked.data.filter(b => b.attributes.version === buildNumber).map(b => b.id), moreBuilds: Boolean(linked.links?.next) });
  }
  saveReport(report);
}
