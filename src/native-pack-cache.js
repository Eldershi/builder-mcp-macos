// Parsed packs belong to this editor's private WebKit origin. The ID and a
// content digest are both required. Documents and external file paths never
// enter the index. Bump the schema for changes to loadArchive's result.
const schema = 3;
const storeName = 'parsed';
const maps = ['states', 'models', 'items', 'textures', 'connectedSheets',
  'animation', 'languages', 'bannerPatterns', 'lootTables'];

function usable(entry, digest) {
  return entry?.schema === schema && entry.digest === digest &&
    maps.every(key => entry.data?.[key] instanceof Map) &&
    Array.isArray(entry.data.languageFiles) &&
    (!entry.data.filters || (Array.isArray(entry.data.filters) && entry.data.filters.every(rule =>
      rule?.namespace instanceof RegExp && rule?.path instanceof RegExp)));
}

export async function sha256(bytes) {
  const hash = await globalThis.crypto.subtle.digest('SHA-256', bytes);
  return Array.from(new Uint8Array(hash), n => n.toString(16).padStart(2, '0')).join('');
}

export function openPackIndex() {
  return new Promise((resolve, reject) => {
    const request = globalThis.indexedDB.open('buildermcp-resource-packs', schema);
    request.onupgradeneeded = () => {
      if (request.result.objectStoreNames.contains(storeName)) {
        // Only derived records live in this database. Ignore obsolete indexes
        // without deserializing each texture archive on a schema change.
        request.transaction.objectStore(storeName).clear();
      } else request.result.createObjectStore(storeName);
    };
    request.onblocked = request.onerror = () => reject(new Error('资源缓存不可用'));
    request.onsuccess = () => {
      const db = request.result;
      db.onversionchange = () => db.close();
      function transact(mode, operation) {
        return new Promise((done, fail) => {
          const transaction = db.transaction(storeName, mode);
          transaction.onabort = () => fail(transaction.error);
          const query = operation(transaction.objectStore(storeName));
          transaction.oncomplete = () => done(query?.result);
        });
      }
      resolve({
        get: id => transact('readonly', store => store.get(id)),
        put: (id, record) => transact('readwrite', store => store.put(record, id)),
        remove: id => transact('readwrite', store => store.delete(id)),
        keys: () => transact('readonly', store => store.getAllKeys()),
      });
    };
  });
}

async function archiveFingerprints(ids) {
  if (!ids.length) return {};
  const endpoint = globalThis.webkit?.messageHandlers?.builderPackFingerprints;
  return await endpoint?.postMessage(ids) ?? {};
}

export function newPackMetrics() {
  return { count: 0, loaded: 0, hits: 0, writes: 0, signatures: 0, bytes: 0,
    diskMs: 0, signatureMs: 0, indexMs: 0, restoreMs: 0, storeMs: 0, cacheAvailable: 0, cacheErrors: 0 };
}

// Failure of IndexedDB, storage pressure, or an unavailable signature service
// may cost a rebuild, but must never prevent native pack loading.
export class NativePackLoader {
  constructor({ read, parse, open = openPackIndex, fingerprints = archiveFingerprints, digest = sha256 }) {
    this.read = read;
    this.parse = parse;
    this.open = open;
    this.fingerprints = fingerprints;
    this.digest = digest;
    this.metrics = newPackMetrics();
  }

  async cacheCall(operation) {
    try { return await operation(); }
    catch { this.metrics.cacheErrors++; return undefined; }
  }

  async timed(key, operation) {
    const start = performance.now();
    try { return await operation(); }
    finally { this.metrics[key] += Math.round(performance.now() - start); }
  }

  async initialize(list, onProgress) {
    const writeQueue = [];
    this.metrics.count = list.length;
    this.cache = await this.cacheCall(this.open);
    this.metrics.cacheAvailable = Number(!!this.cache);
    const keys = new Set(await this.cacheCall(() => this.cache?.keys()) ?? []);
    const active = new Set(list.map(pack => pack.id));
    await Promise.all([...keys].filter(id => !active.has(id)).map(id => this.remove(id)));
    const ids = list.filter(p => p.kind !== 'folder' && keys.has(p.id)).map(p => p.id);
    const signatures = await this.timed('signatureMs', () => this.cacheCall(() => this.fingerprints(ids))) ?? {};
    this.metrics.signatures = Object.keys(signatures).length;

    // The caller has already inserted all registrations in priority order.
    // Overlap IPC and decoding, leaving that order untouched.
    let cursor = 0;
    let completed = 0;
    const worker = async () => {
      while (cursor < list.length) {
        const pack = list[cursor++];
        await this.load(pack, stage => onProgress?.(pack, completed, stage),
          { cached: keys.has(pack.id), signature: signatures[pack.id], writeQueue });
        if (pack.data) this.metrics.loaded++;
        completed++;
      }
    };
    await Promise.all(Array.from({ length: Math.min(list.length, 3) }, worker));
    // Submit writes after all reads, so a large texture index cannot block the
    // remaining readonly transactions. Insertion order is preserved by IDB.
    for (const write of writeQueue) write();
  }

  async remove(id) {
    if (this.cache) await this.cacheCall(() => this.cache.remove(id));
  }

  async restore(id, digest) {
    if (!this.cache || !digest) return;
    const record = await this.timed('restoreMs', () => this.cacheCall(() => this.cache.get(id)));
    if (usable(record, digest)) {
      this.metrics.hits++;
      return record.data;
    }
  }

  // Reload/import calls deliberately omit cached/signature to force a fresh read.
  async load(pack, onProgress, { cached = false, signature, writeQueue } = {}) {
    const { id } = pack;
    try {
      delete pack.error;
      if (cached && signature) {
        onProgress?.({ stage: 'cache' });
        pack.data = await this.restore(id, signature);
        if (pack.data) return;
      }
      onProgress?.({ stage: 'read' });
      const bytes = await this.timed('diskMs', () => this.read(id));
      this.metrics.bytes += bytes.byteLength;
      // Always key writes to the bytes actually parsed. An archive can change
      // between its native fingerprint and this read. Folders have no archive
      // fingerprint and use the exact bytes provided by the native PackStore.
      const digest = this.cache ? await this.cacheCall(() => this.digest(bytes)) : null;
      if (cached && digest && signature !== digest) {
        pack.data = await this.restore(id, digest);
        if (pack.data) return;
      }
      pack.data = await this.timed('indexMs', () => this.parse(bytes, onProgress));
      if (digest) {
        // Registration, parsing and priority are independent of the cache disk flush.
        // IndexedDB queues writes in creation order, including later removals.
        const write = () => this.timed('storeMs', () => this.cacheCall(async () => {
          await this.cache.put(id, { schema, digest, data: pack.data });
          this.metrics.writes++;
        }));
        if (writeQueue) writeQueue.push(write);
        else write();
      } else if (cached) await this.remove(id);
    } catch (error) {
      delete pack.data;
      pack.error = error?.message ?? String(error);
      await this.remove(id);
    }
  }
}
