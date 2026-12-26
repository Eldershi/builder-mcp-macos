import { strFromU8, unzipSync } from 'fflate';
import { classicEntries, classicLook } from './lighting-classic.js';

const palette = ['LIGHT_', 'AMBIENT_'].flatMap(group =>
  [...'MDEN'].flatMap(period => [...'RGBI'].map(channel => group + period + channel)));
const extraLights = ['BLOCKLIGHT_', 'MINLIGHT_'].flatMap(prefix => [...'RGBI'].map(c => prefix + c));
const supported = new Set([...palette, ...extraLights, 'sunPathRotation', 'SHADOW', 'shadowMapResolution',
  'EXPOSURE', 'VIBRANCE', 'BLOOM_STRENGTH', 'BLOOM_RADIUS', 'VIGNETTE_STRENGTH', 'TONEMAP_LOWER_CURVE',
  'TONEMAP_UPPER_CURVE', 'TONEMAP_WHITE_CURVE', 'TONEMAP_WHITE_PATH']);

function number(text) {
  if (!/^[+-]?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?$/.test(text)) return;
  const value = Number(text);
  if (Math.abs(value) <= 65536) return value;
}

// Read literal parameters only. GLSL statements, macros and includes never run.
function parameters(settings, overrides = '') {
  const values = Object.create(null);
  for (const line of settings.split(/\r?\n/)) {
    if (/^\s*\/\/\s*#define\s+SHADOW\b/.test(line)) { values.SHADOW = 0; continue; }
    const match = line.match(/^\s*#define\s+(\w+)(?:[ \t]+([^\s/]+))?\s*(?:\/\/|$)/) ??
      line.match(/^\s*const\s+(?:float|int)\s+(\w+)\s*=\s*([^\s;]+)\s*;/);
    if (!match) continue;
    const value = match[1] === 'SHADOW' && !match[2] ? 1 : number(match[2]);
    if (value !== undefined) values[match[1]] = value;
  }
  for (const line of overrides.split(/\r?\n/)) {
    const match = line.trim().match(/^(\w+)\s*=\s*(\S+)$/);
    if (!match || !Object.hasOwn(values, match[1])) continue;
    const value = match[2] === 'true' ? 1 : match[2] === 'false' ? 0 : number(match[2]);
    if (value !== undefined) values[match[1]] = value;
  }
  return values;
}

export function bslParameters(settings, overrides = '') {
  function select(values) {
    return Object.fromEntries(Object.entries(values).filter(([key]) => supported.has(key)));
  }
  const base = select(parameters(settings));
  if (palette.some(key => !Number.isFinite(base[key]))) throw new Error('这个光影包缺少 BSL 的分时段光色参数。');
  return { base, instance: overrides ? select(parameters(settings, overrides)) : {...base} };
}

const entries = new Set([
  ...classicEntries, 'shaders/lib/settings.glsl', 'shaders/settings.glsl', 'shaders/lib/common.glsl',
  'shaders/program/post/grade.glsl', 'shaders/shaders.properties',
  'shaders/lib/colors/lightAndAmbientColors.glsl', 'shaders/lib/colors/blocklightColors.glsl',
  'shaders/program/composite5.glsl', 'shaders/include/post_processing/tonemap_operators.glsl',
  'shaders/lib/light_colors.glsl', 'shaders/lib/lighting/shdSampleVar.glsl',
]);

function archiveReader(bytes) {
  if (bytes.length > 24 * 1024 * 1024) throw new Error('光影包超过 24 MB。');
  const selected = new Map();
  let count = 0, size = 0, root;
  const files = unzipSync(bytes, {filter: file => {
    if (++count > 8192) throw new Error('光影包内文件过多。');
    const parts = file.name.split('/');
    const index = parts.indexOf('shaders');
    if (index < 0 || parts[0] === '__MACOSX') return false;
    const key = parts.slice(index).join('/');
    if (!entries.has(key)) return false;
    const prefix = parts.slice(0, index).join('/');
    if (parts.some(p => !p || p === '..' || p === '.') || selected.has(key) || (root !== undefined && root !== prefix))
      throw new Error('请只选择一个光影包。');
    root = prefix;
    size += file.originalSize;
    if (!(file.originalSize > 0 && file.originalSize <= 1024 * 1024 && size <= 4 * 1024 * 1024) ||
        file.size > bytes.length || (file.compression === 0 && file.size !== file.originalSize))
      throw new Error('光影参数文件大小异常。');
    selected.set(key, file);
    return true;
  }});
  const texts = new Map();
  for (const [key, file] of selected) {
    if (files[file.name]?.length !== file.originalSize) throw new Error('光影包不完整。');
    texts.set(key, strFromU8(files[file.name]));
  }
  return key => texts.get(key) ?? '';
}

function scalar(text, key) {
  return number(text.match(new RegExp('\\b' + key + '\\s*=\\s*(?:vec3\\s*\\()?\\s*([-+.\\d]+)\\s*\\)?\\s*;'))?.[1]);
}

function color(text, key) {
  const match = text.match(new RegExp('\\b' + key + '\\s*=[^\\n;]*?vec3\\s*\\(([-+.\\d, \\t]+)\\)'));
  return match ? match[1].split(',').map(x => number(x.trim())) : [];
}

function temperature(kelvin) {
  const t = kelvin / 100;
  const rgb = [t <= 66 ? 255 : 329.699 * (t - 60) ** -.1332,
    t <= 66 ? 99.47 * Math.log(t) - 161.12 : 288.122 * (t - 60) ** -.07551,
    t >= 66 ? 255 : 138.52 * Math.log(Math.max(1, t - 10)) - 305.04];
  return rgb.map(c => Math.max(0, Math.min(1, c / 255)) ** 2.2);
}

// Match the numeric profiles in tools/metal/profiles.py. For packs without a sky
// palette, use the editor's neutral daylight, twilight and moonlight.
function numericLook(read, overrides) {
  const common = read('shaders/lib/common.glsl');
  const settings = read('shaders/lib/settings.glsl');
  const photon = read('shaders/settings.glsl');
  const p = parameters(common || settings || photon, overrides);
  const vector = prefix => [...'RGB'].map(c => p[prefix + c]);
  const lit = prefix => vector(prefix).map(c => c / 255 * p[prefix + 'I']);
  let id, name, tilt, lamp;
  let noon = [1.38,1.27,1.1], dawn = [1.6,.82,.45], dusk = [1.6,.69,.34], night = [.085,.124,.2];
  let sky = [.38,.49,.68], sunset = [.45,.35,.36], moon = [.038,.063,.12];
  let tone = [1,1,1,1], exposure = 1, glow = .11, whiteCurve = 0;
  if (common && [1, 4].includes(p.SHADER_STYLE)) {
    const rgb = read('shaders/lib/colors/lightAndAmbientColors.glsl');
    const lights = read('shaders/lib/colors/blocklightColors.glsl');
    const intensity = number(rgb.match(/\bnoonClearLightColor\s*=\s*vec3\([^)\n]+\)\s*\*\s*([\d.]+)/)?.[1]);
    tilt = p.SHADER_STYLE === 1 ? 0 : -40;
    const white = p.T_EXPOSURE !== undefined && p.TM_WHITE_CURVE !== undefined;
    const voxels = white && /rethinking[ _-]*voxels|\b(?:VOXEL_LIGHTING|VOXEL_VOLUME_SIZE|RV_\w+)\b/i
      .test(common + read('shaders/shaders.properties'));
    noon = color(rgb, 'noonClearLightColor').map(c => c * intensity);
    dawn = dusk = color(rgb, 'sunsetClearLightColor').map(c => c ** 2.5 * 5);
    night = color(rgb, 'nightClearLightColor').map(c => c * (voxels ? .6 : .54));
    moon = color(rgb, 'nightClearAmbientColor').map(c => c * (voxels ? 1.935 : 1.7415));
    lamp = color(lights, 'blocklightCol').map(c => c / .1775);
    glow = p.BLOOM_STRENGTH;
    id = voxels ? 8 : p.SHADER_STYLE === 1 ? 1 : 2;
    name = voxels ? 'Rethinking Voxels' : id === 1 ? 'Complementary Reimagined' : 'Complementary Unbound';
    if (white) {
      exposure = p.T_EXPOSURE;
      tone[0] = p.TM_WHITE_CURVE;
      whiteCurve = voxels ? 0 : 1;
    } else {
      const curve = read('shaders/program/composite5.glsl');
      exposure = p.TM_EXPOSURE;
      tone = [p.TM_CONTRAST, ...['d','midIn','midOut'].map(k => scalar(curve, k))];
    }
  } else if (photon && !common && !settings) {
    id = 4; name = 'Photon';
    tilt = p.sunPathRotation;
    lamp = vector('BLOCKLIGHT_');
    const curve = (read('shaders/include/post_processing/tonemap_operators.glsl') || read('shaders/program/post/grade.glsl'))
      .match(/\bvec3\s+tonemap_lottes\s*\([^)]*\)\s*\{([^}]*)\}/)?.[1] ?? '';
    tone = ['a','d','mid_in','mid_out'].map(k => scalar(curve, k));
  } else if (common && p.SUN_ANGLE_OVERWORLD !== undefined) {
    id = 5; name = 'Solas';
    tilt = p.SUN_ANGLE_OVERWORLD;
    [noon,dawn,dusk,night] = ['D','SR','SS','N'].map(x => lit('LIGHT_' + x));
    [sky,sunset,moon] = ['D','SS','N'].map(x => lit('AMBIENT_' + x));
    lamp = lit('BLOCKLIGHT_');
    tone = ['HIGHLIGHTS','SHADOWS','CONTRAST','WHITE_THRESHOLD'].map(k => p['TONEMAP_' + k]);
    exposure = p.TONEMAP_BRIGHTNESS * .45;
    glow = .16 * p.BLOOM_STRENGTH_OVERWORLD;
  } else if (settings && p.Sun_temp > 0 && p.Moon_temp > 0) {
    id = 6; name = 'Bliss';
    tilt = p.sunPathRotation;
    lamp = vector('TORCH_');
    noon = temperature(p.Sun_temp).map(c => c * 1.65);
    night = temperature(p.Moon_temp).map(c => c * .16);
    glow = .13 * p.BLOOM_STRENGTH;
    exposure = p.EXPOSURE_MULTIPLIER;
  } else if (settings && read('shaders/lib/light_colors.glsl')) {
    id = 9; name = 'Mellow';
    tilt = p.SUN_PATH_ROTATION;
    const colors = read('shaders/lib/light_colors.glsl').split(/#if\s+COLOR_SCHEME\s*==\s*1\b/)[1] ?? '';
    const light = prefix => ['RED','GREEN','BLUE'].map(channel =>
      number(colors.match(new RegExp('\\bf_' + prefix + '_' + channel + '\\s*=\\s*max_const\\(\\s*([.\\d]+)'))?.[1]));
    [noon,dawn,dusk,lamp] = ['NOON','SUNRISE','SUNSET','LM'].map(light);
    night = light('MOON').map(c => c * .28);
    tone[0] = p.VIBRANCE;
    glow = .2 * p.BLOOM_STRENGTH;
    exposure = p.EXPOSURE;
  } else if (settings && read('shaders/lib/lighting/shdSampleVar.glsl')) {
    id = 10; name = 'Super Duper Vanilla';
    tilt = scalar(read('shaders/lib/lighting/shdSampleVar.glsl'), 'sunPathRotation');
    lamp = lit('BLOCKLIGHT_');
    tone = [p.WHITE_POINT, p.SHOULDER_STRENGTH, p.SATURATION, p.CONTRAST];
    exposure = p.EXPOSURE;
    glow = .08 * p.BLOOM_STRENGTH;
  } else return null;
  const colors = [noon,dawn,dusk,night,sky,sunset,moon,lamp].map(c => [...c,0]);
  colors.push(tone, [exposure,glow,whiteCurve,0]);
  return {id, name, version:'', detail:'光色与色调参数', tilt, colors};
}

export function readBSLArchive(bytes, overrides = '') {
  const read = archiveReader(bytes);
  const look = classicLook(read, overrides) ?? numericLook(read, overrides);
  if (!look) return bslParameters(read('shaders/lib/settings.glsl'), overrides);
  const {id, colors, tilt} = look;
  const tone = colors[8];
  if (!(Math.abs(tilt) <= 90) || colors.length !== 10 ||
      !colors.every(row => row.length === 4 && row.every(x => x >= 0 && x <= 64)) ||
      !(tone[0] > 0) || ([1,2,4].includes(id) && !(tone[1] > 0 && tone[2] > 0 && tone[2] < 8 && tone[3] > 0)) ||
      (id === 5 && tone[3] <= 0) || (id === 10 && tone[1] >= 1))
    throw new Error('光影参数不完整或超出范围。');
  return {look};
}
