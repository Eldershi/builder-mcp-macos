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
