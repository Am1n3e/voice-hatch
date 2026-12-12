import data from '../../../release.json';

const release = data as {
  version: string;
  minimumMacOS: string;
  architecture: string;
  repository: string;
  dmg: { url: string | null; sha256: string | null; notarized: boolean };
};

export const version = release.version;
export const minimumMacOS = release.minimumMacOS.replace(/\.0$/, '');
export const architecture = release.architecture === 'arm64' ? 'Apple silicon' : release.architecture;
export const sourceUrl = release.repository;
export const releasesUrl = `${sourceUrl.replace(/\/$/, '')}/releases`;
export const dmgUrl: string | null = release.dmg.url;
export const sha256: string | null = release.dmg.sha256;
export const dmgNotarized = release.dmg.notarized;
export const dmgIsPreview = !!dmgUrl && !dmgNotarized;

if ((dmgUrl || sha256) && (!dmgUrl?.startsWith('https://') || !sha256 || !/^[0-9a-f]{64}$/i.test(sha256))) {
  throw new Error('A public DMG requires an HTTPS download URL and SHA-256 checksum.');
}
if (dmgUrl && typeof dmgNotarized !== 'boolean') {
  throw new Error('A public DMG must declare its notarization status.');
}
