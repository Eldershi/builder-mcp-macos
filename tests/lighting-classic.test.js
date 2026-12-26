import assert from 'node:assert/strict';
import {test} from 'node:test';
import {classicEntries, classicLook} from '../src/lighting-classic.js';

const readFrom = files => entry => files[entry] || '';
const [config, palette, settings, fragment, vertex] = classicEntries;
const makeup = {
  [config]: [
    '#define COLOR_SCHEME 2',
    '#define BLOCKLIGHT_TEMP 0',
    '#define NIGHT_BRIGHT 0.25',
    'const float sunPathRotation = -12.5;',
  ].join('\r\n'),
  [palette]: [
    '#if COLOR_SCHEME == 2',
    ...['LIGHT', 'ZENITH'].flatMap(group => [
      '#define ' + group + '_DAY_COLOR vec3(.75, .5, .25)',
      '#define ' + group + '_SUNSET_COLOR vec3(.5, .25, .125)',
      '#define ' + group + '_NIGHT_COLOR vec3(.25, .125, .0625) * NIGHT_BRIGHT_PHASE',
    ]),
    '#elif COLOR_SCHEME == 3',
    '#define LIGHT_DAY_COLOR vec3(1, 0, 0)',
    '#endif',
    '#if BLOCKLIGHT_TEMP == 0',
    '#define CANDLE_BASELIGHT vec3(.25, .125, .0625)',
    '#else',
    '#define CANDLE_BASELIGHT vec3(.25, .25, .25)',
    '#endif',
  ].join('\n'),
};
const sildur = {
  [settings]: [
    '#define Shadows', '#define slight .75', 'const float sunPathRotation = 5.0f;',
    '#define emissive_R 2', '#define emissive_G 1', '#define emissive_B .5',
  ].join('\n'),
  [fragment]: 'sample = (base + NdotLight) * 0.5;\nemissiveLight = clamp(vec3(1.5),a,b);',
  [vertex]: 'NdotLight = clamp(light * 1.25 - 0.25, 0, 1);',
};

test('MakeUp extracts only the active colour scheme and combines numeric overrides', () => {
  const read = readFrom(makeup);
  const base = classicLook(read);
  assert.equal(base.id, 23);
  assert.equal(base.version, '');
  assert.equal(base.tilt, -12.5);
  assert.deepEqual(base.colors[0], [.75, .5, .25, 0]);
  assert.deepEqual(base.colors[3], [.125, .0625, .03125, 0]);
  assert.deepEqual(base.colors[7], [1, .5, .25, 0]);
  assert.deepEqual(base.colors[8], [1.6, .977, .18, .267]);
  assert.deepEqual(base.colors[9], [1, .12, 0, 0]);
  const adjusted = classicLook(read, 'BLOCKLIGHT_TEMP=4\nNIGHT_BRIGHT=0.5\nsunPathRotation=22');
  assert.equal(adjusted.tilt, 22);
  assert.deepEqual(adjusted.colors[7], [1, 1, 1, 0]);
  assert.deepEqual(adjusted.colors[3], [.25, .125, .0625, 0]);
});

test('Sildur uses separate light levels for shadows and no shadows, without bloom', () => {
  const read = readFrom(sildur);
  const base = classicLook(read);
  assert.equal(base.id, 24);
  assert.equal(base.tilt, 5);
  assert.deepEqual(base.colors[0], [.75, .75, .75, 0]);
  assert.deepEqual(base.colors[7], [1, .5, .25, 0]);
  assert.deepEqual(base.colors[9], [1, 0, 0, 0]);
  assert.deepEqual(classicLook(read, 'Shadows=false').colors[0], [.5, .5, .5, 0]);
  for (const pack of [base, classicLook(readFrom(makeup))]) {
    assert.equal(pack.colors.length, 10);
    assert.ok(pack.colors.every(row => row.length === 4 && row.every(Number.isFinite)));
  }
});

test('unrecognized, incomplete, nonliteral or out-of-range pack data never produces a profile', () => {
  assert.equal(classicLook(readFrom({})), null);
  assert.equal(classicLook(readFrom({...sildur, [vertex]: '/* ' + sildur[vertex] + ' */'})), null);
  assert.equal(classicLook(readFrom({...makeup, [palette]: makeup[palette].replace('.75', 'compute()')})), null);
  assert.equal(classicLook(readFrom(makeup), 'COLOR_SCHEME=3'), null);
  assert.equal(classicLook(readFrom(sildur), 'sunPathRotation=500'), null);
  assert.equal(classicLook(readFrom(sildur), 'emissive_R=-1'), null);
});
