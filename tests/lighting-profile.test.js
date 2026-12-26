import assert from 'node:assert/strict';
import {test} from 'node:test';
import {strToU8, zipSync} from 'fflate';
import {readBSLArchive} from '../src/lighting-profile.js';

const colors = ['LIGHT','AMBIENT'].flatMap(group =>
  [...'MDEN'].flatMap(period => [...'RGBI'].map(channel =>
    '#define ' + group + '_' + period + channel + ' ' + (channel==='I' ? '1.20' : '196')))).join('\n');

test('BSL import keeps the pack palette separate from its instance overrides', () => {
  const settings = colors + '\n#define SHADOW\nconst float sunPathRotation = -40.0;\nconst int shadowMapResolution = 2048;';
  const archive = zipSync({'shaders/lib/settings.glsl':strToU8(settings)});
  const {base,instance} = readBSLArchive(archive,'LIGHT_DR=220\nLIGHT_DI=1.40\nSHADOW=false\nLIGHT_EI=invalid\nFOG_DENSITY=0.3');
  assert.equal(base.LIGHT_DR,196);assert.equal(instance.LIGHT_DR,220);
  assert.equal(base.LIGHT_DI,1.2);assert.equal(instance.LIGHT_DI,1.4);
  assert.equal(base.SHADOW,1);assert.equal(instance.SHADOW,0);
  assert.equal(instance.sunPathRotation,-40);assert.equal(instance.shadowMapResolution,2048);
  assert.equal(instance.LIGHT_EI,1.2);assert.ok(!Object.hasOwn(instance,'FOG_DENSITY'));
});

test('an incomplete color palette is rejected before it can replace the current lighting', () => {
  const archive = zipSync({'shaders/lib/settings.glsl':strToU8('#define LIGHT_DR 220')});
  assert.throws(()=>readBSLArchive(archive,''),/分时段光色参数/);
});

function pack(entries) {
  return zipSync(Object.fromEntries(Object.entries(entries).map(([path, text]) =>
    ['wrapper/shaders/' + path, strToU8(text)])));
}

function options(values) {
  return Object.entries(values).map(([key, value]) => '#define ' + key + ' ' + value).join('\n');
}

test('a nested BSL archive provides both palettes, extra lights, bloom and grading as numbers', () => {
  const controls = {BLOCKLIGHT_R:188, BLOCKLIGHT_G:137, BLOCKLIGHT_B:113, BLOCKLIGHT_I:1.3,
    MINLIGHT_R:30, MINLIGHT_G:31, MINLIGHT_B:32, MINLIGHT_I:.3, EXPOSURE:-.5, VIBRANCE:1.1,
    TONEMAP_LOWER_CURVE:.8, TONEMAP_UPPER_CURVE:1.2, TONEMAP_WHITE_CURVE:3, TONEMAP_WHITE_PATH:.25,
    VIGNETTE_STRENGTH:.75, BLOOM_RADIUS:2, BLOOM_STRENGTH:1.4};
  const bytes = pack({'lib/settings.glsl': colors + '\n' + options(controls) + '\n//#define SHADOW'});
  const {base, instance} = readBSLArchive(bytes,
    'SHADOW=true\nBLOOM_RADIUS=3\nBLOCKLIGHT_I=0\nMINLIGHT_I=1e309\nEXPOSURE=4/2\nVIBRANCE=.6');
  for (const [key, value] of Object.entries(controls)) assert.equal(base[key], value);
  assert.equal(base.SHADOW, 0);
  assert.deepEqual(instance, {...base, SHADOW:1, BLOOM_RADIUS:3, BLOCKLIGHT_I:0, VIBRANCE:.6});
});

test('ZIP import isolates a single shader root and limits decompressed settings', () => {
  const first = strToU8(colors);
  assert.throws(() => readBSLArchive(zipSync({
    'shaders/lib/settings.glsl':first, 'other/shaders/lib/settings.glsl':first,
  })), /一个光影包/);
  assert.throws(() => readBSLArchive(pack({'lib/settings.glsl': colors + '\n'.repeat(1024 * 1024)})), /大小异常/);
  assert.throws(() => readBSLArchive(new Uint8Array(24 * 1024 * 1024 + 1)), /24 MB/);
  assert.throws(() => readBSLArchive(Uint8Array.of(0, 8, 14)));
  const onlySettings = pack({'lib/settings.glsl': colors, 'ignored.bin':'x'.repeat(1024 * 1024 + 1)});
  assert.equal(readBSLArchive(onlySettings).base.LIGHT_DR, 196);
});

function checkLook(archive, id, sidecar = '') {
  const {look} = readBSLArchive(archive, sidecar);
  assert.equal(look.id, id);
  assert.ok(look.name && Number.isFinite(look.tilt));
  assert.equal(look.colors.length, 10);
  assert.ok(look.colors.every(row => row.length === 4 && row.every(Number.isFinite)));
  return look;
}

test('Complementary profiles follow SHADER_STYLE and distinguish old white curves from voxel profiles', () => {
  const sources = {
    'lib/colors/lightAndAmbientColors.glsl': [
      'noonClearLightColor=vec3(.2,.5,.9) * 3;',
      'sunsetClearLightColor=vec3(.1,.2,.3);',
      'nightClearLightColor=vec3(.04,.03,.07);',
      'nightClearAmbientColor=vec3(.02,.04,.01);',
    ].join('\n'),
    'lib/colors/blocklightColors.glsl':'blocklightCol=vec3(.3,.2,.1);',
    'program/composite5.glsl':'d=vec3(.8); midIn=.2; midOut=.15;',
  };
  const values = {SHADER_STYLE:1, BLOOM_STRENGTH:.25};
  const current = pack({...sources, 'lib/common.glsl':options({...values, TM_CONTRAST:1.1, TM_EXPOSURE:1.6})});
  const first = checkLook(current, 1);
  assert.equal(first.tilt, 0);
  assert.equal(first.colors[0][1], 1.5);
  assert.deepEqual(first.colors[8], [1.1,.8,.2,.15]);
  const second = checkLook(current, 2, 'SHADER_STYLE=4\nTM_EXPOSURE=1.2');
  assert.equal(second.tilt, -40);
  assert.deepEqual(second.colors[9], [1.2,.25,0,0]);
  const white = options({...values, T_EXPOSURE:2, TM_WHITE_CURVE:3});
  assert.deepEqual(checkLook(pack({...sources, 'lib/common.glsl':white}), 1).colors[9], [2,.25,1,0]);
  const rv = pack({...sources, 'lib/common.glsl':white, 'shaders.properties':'screen=RV_SHADOWS'});
  assert.equal(checkLook(rv, 8).colors[8][0], 3);
});

test('Photon reads the Lottes coefficients only from the relevant function and rejects incomplete curves', () => {
  const parameters = 'const float sunPathRotation = -23;\n' + options({BLOCKLIGHT_R:1, BLOCKLIGHT_G:.6, BLOCKLIGHT_B:.3});
  const curve = 'a=7;\nvec3 tonemap_lottes(vec3 value) { a=1.4; d=.9; mid_in=vec3(.5); mid_out=.4; }';
  for (const path of ['include/post_processing/tonemap_operators.glsl', 'program/post/grade.glsl']) {
    const fixture = pack({'settings.glsl':parameters, [path]:curve});
    const {colors, tilt} = checkLook(fixture, 4, 'BLOCKLIGHT_B=.2');
    assert.equal(tilt, -23);
    assert.deepEqual(colors[7], [1,.6,.2,0]);
    assert.deepEqual(colors[8], [1.4,.9,.5,.4]);
    assert.throws(() => readBSLArchive(pack({'settings.glsl':parameters, [path]:curve.replace('.4;', 'bad();')})));
  }
});

test('Bliss uses independent sun and moon temperatures', () => {
  const config = options({TORCH_R:.8, TORCH_G:.6, TORCH_B:.3, Sun_temp:4800, Moon_temp:14000,
    sunPathRotation:15, BLOOM_STRENGTH:.6, EXPOSURE_MULTIPLIER:1.25});
  const {colors} = checkLook(pack({'lib/settings.glsl':config}), 6);
  assert.ok(colors[0][0] > colors[0][2]);
  assert.ok(colors[3][0] < colors[3][2]);
  assert.equal(colors[9][0], 1.25);
});

test('Solas and Super Duper Vanilla use separate light and tone settings', () => {
  const lit = {};
  for (const prefix of ['LIGHT_D','LIGHT_SR','LIGHT_SS','LIGHT_N','AMBIENT_D','AMBIENT_SS','AMBIENT_N','BLOCKLIGHT_']) {
    for (const channel of 'RGBI') lit[prefix + channel] = channel === 'I' ? .75 : 170;
  }
  const solas = options({...lit, SUN_ANGLE_OVERWORLD:23, TONEMAP_HIGHLIGHTS:.3, TONEMAP_SHADOWS:.5,
    TONEMAP_CONTRAST:3, TONEMAP_WHITE_THRESHOLD:9, TONEMAP_BRIGHTNESS:2, BLOOM_STRENGTH_OVERWORLD:.7});
  const {colors} = checkLook(pack({'lib/common.glsl':solas}), 5, 'LIGHT_SRI=1.5');
  assert.deepEqual(colors[1], [1,1,1,0]);
  assert.deepEqual(colors[2], [.5,.5,.5,0]);
  const sdv = options({...lit, WHITE_POINT:1.7, SHOULDER_STRENGTH:.2, SATURATION:.85,
    CONTRAST:1.2, EXPOSURE:.8, BLOOM_STRENGTH:.9});
  const vanilla = checkLook(pack({'lib/settings.glsl':sdv, 'lib/lighting/shdSampleVar.glsl':'sunPathRotation=-15;'}), 10);
  assert.deepEqual(vanilla.colors[8], [1.7,.2,.85,1.2]);
  assert.equal(vanilla.tilt, -15);
});

test('Mellow maps its daylight, sunset and lightmap fields into the Metal palette', () => {
  const cfg = options({SUN_PATH_ROTATION:-21, EXPOSURE:1.4, BLOOM_STRENGTH:.1, VIBRANCE:.75});
  const palette = ['NOON','SUNRISE','SUNSET','LM','MOON'].flatMap((prefix,i) =>
    ['RED','GREEN','BLUE'].map(c => 'float f_' + prefix + '_' + c + '=max_const(' + (i + 1) + ');'));
  const {colors} = checkLook(pack({'lib/settings.glsl':cfg,
    'lib/light_colors.glsl':'#if COLOR_SCHEME == 1\n' + palette.join('\n')}), 9);
  assert.deepEqual([colors[0][0], colors[1][0], colors[2][0], colors[7][0]], [1,2,3,4]);
  assert.equal(colors[8][0], .75);
});
