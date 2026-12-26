import assert from 'node:assert/strict';
import { test } from 'node:test';
import { BlockCatalog } from '../src/resource-pack.js';
import { floorGeometry, floorTexture } from '../src/floor-texture.js';

const flags = new Map([
  ['test:brick', [200, 30, 10, 255]], ['test:stone', [80, 80, 80, 255]],
  ['test:slab', [100, 50, 20, 255]], ['test:glass', [40, 160, 200, 153]],
]);
const [brick, stone, slab, glass] = flags.keys();
const edges = ['west', 'east', 'north', 'south'];
const model = id => 'test:block/' + id.split(':')[1];
function catalog() {
  const pack = { states: new Map(), models: new Map(), textures: new Map(), languages: new Map(),
    connectedSheets: new Map(), animation: new Map() };
  for (const [id] of flags) {
    const texture = model(id);
    const faces = Object.fromEntries([...edges, 'up', 'down'].map(key => [key, { texture, cullface: key }]));
    pack.states.set(id, { variants: { '': { model: texture } } });
    pack.models.set(texture, { elements: [{ from: [0, 0, 0], to: [16, id === slab ? 8 : 16, 16], faces }] });
    pack.textures.set(texture, new Uint8Array(24));
  }
  const result = new BlockCatalog([pack]);
  result.image = async key => {
    const id = key.replace(':block/', ':');
    const data = Uint8ClampedArray.from(flags.get(id));
    return {
      image: { width: 1, height: 1, getContext: () => ({ getImageData: () => ({ data }) }),
        toDataURL: () => 'data:image/png;base64,AA==' },
      translucent: id === glass,
    };
  };
  return result;
}

// Minimal canvas for the bridge test, carrying RGBA bytes through to the caller.
function canvas() {
  let image;
  const context = {
    createImageData(width, height) { return { data: new Uint8ClampedArray(4 * width * height), width }; },
    putImageData(data) { image = data; },
  };
  return {
    getContext: () => context,
    toDataURL() {
      const pixels = Buffer.alloc(this.width * this.height * 4);
      for (let y = 0; y < this.height; y++) {
        pixels.set(image.data.subarray(y * image.width * 4, (y * image.width + this.width) * 4), y * this.width * 4);
      }
      return 'data:image/png;base64,' + pixels.toString('base64');
    },
  };
}

test('exact rim count and top materials for every supported repeat size', () => {
  const c = catalog();
  for (let n = 2; n <= 8; n++) {
    const names = Array.from({ length: n * n }, (_, i) => (i % n + Math.floor(i / n)) % 2 ? brick : stone);
    const { meshes, tops } = floorGeometry(c, names.map(name => c.blocks.get(name)));
    assert.deepEqual(tops.map(face => face.texture), names.map(model));
    const quads = edge => meshes.filter(m => m.edge === edge).reduce((sum, m) => sum + m.shape.faceLight.length, 0);
    assert.equal(quads(undefined), n * n * 2);
    for (const edge of edges) assert.equal(quads(edge), n);
  }
});

test('the bridge projects edited tiles in X/Z order, including short and translucent cells', async t => {
  const c = catalog();
  globalThis.document = { createElement: canvas };
  t.after(() => { delete globalThis.document; });
  const names = [brick, glass, stone, slab, stone, brick, glass, stone, brick];
  const result = await floorTexture(c, 'floor:test', names);
  assert.equal(result.span, 3);
  assert.equal(result.id, 'floor:test');
  assert.equal(result.png, '');
  const pixels = Buffer.from(result.thumbnail, 'base64');
  assert.equal(pixels.length, 96 * 96 * 4);
  for (const [i, name] of names.entries()) {
    const offset = 4 * (96 * (32 * Math.floor(i / 3) + 16) + 32 * (i % 3) + 16);
    const rgba = Array.from(pixels.subarray(offset, offset + 4));
    assert.deepEqual(rgba, name === slab ? [86, 43, 17, 255] : flags.get(name));
  }
  const mesh = result.meshes.find(m => !m.edge && m.texture === model(brick));
  assert.ok(Buffer.from(mesh.shape.faceLight, 'base64').length / 4 > 6, 'brick sides must remain visible through glass');
  assert.equal(result.meshes.find(m => m.texture === model(glass)).translucent, true);
});

test('far field preserves complete odd patterns and single-cell thumbnails use one tile', async t => {
  globalThis.document = { createElement: canvas };
  t.after(() => { delete globalThis.document; });
  const c = catalog();
  const pattern = Array(25).fill(stone);
  pattern[7] = brick;
  const mixed = await floorTexture(c, 'floor:test', pattern);
  assert.equal(mixed.span, 5);
  assert.equal(mixed.thumbnail, mixed.png);
  assert.equal(Buffer.from(mixed.png, 'base64').length, 80 * 80 * 4);
  const single = await floorTexture(c, brick);
  assert.equal(single.span, 4);
  assert.equal(Buffer.from(single.png, 'base64').length, 64 * 64 * 4);
  assert.equal(Buffer.from(single.thumbnail, 'base64').length, 16 * 16 * 4);
});

test('rejects broken recipes with a location for a missing resource-pack model', async () => {
  const c = catalog();
  await assert.rejects(floorTexture(c, 'floor:test', []), /重复单元/);
  await assert.rejects(floorTexture(c, 'floor:test', [stone, stone]), /重复单元/);
  await assert.rejects(floorTexture(c, 'floor:test', Array(81).fill(stone)), /无效/);
  await assert.rejects(floorTexture(c, 'floor:test', [stone, brick, 'missing:block', slab]), /第 2 行第 1 列/);
});
