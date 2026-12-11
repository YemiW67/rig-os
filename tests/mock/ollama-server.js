// Mock Ollama + Odysseus HTTP server for the rig-os test harness.
// Speaks the parts of the Ollama API that rig-ai uses, plus /__control/* hooks
// that the mock docker CLI calls when containers start and stop.
//
//   node ollama-server.js <port-file>
'use strict';
const http = require('http');
const fs = require('fs');

const GiB = 1073741824;
const SIZES = { 'gpt-oss:20b': 13.9 * GiB, 'qwen3:14b': 10.7 * GiB, 'qwen2.5:7b': 5.6 * GiB };
const state = { up: false, assistantUp: false, downloaded: new Set(), loaded: new Map() };

function send(res, code, body) {
  res.writeHead(code, { 'Content-Type': 'application/json' });
  res.end(typeof body === 'string' ? body : JSON.stringify(body));
}

function readBody(req) {
  return new Promise((resolve) => {
    let s = '';
    req.on('data', (d) => (s += d));
    req.on('end', () => { try { resolve(s ? JSON.parse(s) : {}); } catch { resolve({}); } });
  });
}

const server = http.createServer(async (req, res) => {
  const url = new URL(req.url, 'http://x');
  const p = url.pathname;

  // ---- control hooks (used by the mock docker CLI and the tests) ----
  if (p === '/__control/up') { state.up = true; return send(res, 200, {}); }
  if (p === '/__control/down') { state.up = false; state.loaded.clear(); return send(res, 200, {}); }
  if (p === '/__control/assistant-up') { state.assistantUp = true; return send(res, 200, {}); }
  if (p === '/__control/assistant-down') { state.assistantUp = false; return send(res, 200, {}); }
  if (p === '/__control/state') {
    let vram = 0; for (const v of state.loaded.values()) vram += v;
    return send(res, 200, { up: state.up, assistantUp: state.assistantUp,
      downloaded: [...state.downloaded], loaded: [...state.loaded.keys()], vramMiB: Math.round(vram / 1048576) });
  }

  // ---- the assistant's web UI ----
  if (p === '/assistant') return state.assistantUp ? send(res, 200, '<html>Odysseus</html>') : send(res, 503, {});

  // ---- Ollama API: unreachable while the container is "stopped" ----
  if (!state.up) { req.socket.destroy(); return; }
  if (p === '/api/version') return send(res, 200, { version: '0.13.0-mock' });
  if (p === '/api/tags') return send(res, 200, { models: [...state.downloaded].map((name) => ({ name })) });
  if (p === '/api/ps') {
    return send(res, 200, { models: [...state.loaded].map(([name, size]) => ({ name, model: name, size, size_vram: size })) });
  }
  if (p === '/api/pull' && req.method === 'POST') {
    const b = await readBody(req);
    const name = b.name || b.model;
    if (!name) return send(res, 400, { error: 'missing name' });
    state.downloaded.add(name);
    return send(res, 200, { status: 'success' });
  }
  if (p === '/api/generate' && req.method === 'POST') {
    const b = await readBody(req);
    if (!b.model) return send(res, 400, { error: 'missing model' });
    if (b.keep_alive === 0 || b.keep_alive === '0') { state.loaded.delete(b.model); return send(res, 200, { done: true, done_reason: 'unload' }); }
    if (!state.downloaded.has(b.model)) return send(res, 404, { error: `model '${b.model}' not found` });
    state.loaded.clear(); // OLLAMA_MAX_LOADED_MODELS=1
    state.loaded.set(b.model, SIZES[b.model] || 4 * GiB);
    return send(res, 200, { response: 'hi', done: true });
  }
  return send(res, 404, { error: 'not found' });
});

server.listen(0, '127.0.0.1', () => {
  fs.writeFileSync(process.argv[2], String(server.address().port));
});
