import data from '../../../release.json';

const release = data as {
  version: string;
  minimumMacOS: string;
  architecture: string;
  repository: string;
  dmg: { url: string | null; sha256: string | null };
};

export const version = release.version;
export const minimumMacOS = release.minimumMacOS.replace(/\.0$/, '');
export const architecture = release.architecture === 'arm64' ? 'Apple silicon' : release.architecture;
export const sourceUrl = release.repository;
export const dmgUrl: string | null = release.dmg.url;
export const sha256: string | null = release.dmg.sha256;

if ((dmgUrl || sha256) && (!dmgUrl?.startsWith('https://') || !sha256 || !/^[0-9a-f]{64}$/i.test(sha256))) {
  throw new Error('A public DMG requires an HTTPS download URL and SHA-256 checksum.');
}
