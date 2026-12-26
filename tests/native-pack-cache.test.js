import assert from 'node:assert/strict';
import { test } from 'node:test';
import { zipSync, strToU8 } from 'fflate';
import { NativePackLoader, sha256 } from '../src/native-pack-cache.js';
import { loadArchive, BlockCatalog } from '../src/resource-pack.js';

function archive(label) {
  return zipSync({
    'pack.mcmeta': strToU8(JSON.stringify({ filter:{ block:[{ namespace:'skip', path:'.*' }] } })),
    'assets/test/blockstates/stone.json': strToU8('{"variants":{"":{"model":"test:block/stone"}}}'),
    'assets/test/lang/zh_cn.json': strToU8(JSON.stringify({ 'block.test.stone':label })),
    'assets/test/textures/block/stone.png': new Uint8Array([1, 2, 3]),
  });
}

function setup() {
  const records = new Map();
  const files = new Map([['a',archive('base')],['b',archive('middle')],['c',archive('top')]]);
  const index = {
    keys: () => [...records.keys()],
    get: id => structuredClone(records.get(id)),
    put: (id, record) => records.set(id, structuredClone(record)),
    remove: id => records.delete(id),
  };
  const run = async (ids = ['a','b','c'], options = {}) => {
    const list = ids.map(id => ({ id,kind:({ a:'zip', b:'jar', c:'folder' })[id] }));
    const reads = [], parses = [];
    const loader = new NativePackLoader({
      open: async () => index,
      read: async id => {
        reads.push(id);
        if (!files.has(id)) throw new Error('missing');
        return files.get(id);
      },
      parse: (bytes, progress) => {
        parses.push(bytes);
        return loadArchive(bytes, progress, () => Promise.resolve(), true);
      },
      fingerprints: async candidates => {
        assert(!candidates.includes('c'));
        const result = {};
        for (const id of candidates) {
          if (files.has(id)) result[id] = await sha256(files.get(id));
        }
        return result;
      },
      ...options,
    });
    await loader.initialize(list);
    const catalog = new BlockCatalog(list.filter(x=>x.data).map(x=>x.data));
    return { loader, list, reads, parses, label:catalog.label('test:stone') };
  };
  return { run, records, files };
}

test('cached archives skip IPC, folders verify bytes, and priority follows the current list', async () => {
  const { run, records } = setup();
  const cold = await run();
  assert.equal(cold.label, 'top');
  assert.equal(cold.loader.metrics.writes, 3);
  const hot = await run(['c','b','a']);
  assert.equal(hot.label, 'base');
  assert.deepEqual(hot.reads, ['c']);
  assert.equal(hot.parses.length, 0);
  assert.equal(hot.loader.metrics.hits, 3);
  assert.equal(hot.loader.metrics.loaded, 3);
  assert.deepEqual(hot.list[0].data, cold.list[2].data);
  await hot.loader.remove('a');
  assert(!records.has('a'));
  await run([]);
  assert.equal(records.size, 0);
});

test('updates to either source kind, explicit reload and missing files invalidate the record', async () => {
  const { run, files, records } = setup();
  await run();
  files.set('b', archive('new jar'));
  files.set('c', archive('new folder'));
  const changed = await run();
  assert.equal(changed.label, 'new folder');
  assert.equal(changed.loader.metrics.hits, 1);
  assert.equal(changed.parses.length, 2);
  const reload = await run(['a','b']);
  assert.equal(reload.label, 'new jar');
  assert.equal(reload.parses.length, 0);
  await reload.loader.load(reload.list[1]);
  assert.equal(reload.parses.length, 1);
  files.delete('b');
  const lost = await run(['a','b']);
  assert.equal(lost.label, 'base');
  assert.equal(lost.list[1].error, 'missing');
  assert(!records.has('b'));
});

test('malformed or unavailable caches and failed native fingerprints fall back to verified sources', async () => {
  const { run, records } = setup();
  const unavailable = () => { throw new Error('storage unavailable'); };
  const noDB = await run(['a'], {open: unavailable});
  assert.equal(noDB.label, 'base');
  assert.equal(noDB.loader.metrics.cacheAvailable, 0);
  const full = await run(['a'], {open: () => ({ keys: () => [], put: unavailable })});
  assert.equal(full.label, 'base');
  assert.equal(full.loader.metrics.cacheErrors, 1);
  await run(['a']);
  const noNative = await run(['a'], { fingerprints: unavailable });
  assert.equal(noNative.loader.metrics.hits, 1);
  assert.deepEqual(noNative.reads, ['a']);
  records.get('a').data.filters = [null];
  const rebuilt = await run(['a']);
  assert.equal(rebuilt.label, 'base');
  assert.equal(rebuilt.parses.length, 1);
  records.get('a').schema = 0;
  assert.equal((await run(['a'])).parses.length, 1);
});

test('document readiness does not wait for an unfinished cache write', async () => {
  const { run } = setup();
  let finish;
  const pending = new Promise(resolve => { finish = resolve; });
  const open = () => ({ keys: () => [], put: () => pending });
  try {
    const { label, loader } = await run(['a'], { open });
    assert.equal(label, 'base');
    assert.equal(loader.metrics.loaded, 1);
    assert.equal(loader.metrics.writes, 0);
  } finally {
    finish();
  }
});
