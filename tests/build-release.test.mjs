// Run: node --test tests/build-release.test.mjs
import assert from 'node:assert/strict';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { after, test } from 'node:test';
import { crc32, inflateRawSync } from 'node:zlib';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { existsSync, readdirSync } from 'node:fs';
import { build, isLoopback, parseArgs, Refusal } from '../tools/build-release.mjs';

const work = mkdtempSync(path.join(tmpdir(), 'cp-release-'));
after(() => rmSync(work, { recursive: true, force: true }));
const hosted = { name: 'Chunk Picker', version: '0.1.0', contactEmailAddress: 'plugin@example.com', urls: { home: 'https://picker.example.com' } };
let n = 0;
function plugin(files, manifest = hosted) {
  const dir = path.join(work, `plugin${++n}`);
  for (const [rel, text] of Object.entries({ 'main.lua': 'local x = require("net")\n', 'net.lua': 'return {}\n', ...files })) {
    mkdirSync(path.dirname(path.join(dir, rel)), { recursive: true }); writeFileSync(path.join(dir, rel), text);
  }
  if (manifest) writeFileSync(path.join(dir, 'plugin.json'), JSON.stringify(manifest));
  return dir;
}
const out = () => path.join(work, `out${++n}`);
const refused = (options, pattern) => assert.throws(() => build({ repoDir: path.join(work, 'repo'), outDir: out(), version: '0.1.0', ...options }),
  error => error instanceof Refusal && pattern.test(error.message));

// The zip's entries, read back from the central directory and checked against their CRCs.
function unzip(file) {
  const zip = readFileSync(file), end = zip.lastIndexOf(Buffer.from([0x50, 0x4b, 0x05, 0x06]));
  const count = zip.readUInt16LE(end + 10), entries = {};
  let at = zip.readUInt32LE(end + 16);
  for (let i = 0; i < count; i++) {
    const nameLength = zip.readUInt16LE(at + 28), name = zip.subarray(at + 46, at + 46 + nameLength).toString();
    const local = zip.readUInt32LE(at + 42), size = zip.readUInt32LE(at + 20), crc = zip.readUInt32LE(at + 16);
    const start = local + 30 + zip.readUInt16LE(local + 26) + zip.readUInt16LE(local + 28);
    const data = inflateRawSync(zip.subarray(start, start + size));
    assert.equal(crc32(data), crc, `CRC of ${name}`);
    entries[name] = data.toString();
    at += 46 + nameLength + zip.readUInt16LE(at + 30) + zip.readUInt16LE(at + 32);
  }
  return entries;
}

test('a clean plugin zips with main.lua and plugin.json at the top', () => {
  const dir = plugin({ 'art/icon.lua': 'return 1\n' });
  const result = build({ pluginDir: dir, repoDir: path.join(work, 'repo'), outDir: out(), version: '0.1.0' });
  assert.equal(path.basename(result.zip), 'chunk-picker-010.zip');
  assert.deepEqual(result.warnings, []);
  const entries = unzip(result.zip);
  assert.deepEqual(Object.keys(entries).sort(), ['art/icon.lua', 'main.lua', 'net.lua', 'plugin.json']);
  assert.equal(JSON.parse(entries['plugin.json']).version, '0.1.0');
  assert.equal(entries['main.lua'], 'local x = require("net")\n');
  // Same tree, same bytes.
  const again = build({ pluginDir: dir, repoDir: path.join(work, 'repo'), outDir: out(), version: '0.1.0' });
  assert.ok(readFileSync(again.zip).equals(readFileSync(result.zip)));
});

test('versions must be digits and dots and match the manifest', () => {
  const dir = plugin({});
  for (const version of ['0.1.0-beta', 'v0.1.0', '', undefined, '0..1']) refused({ pluginDir: dir, version }, /digits and dots/);
  refused({ pluginDir: plugin({ 'main.lua': 'local v = "Chunk Picker 0.0.9"\n' }) }, /main\.lua shows version 0\.0\.9, not 0\.1\.0/);
  refused({ pluginDir: dir, version: '0.2.0' }, /says version 0\.1\.0/);
  refused({ pluginDir: plugin({}, null) }, /plugin\.json is missing/);
});

test('probe, test and dev files never ship', () => {
  refused({ pluginDir: plugin({ 'probe.lua': 'return 1\n' }) }, /Probe file/);
  refused({ pluginDir: plugin({ 'Probe_bank.lua': 'return 1\n' }) }, /Probe file/);
  refused({ pluginDir: plugin({ 'tests/net.lua': 'return 1\n' }) }, /Dev or test file/);
  refused({ pluginDir: plugin({ 'dev/main.lua': 'return 1\n' }) }, /Dev or test file/);
  refused({ pluginDir: plugin({ 'net.test.lua': 'return 1\n' }) }, /Dev or test file/);
});

test('cheat commands never ship, even in a comment', () => {
  refused({ pluginDir: plugin({ 'net.lua': 'ExecuteConsoleCommand("x")\n' }) }, /Cheat command in net\.lua: ExecuteConsoleCommand/);
  refused({ pluginDir: plugin({ 'net.lua': '-- try !tele 0,50,50\n' }) }, /!tele/);
  refused({ pluginDir: plugin({ 'net.lua': 'local s = "!give coins 5"\n' }) }, /!give/);
  // Lua's not-equal is not a cheat.
  build({ pluginDir: plugin({ 'net.lua': 'if a ~= b then return end\n' }), repoDir: path.join(work, 'repo'), outDir: out(), version: '0.1.0' });
});

test('a Hub build leaves loopback servers out; --allow-local keeps them and warns', () => {
  const onlyLocal = plugin({}, { ...hosted, urls: { scratch: 'http://127.0.0.1:8950', home: 'http://localhost:8789' } });
  refused({ pluginDir: onlyLocal }, /Only loopback server URLs in plugin\.json \(scratch, home\)/);
  const beta = build({ pluginDir: onlyLocal, repoDir: path.join(work, 'repo'), outDir: out(), version: '0.1.0', allowLocal: true });
  assert.match(beta.warnings[0], /Beta build only/);
  const mixed = plugin({}, { ...hosted, urls: { scratch: 'http://127.0.0.1:8950', production: 'https://picker.example.com' } });
  const hub = build({ pluginDir: mixed, repoDir: path.join(work, 'repo'), outDir: out(), version: '0.1.0' });
  assert.deepEqual(JSON.parse(unzip(hub.zip)['plugin.json']).urls, { production: 'https://picker.example.com' });
  assert.match(hub.warnings[0], /Left loopback servers out of the Hub manifest: scratch/);
  refused({ pluginDir: plugin({}, { ...hosted, urls: { production: 'http://picker.example.com' } }) }, /must use HTTPS: production/);
  refused({ pluginDir: plugin({}, { ...hosted, contactEmailAddress: '' }) }, /contactEmailAddress/);
  refused({ pluginDir: plugin({}, { name: 'Chunk Picker', version: '0.1.0', urls: hosted.urls }) }, /contactEmailAddress/);
});

test('--local-only keeps only loopback servers, so a smoke-test build cannot reach a real picker', () => {
  const mixed = plugin({}, { ...hosted, urls: { scratch: 'http://127.0.0.1:8950', home: 'http://localhost:8789', ipv6: 'http://[::1]:8951',
    lookalike: 'https://localhost.example.com', production: 'https://picker.example.com' } });
  const smoke = build({ pluginDir: mixed, repoDir: path.join(work, 'repo'), outDir: out(), version: '0.1.0', localOnly: true });
  assert.deepEqual(JSON.parse(unzip(smoke.zip)['plugin.json']).urls, { scratch: 'http://127.0.0.1:8950', home: 'http://localhost:8789', ipv6: 'http://[::1]:8951' });
  assert.match(smoke.warnings[0], /loopback servers only \(scratch, home, ipv6\); left out: lookalike, production/);
  refused({ pluginDir: plugin({}, { ...hosted, urls: { production: 'https://picker.example.com' } }), localOnly: true }, /No loopback server URLs/);
});

test('loopback means the parsed hostname is 127.0.0.1, ::1 or localhost, nothing that merely contains one', () => {
  for (const url of ['http://127.0.0.1:8950', 'http://localhost:8789', 'http://LOCALHOST:8789', 'http://[::1]:8951']) assert.ok(isLoopback(url), url);
  // Lookalikes use reserved names, and the user-info one is assembled, so the secret scan reads none as a real server.
  const userInfo = Object.assign(new URL('http://picker.example.test'), { username: 'localhost' }).href;
  for (const url of ['https://localhost.example.com', userInfo, 'http://127.0.0.1.example.test',
    'https://picker.example.test/127.0.0.1', 'http://localhost.test', 'not a url', undefined]) assert.ok(!isLoopback(url), String(url));
  // A Hub build keeps a lookalike as a hosted server, and so refuses one that isn't HTTPS.
  const lookalike = plugin({}, { ...hosted, urls: { production: 'https://picker.example.com', trick: 'https://localhost.example.com' } });
  const hub = build({ pluginDir: lookalike, repoDir: path.join(work, 'repo'), outDir: out(), version: '0.1.0' });
  assert.deepEqual(JSON.parse(unzip(hub.zip)['plugin.json']).urls, { production: 'https://picker.example.com', trick: 'https://localhost.example.com' });
  refused({ pluginDir: plugin({}, { ...hosted, urls: { production: 'https://picker.example.com', other: 'http://localhost.example.test' } }) }, /must use HTTPS: other/);
});

test('smoke-test and beta zips have their own names, so neither overwrites or passes for the Hub zip', () => {
  const both = plugin({}, { ...hosted, urls: { scratch: 'http://127.0.0.1:8950', production: 'https://picker.example.com' } });
  const dir = out(), options = { pluginDir: both, repoDir: path.join(work, 'repo'), outDir: dir, version: '0.1.0' };
  const smoke = build({ ...options, localOnly: true }), hub = build(options);
  assert.equal(path.basename(smoke.zip), 'chunk-picker-010-local-only.zip');
  assert.equal(path.basename(hub.zip), 'chunk-picker-010.zip');
  const beta = build({ ...options, allowLocal: true });
  assert.equal(path.basename(beta.zip), 'chunk-picker-010-allow-local.zip');
  assert.deepEqual(readdirSync(dir).sort(), ['chunk-picker-010-allow-local.zip', 'chunk-picker-010-local-only.zip', 'chunk-picker-010.zip']);
  assert.deepEqual(Object.keys(JSON.parse(unzip(smoke.zip)['plugin.json']).urls), ['scratch']);
});

test('the command line refuses unknown options, so a typo never builds a zip', () => {
  assert.deepEqual(parseArgs(['outdir', '--version', '1.0.0', '--local-only']), { outDir: 'outdir', version: '1.0.0', allowLocal: false, localOnly: true });
  for (const [args, pattern] of [[['outdir', '--version', '1.0.0', '--local-onyl'], /Unknown option --local-onyl/],
    [['outdir', '--version'], /--version needs a value/], [['outdir', '--version', '--local-only'], /--version needs a value/],
    [['outdir', 'other', '--version', '1.0.0'], /One output directory/], [['outdir', '--local-only', '--local-only'], /given twice/],
    [['outdir', '--allow-local', '--local-only'], /not both/]]) {
    assert.throws(() => parseArgs(args), error => error instanceof Refusal && pattern.test(error.message), args.join(' '));
  }
  const version = JSON.parse(readFileSync(new URL('../plugins/chunk-picker/plugin.json', import.meta.url))).version;
  const dir = out(), tool = fileURLToPath(new URL('../tools/build-release.mjs', import.meta.url));
  const run = spawnSync(process.execPath, [tool, dir, '--version', version, '--local-onyl'], { encoding: 'utf8' });
  assert.equal(run.status, 1, run.stderr);
  assert.match(run.stderr, /REFUSED: Unknown option --local-onyl/);
  assert.equal(existsSync(dir), false, 'nothing is built');
});

test('the zip goes outside the repo', () => {
  const repoDir = path.join(work, 'repo');
  assert.throws(() => build({ pluginDir: plugin({}), repoDir, outDir: path.join(repoDir, 'dist'), version: '0.1.0' }), /outside the repo/);
  assert.throws(() => build({ pluginDir: plugin({}), repoDir, outDir: repoDir, version: '0.1.0' }), /outside the repo/);
});

test('the real plugin builds for beta, and for the Hub with only the hosted picker', () => {
  const version = JSON.parse(readFileSync(new URL('../plugins/chunk-picker/plugin.json', import.meta.url))).version;
  const result = build({ outDir: out(), version, allowLocal: true });
  const entries = unzip(result.zip);
  assert.ok('main.lua' in entries && 'plugin.json' in entries);
  assert.ok(result.warnings.some(w => /Beta build only/.test(w)), result.warnings.join('; '));
  const hub = build({ outDir: out(), version });
  assert.deepEqual(JSON.parse(unzip(hub.zip)['plugin.json']).urls, { production: 'https://chunkpicker.ca' });
});
