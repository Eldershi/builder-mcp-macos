// Run from the project root. Optional arguments are local shader pack ZIPs.
import { readFileSync, mkdtempSync, existsSync, readdirSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { execFileSync } from 'node:child_process';
import { strToU8, zipSync } from 'fflate';
import { readBSLArchive } from '../../../src/lighting-profile.js';

const settings = ['LIGHT_', 'AMBIENT_'].flatMap(group =>
  [...'MDEN'].flatMap(period => [...'RGBI'].map(c =>
    '#define ' + group + period + c + ' ' + ({R: 210, G: 141, B: 55, I: 0.72}[c]))));
settings.push('#define EXPOSURE 0.00', 'const float sunPathRotation = -32.0;');
const example = zipSync({'shaders/lib/settings.glsl':strToU8(settings.join('\n'))});
const inputs = [readBSLArchive(example, 'LIGHT_DR=72\nEXPOSURE=-1.0')];
for (const file of process.argv.slice(2)) {
  const sidecar = existsSync(file + '.txt') ? readFileSync(file + '.txt', 'utf8') : '';
  inputs.push(readBSLArchive(readFileSync(file), sidecar));
}
const temp = mkdtempSync(join(tmpdir(), 'builder-metal-test-'));
try {
  const dir = 'src-tauri/src/macos';
  const swift = readdirSync(dir).filter(f => f.endsWith('.swift')).sort().map(f => join(dir, f));
  const tool = join(temp, 'preview');
  execFileSync('xcrun', ['swiftc','-swift-version','5','-parse-as-library', ...swift,
    'tests/metal/import/main.swift','-o',tool], {stdio: 'inherit'});
  execFileSync(tool, [], {input:JSON.stringify(inputs),stdio:['pipe','inherit','inherit']});
} finally {
  rmSync(temp, {recursive:true,force:true});
}
