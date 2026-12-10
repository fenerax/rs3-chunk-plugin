// Run: node tests/scratch-sync.mjs
// Optional integration check, like tests/scratch-http.mjs: PICKER_SOURCE points to a separate
// picker checkout and FENGARI_HOME to the external Fengari install (see tests/run.cjs).
// SCRATCH_HTTP_PORT picks the first of two free loopback ports (default 8950 and 8951).
// The real plugin (plugins/chunk-picker, under Fengari with the client mock in
// tests/sync-boundary.lua) talks to two throwaway pickers on 127.0.0.1 over real HTTP. The Lua
// scenario yields to this driver whenever it needs the network or a look at a picker's save.
// Synthetic saves and keys only; keys stay in memory and are never printed.
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { createRequire } from 'node:module';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { setTimeout as delay } from 'node:timers/promises';
import { scratchDirectory, startPicker, statusShape } from './scratch-http.mjs';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const port = Number(process.env.SCRATCH_HTTP_PORT ?? 8950);
const PLAYERS = {
  synthetic: { id: 'synthetic', name: 'Synthetic player' },   // Alpha's player
  synthetic2: { id: 'synthetic2', name: 'Synthetic second' },  // Bravo's player
  synthetic3: { id: 'synthetic3', name: 'Synthetic third' },   // a partner only this driver moves
};
// "scratch" holds Alpha's and Bravo's players and a partner; "home" is a second picker where
// Alpha has another key. The plugin's manifest names the same two servers. Both saves hold the
// same item goals (Iron mace, Rune hatchet): home is the control where live evidence ticks them.
const GOALS = ['rs3:goal:equipment:000654', 'rs3:goal:equipment:0009f8'];
const SPECS = {
  scratch: { port, members: [PLAYERS.synthetic, PLAYERS.synthetic2, PLAYERS.synthetic3], provision: ['synthetic', 'synthetic2', 'synthetic3'], goals: GOALS },
  home: { port: port + 1, members: [PLAYERS.synthetic], provision: ['synthetic'], goals: GOALS },
};
const ROUTES = /^\/api\/plugin\/v1\/(?:report|status|tasks(?:\?from=\d{1,6})?)$/;
const SIDECARS = ['plugin-items.json', 'plugin-item-journal-beta.json', 'plugin-item-journal-unknown.json'];

// The plugin under Fengari: step(input) resumes the Lua scenario and returns what it asks for.
function plugin() {
  assert.ok(process.env.FENGARI_HOME, 'Set FENGARI_HOME to the external directory containing node_modules/fengari');
  const require = createRequire(import.meta.url);
  const { lua, lauxlib, lualib, to_luastring, to_jsstring } = require(path.resolve(process.env.FENGARI_HOME, 'node_modules/fengari'));
  const L = lauxlib.luaL_newstate();
  lualib.luaL_openlibs(L);
  const fail = () => { throw new Error(to_jsstring(lua.lua_tostring(L, -1))); };
  const dirs = `${root.replaceAll('\\', '/')}/plugins/chunk-picker/?.lua;`;
  if (lauxlib.luaL_dostring(L, to_luastring(`package.path = ${JSON.stringify(dirs)} .. package.path`))) fail();
  if (lauxlib.luaL_dofile(L, to_luastring(path.join(root, 'tests', 'sync-boundary.lua')))) fail();
  return input => {
    lua.lua_getglobal(L, to_luastring('step'));
    lua.lua_pushstring(L, to_luastring(JSON.stringify(input ?? null)));
    if (lua.lua_pcall(L, 1, 1, 0)) fail();
    const out = to_jsstring(lua.lua_tostring(L, -1));
    lua.lua_pop(L, 1);
    return JSON.parse(out);
  };
}

async function main() {
  const pickers = {};
  // Which player each key belongs to, so every reply can be checked against the picker's docs.
  const owners = new Map();
  const partnerSeq = {};
  try {
    for (const [name, spec] of Object.entries(SPECS)) {
      const directory = await scratchDirectory();
      const started = await startPicker(directory, spec.port, spec);
      pickers[name] = { ...started, directory, spec, origin: `http://127.0.0.1:${spec.port}` };
      for (const [member, key] of Object.entries(started.keys)) owners.set(key, { server: name, member });
    }
    const keyOf = (server, member) => pickers[server].keys[member];
    async function call(server, method, route, headers, body) {
      assert.ok(pickers[server], `unknown server ${server}`);
      await delay(300); // Stay below the picker's four requests a second for each key.
      try {
        const response = await fetch(`${pickers[server].origin}${route}`, {
          method, redirect: 'error', signal: AbortSignal.timeout(10000), headers,
          ...(body === undefined ? {} : { body }),
        });
        const data = await response.text();
        return { code: response.status, data, date: response.headers.get('date'), retryAfter: response.headers.get('retry-after') };
      } catch (error) {
        // A stopped picker: the plugin sees a failed request, as the client would report it.
        return { code: 0, failed: true, errorInfo: `request failed (${error.cause?.code ?? error.name})` };
      }
    }
    // The plugin's own request, sent as it built it: its route, method, headers and body.
    async function send(row) {
      assert.match(row.path, ROUTES, 'the plugin only calls its three routes');
      assert.equal(row.method, row.path === '/api/plugin/v1/report' ? 'POST' : 'GET');
      assert.deepEqual(Object.keys(row.headers).sort(), ['Authorization', 'Content-Type']);
      const owner = owners.get(row.headers.Authorization.replace(/^Bearer /, ''));
      const result = await call(row.server, row.method, row.path, row.headers, row.body ?? undefined);
      if (result.code === 200 && !row.path.startsWith('/api/plugin/v1/tasks')) {
        assert.ok(owner && owner.server === row.server, 'a key only answers on its own picker');
        statusShape(JSON.parse(result.data), PLAYERS[owner.member], pickers[row.server].spec.members.length - 1);
      }
      return result;
    }
    async function inspect(server) {
      const read = async name => {
        try { return JSON.parse(await readFile(path.join(pickers[server].directory, 'save', name), 'utf8')); }
        catch (error) { if (error.code === 'ENOENT') return null; throw error; }
      };
      const saved = await read('state.json');
      const sidecars = {};
      for (const name of SIDECARS) sidecars[name] = await read(name);
      return { state: saved.state ?? saved, sidecars };
    }
    const handlers = {
      keys: () => ({ alpha: keyOf('scratch', 'synthetic'), bravo: keyOf('scratch', 'synthetic2'), alphaHome: keyOf('home', 'synthetic') }),
      http: async ({ requests }) => {
        const results = {};
        for (const row of requests) results[row.n] = await send(row);
        return results;
      },
      inspect: ({ server }) => inspect(server),
      status: async ({ server, member }) => {
        const result = await call(server, 'GET', '/api/plugin/v1/status', { Authorization: `Bearer ${keyOf(server, member)}` });
        assert.equal(result.code, 200, `status for ${member} on ${server}`);
        return JSON.parse(result.data);
      },
      // The partner reports a position of its own (only this driver uses its key).
      partner: async ({ x, z }) => {
        partnerSeq.n = (partnerSeq.n ?? 0) + 1;
        const body = JSON.stringify({ v: 1, seq: partnerSeq.n, sentAt: new Date().toISOString(), world: { id: 1, beta: false }, position: { x, z, floor: 0 } });
        const result = await call('scratch', 'POST', '/api/plugin/v1/report',
          { Authorization: `Bearer ${keyOf('scratch', 'synthetic3')}`, 'Content-Type': 'application/json' }, body);
        assert.equal(result.code, 200, 'partner report');
        return {};
      },
      stop: async ({ server }) => { await pickers[server].stop(); return {}; },
      // The same save again: the picker keeps its key hashes, so nothing is provisioned.
      start: async ({ server }) => {
        const picker = pickers[server];
        const started = await startPicker(picker.directory, picker.spec.port, { members: picker.spec.members, provision: [] });
        pickers[server] = { ...picker, child: started.child, stop: started.stop };
        return {};
      },
    };
    const step = plugin();
    let out = step(null);
    while (!out.done) {
      if (out.error) throw new Error(out.error);
      const handler = handlers[out.op];
      assert.ok(handler, `unknown request from the scenario: ${out.op}`);
      out = step(await handler(out));
    }
    console.log(`PASS: ${out.summary}`);
  } finally {
    for (const picker of Object.values(pickers)) await picker.stop();
  }
}

try {
  await main();
} catch (error) {
  // Never dump HTTP headers, IPC messages or key values; assertion texts name no keys.
  console.error(`FAIL: ${error.message}`);
  process.exitCode = 1;
}
