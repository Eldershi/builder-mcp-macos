import { strFromU8, unzipSync } from 'fflate';

const channels = [...['LIGHT', 'AMBIENT'].flatMap(group =>
  [...'MDEN'].flatMap(period => [...'RGBI'].map(channel => group + '_' + period + channel))),
  'sunPathRotation', 'SHADOW', 'shadowMapResolution'];
const supported = new Set(channels);

export function bslParameters(settings, overrides = '') {
  const values = {};
  for (const line of settings.split(/\r?\n/)) {
    const define = line.match(/^\s*(\/\/\s*)?#define\s+(\w+)(?:\s+([-+.\d]+))?(?=\s|$)/);
    const constant = line.match(/^\s*const\s+(?:float|int)\s+(\w+)\s*=\s*([-+.\d]+)\s*;/);
    if (define && supported.has(define[2])) {
      if (define[2] === 'SHADOW') values.SHADOW = define[1] ? 0 : 1;
      else if (!define[1] && define[3] !== undefined) values[define[2]] = Number(define[3]);
    } else if (constant && supported.has(constant[1])) values[constant[1]] = Number(constant[2]);
  }
  if (channels.filter(k => k.startsWith('LIGHT_') || k.startsWith('AMBIENT_')).some(k => !Number.isFinite(values[k]))) {
    throw new Error('这个光影包缺少 BSL 的分时段光色参数。');
  }
  const base = { ...values };
  for (const line of overrides.split(/\r?\n/)) {
    const match = line.trim().match(/^(\w+)\s*=\s*(true|false|[-+.\d]+)$/);
    if (!match || !supported.has(match[1])) continue;
    const n = match[2] === 'true' ? 1 : match[2] === 'false' ? 0 : Number(match[2]);
    if (Number.isFinite(n)) values[match[1]] = n;
  }
  return { base, instance: values };
}

export function readBSLArchive(bytes, overrides) {
  const entry = 'shaders/lib/settings.glsl';
  const contents = unzipSync(bytes, {filter:file =>
    file.name === entry && file.originalSize > 0 && file.originalSize <= 1024 * 1024});
  if (!contents[entry]) throw new Error('请选择包含 BSL 光照参数的光影包。');
  return bslParameters(strFromU8(contents[entry]), overrides);
}
