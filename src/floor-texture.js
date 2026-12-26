import { connectFaces } from './connected-textures.js';
import { buildGeometry, connectedModelFaces, tintFor } from './model-geometry.js';
import { bytes, imageData, nativeEmission } from './native-geometry.js';

// The repeat is independent of the document. One-material floors use a
// 4 × 4 sample so randomly rotated top textures keep their natural variation.
const maxSide = 8;
const epsilon = 1e-5;
const maxQuads = 4096;
const complex = () => new Error('这个方块模型过于复杂，无法作为重复地板。');

function floorState(block) {
  const properties = { ...block.state.properties };
  for (const side of ['west', 'east', 'north', 'south']) {
    const values = block.properties[side];
    if (values?.includes('true')) properties[side] = 'true';
    else if (values?.includes('low')) properties[side] = 'low';
  }
  if (block.name.endsWith('_wall') && block.properties.up?.includes('true')) properties.up = 'true';
  return { name: block.name, properties };
}

function modelQuads(catalog, state, pos, blockAt, cache) {
  const parts = catalog.parts(state, pos, null, blockAt);
  const [x, , z] = pos;
  const neighbours = [];
  for (let dz = -1; dz <= 1; dz++) {
    for (let dx = -1; dx <= 1; dx++) neighbours.push(blockAt(x + dx, 0, z + dz)?.state.name);
  }
  const key = JSON.stringify([neighbours, parts.map(part => part.key)]);
  if (cache.has(key)) return cache.get(key);
  const quads = [];
  for (const part of parts) {
    if (part.marker) continue;
    if (part.key === 'missing-block') throw new Error('资源包缺少这个方块的模型。');
    if (part.model?.elements.length > 128) throw complex();
    // Keep the sides here. The repeat uses its own culling to retain the outer rim.
    const faces = connectedModelFaces(catalog, part).map(face => ({ ...face, cull: false }));
    const { patches } = connectFaces(faces, state, state.properties, pos, blockAt);
    const batches = buildGeometry(catalog, part, tintFor(state.name), false, patches);
    for (const { geometry, texture, forceTranslucent, doubleSided, emission } of batches) {
      if (typeof texture !== 'string') throw new Error('资源包缺少这个方块的材质。');
      geometry.computeVertexNormals();
      const { position: p, uv, color, normal } = geometry.attributes;
      const material = { texture, double: !!doubleSided, translucent: !!(forceTranslucent || part.fluid),
        emission: nativeEmission(texture, emission) };
      const sheetSize = faces.find(face => face.sheet?.texture === texture)?.sheet.size ?? 1;
      for (let i = 0; i < p.count; i += 4) {
        const vertices = [i, i + 1, i + 2, i + 3].map(j => [
          p.getX(j), p.getY(j), p.getZ(j), uv.getX(j), uv.getY(j),
        ]);
        if (vertices.some(v => !v.every(Number.isFinite) ||
          v.slice(0, 3).some(value => value < -epsilon || value > 1 + epsilon))) {
          throw new Error('模型超出了单个方块的范围，无法平铺。');
        }
        const n = [normal.getX(i), normal.getY(i), normal.getZ(i)];
        const tint = [color.getX(i), color.getY(i), color.getZ(i)];
        quads.push({ vertices, normal: n, tint, material, sheetSize, light: geometry.userData.faceLight[i / 4] });
        if (quads.length > 64) throw complex();
      }
      geometry.dispose();
    }
  }
  if (!quads.length) throw new Error('这个方块没有可显示的地板模型。');
  cache.set(key, quads);
  return quads;
}

// Project an axis-aligned side onto its horizontal and vertical coordinates.
// Other faces, including diagonal models and stair risers, stay untouched.
function sideRect(quad) {
  const { vertices, normal } = quad;
  const axis = [0, 2].find(a => Math.abs(normal[a]) > 1 - epsilon);
  if (axis == null) return null;
  const plane = normal[axis] > 0 ? 1 : 0;
  if (vertices.some(p => Math.abs(p[axis] - plane) > epsilon)) return null;
  const h = 2 - axis;
  const u = vertices.map(v => v[h]), y = vertices.map(v => v[1]);
  const bounds = [Math.min(...u), Math.min(...y), Math.max(...u), Math.max(...y)];
  if (vertices.some(v => ![bounds[0], bounds[2]].includes(v[h]) || ![bounds[1], bounds[3]].includes(v[1]))) return null;
  return { axis, plane, h, bounds };
}

// Subtract only the covered area. A stepped neighbour can cover half a side.
function subtract([x, y, r, b], [u, v, s, t], covered) {
  const x0 = Math.max(x, u), y0 = Math.max(y, v), x1 = Math.min(r, s), y1 = Math.min(b, t);
  if (x1 - x0 < epsilon || y1 - y0 < epsilon) return [[x, y, r, b]];
  covered.push([x0, y0, x1, y1]);
  return [[x, y, r, y0], [x, y1, r, b], [x, y0, x0, y1], [x1, y0, r, y1]]
    .filter(([left, top, right, bottom]) => right - left > epsilon && bottom - top > epsilon);
}

function crop(vertices, h, [x, y, r, b]) {
  const [origin, down, , right] = vertices;
  return vertices.map(point => {
    const out = point.slice();
    out[h] = Math.max(x, Math.min(r, point[h]));
    out[1] = Math.max(y, Math.min(b, point[1]));
    for (const end of [down, right]) {
      const a = Math.abs(end[h] - origin[h]) > epsilon ? h : 1;
      const delta = (out[a] - point[a]) / (end[a] - origin[a]);
      out[3] += delta * (end[3] - origin[3]);
      out[4] += delta * (end[4] - origin[4]);
    }
    return out;
  });
}

function append(groups, quad, x, z, vertices = quad.vertices, edge) {
  const { material, normal, light, tint } = quad;
  const key = JSON.stringify([material, edge]);
  if (!groups.has(key)) groups.set(key, { ...material, ...(edge ? { edge } : {}),
    shape: { position: [], normal: [], color: [], faceLight: [], uv: [], indices: [] } });
  const { shape } = groups.get(key);
  const first = shape.position.length / 3;
  for (const [px, py, pz, u, v] of vertices) {
    shape.position.push(x + px, py, z + pz);
    shape.normal.push(...normal);
    shape.color.push(...tint);
    shape.uv.push(u, v);
  }
  shape.faceLight.push(light);
  shape.indices.push(first, first + 1, first + 2, first, first + 2, first + 3);
  if (shape.faceLight.length > maxQuads || groups.size > 192) throw complex();
}

function emitBoundary(groups, { quad, x, z, side }, blockers, tiles, alpha) {
  const { axis, plane, h, bounds } = side;
  const covered = [];
  let exposed = [bounds];
  for (const other of blockers) {
    if (quad.material.texture !== other.quad.material.texture &&
        (other.quad.material.translucent || alpha.has(other.quad.material.texture))) continue;
    exposed = exposed.flatMap(rect => subtract(rect, other.side.bounds, covered));
    if (!exposed.length) break;
  }
  for (const rect of exposed) append(groups, quad, x, z, crop(quad.vertices, h, rect));
  const offset = (axis === 0 ? x : z) + plane;
  if (offset === 0 || offset === tiles) {
    const edge = axis === 0 ? (plane ? 'east' : 'west') : (plane ? 'south' : 'north');
    for (const rect of covered) append(groups, quad, x, z, crop(quad.vertices, h, rect), edge);
  }
}

function topFace(quads) {
  const candidates = quads.filter(q => q.normal[1] > 1 - epsilon && Math.abs(q.vertices[0][1] - 1) < epsilon);
  if (candidates.length !== 1 || candidates[0].material.translucent) return null;
  const { vertices, tint, material, sheetSize, light } = candidates[0];
  const corners = new Map();
  for (const [x, , z, u, v] of vertices) {
    if (Math.abs(x - Math.round(x)) > epsilon || Math.abs(z - Math.round(z)) > epsilon) return null;
    corners.set(Math.round(x) + 2 * Math.round(z), [u, 1 - v]);
  }
  if (corners.size !== 4) return null;
  return { texture: material.texture, sheetSize, tint: tint.map(c => c / light),
    coords: [corners.get(0), corners.get(1), corners.get(2)] };
}

function repeatQuads(catalog, pattern) {
  const blocks = Array.isArray(pattern) ? pattern : [pattern];
  const side = Math.sqrt(blocks.length);
  if (!Number.isInteger(side) || side < 1 || side > maxSide) throw new Error('重复单元支持 1 × 1 至 8 × 8。');
  const tiles = side === 1 ? 4 : side;
  const states = blocks.map((block, index) => {
    if (block) return floorState(block);
    const where = side === 1 ? '' : '第 ' + (Math.floor(index / side) + 1) + ' 行第 ' + (index % side + 1) + ' 列 · ';
    throw new Error(where + '当前方块库中没有这个方块，请检查资源包。');
  });
  const wrap = n => ((n % side) + side) % side;
  const blockAt = (x, y, z) => y === 0 ? { state: states[wrap(z) * side + wrap(x)], pos: [x, y, z] } : null;
  const cache = new Map(), cells = [];
  for (let z = 0; z < tiles; z++) {
    for (let x = 0; x < tiles; x++) {
      const { state, pos } = blockAt(x, 0, z);
      try {
        cells.push(modelQuads(catalog, state, pos, blockAt, cache));
      } catch (error) {
        if (side === 1) throw error;
        throw new Error('第 ' + (z + 1) + ' 行第 ' + (x + 1) + ' 列 · ' + error.message);
      }
    }
  }
  return { cells, tiles, side };
}

function meshRepeat({ cells, tiles }, alpha = new Set()) {
  const boundaries = new Map(), groups = new Map(), tops = [];
  for (let z = 0; z < tiles; z++) {
    for (let x = 0; x < tiles; x++) {
      const quads = cells[z * tiles + x];
      tops.push(topFace(quads));
      for (const quad of quads) {
        const side = sideRect(quad);
        if (!side) { append(groups, quad, x, z); continue; }
        const a = (x + (side.axis === 0 ? side.plane : 0)) % tiles;
        const b = (z + (side.axis === 2 ? side.plane : 0)) % tiles;
        const key = side.axis + '/' + a + '/' + b;
        if (!boundaries.has(key)) boundaries.set(key, [[], []]);
        boundaries.get(key)[side.plane].push({ quad, x, z, side });
      }
    }
  }
  for (const pair of boundaries.values()) {
    for (const entry of pair[0]) emitBoundary(groups, entry, pair[1], tiles, alpha);
    for (const entry of pair[1]) emitBoundary(groups, entry, pair[0], tiles, alpha);
  }
  const meshes = [...groups.values()];
  if (!meshes.some(mesh => !mesh.edge)) throw new Error('这个方块没有可平铺的有效表面。');
  if (meshes.reduce((sum, m) => sum + m.shape.faceLight.length, 0) > maxQuads) throw complex();
  return { meshes, tops };
}

export function floorGeometry(catalog, block) {
  return meshRepeat(repeatQuads(catalog, block));
}

// Orthographically project each upper model face. The thumbnail keeps
// cutouts, stairs, cropped UVs, biome tint and connected textures.
export function projectFloor(cells, tiles, images, size) {
  const width = tiles * size;
  const pixels = new Uint8ClampedArray(width * width * 4);
  const heights = new Float32Array(width * width).fill(-1);
  for (const [index, quads] of cells.entries()) {
    const left = (index % tiles) * size, top = Math.floor(index / tiles) * size;
    for (const { vertices, normal, tint, light, material } of quads) {
      if (normal[1] < epsilon && !(material.double && normal[1] < -epsilon)) continue;
      const { data, width: w, height: h } = images.get(material.texture);
      const [o, a, , b] = vertices;
      const ax = a[0] - o[0], az = a[2] - o[2], bx = b[0] - o[0], bz = b[2] - o[2];
      const det = ax * bz - bx * az;
      if (Math.abs(det) < epsilon) continue;
      for (let z = 0; z < size; z++) {
        for (let x = 0; x < size; x++) {
          const dx = (x + 0.5) / size - o[0], dz = (z + 0.5) / size - o[2];
          const u = (dx * bz - dz * bx) / det, v = (dz * ax - dx * az) / det;
          if (Math.min(u, v) < -epsilon || Math.max(u, v) > 1 + epsilon) continue;
          const out = (z + top) * width + x + left;
          const y = o[1] + (a[1] - o[1]) * u + (b[1] - o[1]) * v;
          if (y < heights[out] - epsilon) continue;
          const tx = o[3] + (a[3] - o[3]) * u + (b[3] - o[3]) * v;
          const ty = 1 - o[4] - (a[4] - o[4]) * u - (b[4] - o[4]) * v;
          const sample = 4 * (Math.min(w - 1, Math.max(0, Math.floor(tx * w)))
            + Math.min(h - 1, Math.max(0, Math.floor(ty * h))) * w);
          if (!data[sample + 3]) continue;
          heights[out] = y;
          const shade = (0.72 + 0.28 * y) / Math.max(0.01, light);
          for (let c = 0; c < 3; c++) pixels[4 * out + c] = data[sample + c] * tint[c] * shade;
          pixels[4 * out + 3] = data[sample + 3];
        }
      }
    }
  }
  return pixels;
}

function previewImage({ cells, tiles, side }, images, tops) {
  if (typeof document === 'undefined') return { png: '', thumbnail: '' };
  const flat = tops.every(face => face && !images.get(face.texture).translucent);
  const size = flat ? Math.max(16, ...tops.map(({ texture, sheetSize }) =>
    Math.min(128, Math.round(images.get(texture).width / sheetSize)))) : 32;
  const pixels = projectFloor(cells, tiles, images, size);
  const canvas = document.createElement('canvas');
  canvas.width = canvas.height = tiles * size;
  const ctx = canvas.getContext('2d');
  const image = ctx.createImageData(canvas.width, canvas.height);
  image.data.set(pixels);
  ctx.putImageData(image, 0, 0);
  let opaque = flat;
  for (let i = 3; opaque && i < pixels.length; i += 4) opaque = pixels[i] === 255;
  // The thumbnail can include relief or transparency; only flat, opaque
  // non-emissive repeats are interchangeable with a far-field texture.
  const canExtend = opaque && !cells.some(quads => quads.some(quad => quad.material.emission > 0));
  const png = canExtend ? imageData(canvas) : '';
  if (side === 1) {
    // A material may have weighted rotations. Show one cell in the editor,
    // while the actual patch and distant surface retain the 4 × 4 variations.
    canvas.width = canvas.height = size;
    ctx.putImageData(image, 0, 0);
  }
  return { png, thumbnail: side !== 1 && png ? png : imageData(canvas) };
}

export async function floorTexture(catalog, id, cells = [id]) {
  if (!Array.isArray(cells) || cells.length > maxSide * maxSide) throw new Error('无效的地板图案。');
  const blocks = cells.map(name => catalog.blocks.get(name));
  const repeat = repeatQuads(catalog, blocks);
  const images = new Map(), textures = [], alpha = new Set();
  let pixels = 0;
  const keys = new Set(repeat.cells.flatMap(quads => quads.map(quad => quad.material.texture)));
  for (const key of keys) {
    // Use the scheduled first frame so the floor is independent of the document clock.
    const decoded = await catalog.image(key);
    if (!decoded?.image) throw new Error('无法读取方块材质，请检查资源包。');
    const { image, translucent } = decoded;
    pixels += image.width * image.height;
    if (pixels > 2097152 || textures.length >= 128) throw complex();
    const png = imageData(image);
    if (!png) throw new Error('无法读取方块材质，请检查资源包。');
    const { width, height } = image;
    const data = image.getContext?.('2d').getImageData(0, 0, width, height).data;
    if (translucent) alpha.add(key);
    else if (data) {
      for (let i = 3; i < data.length; i += 4) {
        if (data[i] < 255) { alpha.add(key); break; }
      }
    }
    images.set(key, { width, height, data, translucent });
    textures.push({ id: key, png, translucent: !!translucent });
  }
  const { meshes, tops } = meshRepeat(repeat, alpha);
  for (const mesh of meshes) {
    mesh.translucent ||= !!images.get(mesh.texture).translucent;
    for (const [attribute, values] of Object.entries(mesh.shape)) {
      mesh.shape[attribute] = bytes(attribute === 'indices' ? Uint32Array.from(values) : Float32Array.from(values));
    }
  }
  return { id, name: blocks[0].label, span: repeat.tiles, ...previewImage(repeat, images, tops), textures, meshes };
}
