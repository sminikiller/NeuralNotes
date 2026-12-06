import { createHash } from 'node:crypto';
import { readdirSync, readFileSync } from 'node:fs';
import { setTimeout as delay } from 'node:timers/promises';

const category = 'APP_SCREENSHOTS_AND_PREVIEWS';
const placementType = 'APP_SCREENSHOT';
const imageType = 'appAssetLibraryImages';
const placementTypeName = 'appAssetLibraryPlacements';
const relationship = (type, id) => ({ data: { type, id } });

export async function uploadIPadScreenshots(appID, localizationID, { get, create, update }) {
  const folder = 'release/screenshots';
  const files = readdirSync(folder).filter(name => /^\d{2}-[a-z-]+\.png$/.test(name)).sort();
  if (!files.length || files.length > 10) throw new Error('Provide between one and ten numbered iPad screenshots');
  const screenshots = files.map(fileName => {
    const data = readFileSync(`${folder}/${fileName}`);
    const size = [data.readUInt32BE(16), data.readUInt32BE(20)].join('x');
    if (data.subarray(0, 8).toString('hex') !== '89504e470d0a1a0a' ||
        !['2064x2752', '2752x2064'].includes(size) || data[25] !== 2) {
      throw new Error(`${fileName} must be an opaque RGB PNG from the 13-inch iPad simulator`);
    }
    const digest = createHash('sha256').update(data).digest('hex').slice(0, 12);
    return { fileName, data, size, referenceName: `NeuralNotes ${fileName} ${digest}` };
  });

  const { data: library } = await get(`apps/${appID}/assetLibrary`);
  const { data: catalog } = await get('appAssetLibraryRefData', {
    'filter[placementTypes]': placementType, 'filter[features]': 'APP_STORE_VERSIONS',
    'fields[appAssetLibraryRefData]': 'features,placementProfileGroups,placementTypes,imageSpecs',
  });
  const reference = catalog[0]?.attributes;
  const groups = reference?.placementProfileGroups.filter(group =>
    group.platform === 'IPAD_APP_STORE' && group.displayClassId === 'IPAD_13_DISPLAY') ?? [];
  const group = groups.length === 1 ? groups[0].placementProfileGroupId : null;
  if (!library?.id || !group) throw new Error('Could not identify the App Store 13-inch iPad placement group');
  const policy = reference.features.find(feature => feature.featureId === 'APP_STORE_VERSIONS')
    ?.placementPolicies.find(item => item.placementType === placementType);
  const maximum = policy?.groupLimits.find(limit => limit.groupIds.includes(group))?.maxCount;
  const type = reference.placementTypes.find(item => item.placementTypeId === placementType);
  const acceptedSpecs = type?.specMappings.find(mapping => mapping.placementGroupId === group)?.specs ?? [];
  if (!maximum || !acceptedSpecs.length) throw new Error('Could not read the App Store iPad screenshot limits');
  for (const screenshot of screenshots) {
    const [width, height] = screenshot.size.split('x').map(Number);
    if (!reference.imageSpecs.some(spec => acceptedSpecs.includes(spec.specId) &&
      spec.dimensions.minWidth <= width && width <= spec.dimensions.maxWidth &&
      spec.dimensions.minHeight <= height && height <= spec.dimensions.maxHeight &&
      spec.mimeTypes.includes('image/png') && screenshot.data.length <= spec.maxFileSize)) {
      throw new Error(`The App Store specification does not accept ${screenshot.fileName}`);
    }
  }

  const placementsPath = `appStoreVersionLocalizations/${localizationID}/placements`;
  const filter = { 'filter[placementType]': placementType, 'filter[placementGroup]': group, include: 'image', limit: '50' };
  const { data: existing } = await get(placementsPath, filter);
  const expected = new Map();
  for (const screenshot of screenshots) {
    const { data: matching } = await get(`appAssetLibraries/${library.id}/images`, {
      'filter[referenceName]': screenshot.referenceName,
    });
    if (matching.length > 1) throw new Error(`Multiple assets match ${screenshot.fileName}`);
    const [image] = matching;
    expected.set(screenshot, image);
  }
  const additions = [...expected.values()].filter(image =>
    !image || !existing.some(placement => placement.relationships?.image?.data?.id === image.id));
  if (existing.length + additions.length > maximum) throw new Error('The iPad screenshot group has insufficient free slots');

  for (const [screenshot, prior] of expected) {
    const image = prior ?? (await create(imageType, {
      type: imageType,
      attributes: { fileName: screenshot.fileName, fileSize: screenshot.data.length, category, referenceName: screenshot.referenceName },
      relationships: { assetLibrary: relationship('appAssetLibraries', library.id) },
    })).data;
    if (image.attributes.fileSize !== screenshot.data.length) throw new Error(`Unexpected size for ${screenshot.fileName}`);
    if (image.attributes.state === 'AWAITING_UPLOAD') {
      const operations = image.attributes.uploadOperations;
      if (!operations?.length) throw new Error(`Missing upload instructions for ${screenshot.fileName}`);
      for (const operation of operations) {
        const url = new URL(operation.url);
        const end = operation.offset + operation.length;
        if (url.protocol !== 'https:' || operation.method !== 'PUT' || operation.offset < 0 ||
            operation.length < 1 || end > screenshot.data.length) {
          throw new Error(`Invalid upload operation for ${screenshot.fileName}`);
        }
        const headers = Object.fromEntries(operation.requestHeaders.map(({ name, value }) => [name, value]));
        const result = await fetch(url, { method: 'PUT', headers, redirect: 'error',
          body: screenshot.data.subarray(operation.offset, end), signal: AbortSignal.timeout(30000) });
        if (!result.ok) throw new Error(`Screenshot upload failed for ${screenshot.fileName}: HTTP ${result.status}`);
      }
      await update(`${imageType}/${image.id}`, { id: image.id, type: imageType, attributes: { uploaded: true } });
    }

    let confirmed;
    for (let attempt = 0; attempt < 20; attempt++) {
      const { data: asset } = await get(`${imageType}/${image.id}`);
      if (['COMPLETE', 'PREPARE_FOR_SUBMISSION', 'APPROVED'].includes(asset.attributes.state)) {
        confirmed = asset;
        break;
      }
      if (['FAILED', 'REJECTED', 'ARCHIVED'].includes(asset.attributes.state)) break;
      await delay(2000);
    }
    const size = confirmed?.attributes.imageAsset;
    if (!size || `${size.width}x${size.height}` !== screenshot.size) {
      throw new Error(`Apple did not validate the dimensions of ${screenshot.fileName}`);
    }
    if (!existing.some(placement => placement.relationships?.image?.data?.id === image.id)) {
      await create(placementTypeName, {
        type: placementTypeName, attributes: { placementType, placementGroup: group },
        relationships: { image: relationship(imageType, image.id),
          appStoreVersionLocalization: relationship('appStoreVersionLocalizations', localizationID) },
      });
    }
    expected.set(screenshot, confirmed);
  }

  const { data: confirmedPlacements } = await get(placementsPath, filter);
  for (const image of expected.values()) {
    if (!confirmedPlacements.some(placement => placement.relationships?.image?.data?.id === image.id)) {
      throw new Error('Apple screenshot placement readback failed');
    }
  }
  return screenshots.map(({ fileName, size }) => ({ fileName, size }));
}
