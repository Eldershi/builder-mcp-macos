import assert from 'node:assert/strict';
import { test } from 'node:test';
import { BlockCatalog } from '../src/resource-pack.js';
import { floorGeometry, floorTexture } from '../src/floor-texture.js';
import { tintFor } from '../src/model-geometry.js';

const id = 'minecraft:grass_block';
const texture = 'example:block/panel';
const model = 'example:block/panel';
const sides = ['west', 'east', 'north', 'south'];
const cube = { from: [0, 0, 0], to: [16, 16, 16],
  faces: Object.fromEntries([...sides, 'up', 'down'].map(key => [key,
    { texture, cullface: key, ...(key === 'up' ? { tintindex: 0 } : {}) }])) };

function header(size) {
  const bytes = new Uint8Array(24), view = new DataView(bytes.buffer);
  for (const [offset, value] of [[0, 0x89504e47], [12, 0x49484452], [16, size], [20, size]]) {
    view.setUint32(offset, value);
  }
  return bytes;
}

function makeCatalog(elements, variant = { model }, connected = false) {
  const sheet = texture + '_connected';
  return new BlockCatalog([{
    states: new Map([[id, { variants: { '': variant } }]]),
    models: new Map([[model, { elements }]]),
    textures: new Map([[texture, header(16)], [sheet, header(64)]]),
    animation: new Map(), languages: new Map(),
    connectedSheets: new Map(connected ? [[sheet, { width: 64, height: 64 }]] : []),
  }]);
}

test('the repeat keeps model tint, weighted rotations and one material batch plus four independent rims', () => {
  const catalog = makeCatalog([cube], [{ model }, { model, y: 90 }]);
  const block = catalog.blocks.get(id);
  const { meshes, tops } = floorGeometry(catalog, block);
  assert.equal(tops.length, 16);
  assert.deepEqual(tops[0].coords, [[0, 0], [1, 0], [0, 1]]);
  assert.ok(tops.some(face => face.coords[0][1] !== 0));
  for (const face of tops) {
    assert.equal(face.texture, texture);
    assert.ok(face.tint.every((value, i) => Math.abs(value - tintFor(id).toArray()[i]) < 1e-5));
  }
  assert.deepEqual(floorGeometry(catalog, block).tops, tops);
  assert.equal(meshes.length, 5);
  const { shape } = meshes.find(m => !m.edge);
  assert.equal(shape.faceLight.length, 32);
  assert.ok(shape.normal.every((v, i) => Math.abs(Math.abs(v) - Number(i % 3 === 1)) < 1e-5));
  for (const edge of sides) {
    const { shape } = meshes.find(m => m.edge === edge);
    const axis = ['west', 'east'].includes(edge) ? 0 : 2;
    const plane = ['west', 'north'].includes(edge) ? 0 : 4;
    assert.equal(shape.faceLight.length, 4);
    assert.ok(shape.position.every((v, i) => i % 3 !== axis || Math.abs(v - plane) < 1e-5));
  }
});

test('connected tiles see all four neighbours, even on a repeat boundary', () => {
  const catalog = makeCatalog([cube], { model }, true);
  const { tops, meshes } = floorGeometry(catalog, catalog.blocks.get(id));
  for (const face of tops) {
    assert.equal(face.texture, texture + '_connected');
    assert.equal(face.sheetSize, 4);
    assert.deepEqual(face.coords[0], [32.5 / 64, 16.5 / 64]);
  }
  assert.equal(meshes.filter(m => m.edge).length, 4);
});

test('steps retain their exposed risers while overlapping sides are clipped with their UVs', () => {
  const catalog = makeCatalog([{ ...cube, to: [16, 8, 16] }, { ...cube, from: [0, 8, 8] }]);
  const { tops, meshes } = floorGeometry(catalog, catalog.blocks.get(id));
  assert.ok(tops.every(face => !face));
  const center = meshes.find(m => !m.edge);
  assert.ok(center.shape.normal.some((n, i) => i % 3 === 2 && Math.abs(n) === 1));
  assert.ok(center.shape.normal.every((n, i) => i % 3 !== 0 || n === 0));
  for (const { shape } of meshes) {
    assert.ok(shape.uv.every(Number.isFinite));
    assert.ok(shape.indices.every(i => i < shape.position.length / 3));
  }
});

test('a short neighbour hides exactly the lower half of a full-height face across tile seams', () => {
  const catalog = makeCatalog([
    { ...cube, faces: { west: cube.faces.west, up: cube.faces.up } },
    { ...cube, to: [16, 8, 16], faces: { east: cube.faces.east } },
  ]);
  const { meshes } = floorGeometry(catalog, catalog.blocks.get(id));
  for (const { shape, edge } of meshes) {
    for (let i = 0; i < shape.position.length; i += 3) {
      if (shape.normal[i] !== -1) continue;
      const y = shape.position[i + 1];
      assert.ok(edge === 'west' ? y <= 0.5 : y >= 0.5);
      assert.equal(shape.uv[2 * i / 3 + 1], y);
    }
  }
  assert.equal(meshes.find(m => !m.edge).shape.faceLight.length, 32);
  assert.equal(meshes.find(m => m.edge === 'west').shape.faceLight.length, 4);
});

test('a partial-height emissive glass floor transmits complete native meshes and no distant opaque plane', async () => {
  const catalog = makeCatalog([{ ...cube, light_emission: 7, to: [16, 8, 16] }]);
  catalog.image = async () => ({ image: { width: 16, height: 16, toDataURL: () => 'data:image/png;base64,AQID' },
    translucent: true });
  const output = await floorTexture(catalog, id);
  assert.equal(output.png, '');
  assert.deepEqual(output.textures, [{ id: texture, translucent: true, png: 'AQID' }]);
  for (const mesh of output.meshes) {
    assert.equal(mesh.texture, texture);
    assert.equal(mesh.translucent, true);
    assert.equal(mesh.emission, 7);
    assert.equal(mesh.double, false);
    assert.ok(!('cells' in mesh) && !('marker' in mesh));
    const faces = mesh.edge ? 4 : 32;
    for (const [attribute, count] of Object.entries({ faceLight: 1, position: 12, normal: 12, color: 12, uv: 8, indices: 6 })) {
      assert.equal(Buffer.from(mesh.shape[attribute], 'base64').length, faces * count * 4);
    }
  }
});

test('invalid, oversized or damaged models cannot produce a placeholder floor', async () => {
  await assert.rejects(floorTexture(new BlockCatalog(), id), /方块库/);
  const broken = makeCatalog([cube]);
  broken.image = async () => null;
  await assert.rejects(floorTexture(broken, id), /读取方块材质/);
  const missing = makeCatalog([cube]);
  missing.textures.delete(texture);
  await assert.rejects(floorTexture(missing, id), /缺少/);
  await assert.rejects(floorTexture(makeCatalog(Array(128).fill(cube)), id), /复杂/);
  await assert.rejects(floorTexture(makeCatalog([{ ...cube, to: [16, 32, 16] }]), id), /超出/);
});
