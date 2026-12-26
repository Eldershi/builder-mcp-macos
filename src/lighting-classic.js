// Local pack data only. Never load a shader, follow includes, or evaluate expressions.
export const classicEntries = [
  'shaders/lib/config.glsl', 'shaders/lib/color_utils.glsl',
  'shaders/shaders.settings', 'shaders/gbuffers_textured.fsh', 'shaders/gbuffers_textured.vsh',
];

function scalar(text) {
  if (!text || text.length > 32 || !/^[+-]?(?:\d+(?:\.\d*)?|\.\d+)[fF]?$/.test(text)) return NaN;
  return Number(text.replace(/[fF]$/, ''));
}

function parameters(text, overrides) {
  const result = new Map();
  for (const line of text.split('\n')) {
    const pair = line.trim().match(/^#define\s+(\w+)\s+(\S+)$/) ??
      line.trim().match(/^const\s+float\s+(\w+)\s*=\s*([^;\s]+)\s*;$/);
    if (pair) result.set(pair[1], scalar(pair[2]));
  }
  for (const line of overrides.split('\n')) {
    const option = line.trim().match(/^(\w+)\s*=\s*(\S+)$/);
    if (!option || !result.has(option[1])) continue;
    const value = scalar(option[2]);
    if (Number.isFinite(value)) result.set(option[1], value);
  }
  return key => result.get(key);
}

function profile(id, name, detail, tilt, rows) {
  if (!Number.isFinite(tilt) || Math.abs(tilt) > 90 ||
      rows.some(row => row.length !== 3 || row.some(x => !Number.isFinite(x) || x < 0 || x > 16))) return null;
  const colors = rows.map(rgb => [...rgb, 0]);
  colors.push([1.6, 0.977, 0.18, 0.267], [1, id === 24 ? 0 : 0.12, 0, 0]);
  return {id, name, version: '', detail, tilt, colors};
}

function makeup(config, palette, overrides) {
  const option = parameters(config, overrides);
  const scheme = option('COLOR_SCHEME'), temperature = option('BLOCKLIGHT_TEMP');
  const night = option('NIGHT_BRIGHT');
  if (!Number.isInteger(scheme) || !Number.isInteger(temperature) || !(night >= 0 && night <= 2)) return null;
  const table = new Map();
  let selected = false, group;
  for (const line of palette.split('\n')) {
    const s = line.trim();
    if (/^#(?:if|elif|else|endif)\b/.test(s)) {
      const branch = s.match(/^#(?:if|elif)\s+(COLOR_SCHEME|BLOCKLIGHT_TEMP)\s*==\s*(\d+)$/);
      selected = branch ? option(branch[1]) === Number(branch[2]) :
        s === '#else' && group === 'BLOCKLIGHT_TEMP' && temperature === 4;
      group = branch?.[1];
      continue;
    }
    if (!selected) continue;
    const color = s.match(/^#define\s+(\w+)\s+vec3\s*\(([^()]+)\)\s*(\*\s*NIGHT_BRIGHT_PHASE)?$/);
    if (!color) continue;
    const rgb = color[2].split(',').map((component, index) => {
      const channel = component.trim();
      const value = scheme === 99 && channel === color[1] + '_' + 'RGB'[index] ? option(channel) : scalar(channel);
      return value * (color[3] ? 2 * night : 1);
    });
    table.set(color[1], rgb);
  }
  const get = key => table.get(key) ?? [];
  const sunset = get('LIGHT_SUNSET_COLOR');
  return profile(23, 'MakeUp Ultra Fast', '分时段光色、天空与方块光', option('sunPathRotation'), [
    get('LIGHT_DAY_COLOR'), sunset, sunset, get('LIGHT_NIGHT_COLOR'),
    get('ZENITH_DAY_COLOR'), get('ZENITH_SUNSET_COLOR'), get('ZENITH_NIGHT_COLOR'),
    get('CANDLE_BASELIGHT').map(c => 4 * c),
  ]);
}

function sildur(settings, fragment, vertex, overrides) {
  const option = parameters(settings, overrides);
  const angle = vertex.match(/\bNdotLight\s*=\s*clamp\s*\([^;\n]{1,192}?\*\s*([\d.]+)\s*-\s*([\d.]+)\s*,/);
  const unshaded = fragment.match(/\bNdotLight\s*\)\s*\*\s*([\d.]+)\s*;/);
  const emission = fragment.match(/\bemissiveLight\s*=\s*clamp\s*\(\s*vec3\s*\(\s*([\d.]+)\s*\)/);
  if (!angle || !unshaded || !emission) return null;
  const shadows = overrides.match(/^\s*Shadows\s*=\s*(true|false)\s*$/m)?.[1];
  const gain = (shadows ? shadows === 'true' : /^\s*#define\s+Shadows\b/m.test(settings))
    ? option('slight') : scalar(unshaded[1]);
  const direct = gain * (scalar(angle[1]) - scalar(angle[2]));
  const lamp = [...'RGB'].map(c => option('emissive_' + c) * scalar(emission[1]) / 3);
  // The game lightmap is unavailable. Approximate sky colours in the editor's linear space.
  const tint = (rgb, intensity) => rgb.map(c => c * intensity);
  const sky = [1, 1, 1], dusk = [1, 0.78, 0.6], moon = [0.09, 0.12, 0.19];
  return profile(24, "Sildur's Enhanced Default", '方向光、近似天光与自发光', option('sunPathRotation'), [
    tint(sky, direct), tint(dusk, direct), tint(dusk, direct), tint(moon, direct),
    tint(sky, gain), tint(dusk, gain), tint(moon, gain), lamp,
  ]);
}

export function classicLook(read, overrides = '') {
  const text = index => (read(classicEntries[index]) || '').replace(/\/\/[^\n\r]*|\/\*[\s\S]*?(?:\*\/|$)/g, ' ');
  const config = text(0);
  if (config && /#define\s+COLOR_SCHEME\b/.test(config)) return makeup(config, text(1), overrides);
  const settings = text(2);
  return settings ? sildur(settings, text(3), text(4), overrides) : null;
}
