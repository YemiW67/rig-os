// Static validation for rig-os: YAML syntax, Compose schema, the Odysseus override
// merged onto Odysseus's real compose file, the desktop entry, and the Containerfile wiring.
//   node validate.js            (run from anywhere; paths are relative to this file)
'use strict';
const fs = require('fs');
const path = require('path');

const NM = path.join(__dirname, '..', 'node_modules');
const YAML = require(path.join(NM, 'yaml'));
const ROOT = path.join(__dirname, '..', '..');
const CACHE = path.join(__dirname, '..', '.cache');
const AI = path.join(ROOT, 'system_files', 'usr', 'share', 'rig-os', 'ai');

let pass = 0, fail = 0, warn = 0;
const ok = (m) => { console.log(`  PASS  ${m}`); pass++; };
const bad = (m) => { console.log(`  FAIL  ${m}`); fail++; };
const soft = (m) => { console.log(`  WARN  ${m}`); warn++; };
const check = (cond, m) => (cond ? ok(m) : bad(m));
const read = (p) => fs.readFileSync(p, 'utf8');
const rel = (p) => path.relative(ROOT, p).split(path.sep).join('/');

// ---------- YAML syntax ----------
function walk(dir, out = []) {
  for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
    if (['.git', 'node_modules', '.cache'].includes(e.name)) continue;
    const p = path.join(dir, e.name);
    if (e.isDirectory()) walk(p, out); else out.push(p);
  }
  return out;
}
const files = walk(ROOT);
console.log('== YAML syntax ==');
for (const f of files.filter((f) => /\.ya?ml$/.test(f))) {
  try { YAML.parse(read(f), { strict: true, uniqueKeys: true }); ok(rel(f)); }
  catch (e) { bad(`${rel(f)}: ${e.message.split('\n')[0]}`); }
}

// ---------- Compose schema ----------
console.log('== Compose schema ==');
let validate = null;
const schemaPath = path.join(CACHE, 'compose-spec.json');
if (fs.existsSync(schemaPath)) {
  const schema = JSON.parse(read(schemaPath));
  const draft2020 = String(schema.$schema || '').includes('2020-12');
  const AjvMod = require(path.join(NM, 'ajv', draft2020 ? 'dist/2020' : 'dist/ajv'));
  const Ajv = AjvMod.default || AjvMod;
  const ajv = new Ajv({ strict: false, allErrors: true });
  require(path.join(NM, 'ajv-formats'))(ajv);
  validate = ajv.compile(schema);
} else {
  soft('compose-spec.json not cached (offline?); schema checks skipped');
}
const schemaCheck = (label, doc) => {
  if (!validate) return;
  if (validate(doc)) ok(`${label} matches the Compose spec`);
  else bad(`${label}: ${validate.errors.slice(0, 3).map((e) => `${e.instancePath} ${e.message}`).join('; ')}`);
};

const stack = YAML.parse(read(path.join(AI, 'compose.yaml')));
const override = YAML.parse(read(path.join(AI, 'odysseus.override.yaml')));
schemaCheck('compose.yaml', stack);
schemaCheck('odysseus.override.yaml', override);

// ---------- rig-ai stack semantics ----------
console.log('== AI stack (compose.yaml) ==');
const ollama = stack.services && stack.services.ollama;
check(ollama && ollama.container_name === 'ollama', 'ollama service uses container_name "ollama" (rig-ai relies on it)');
check(ollama && (ollama.ports || []).every((p) => String(p).startsWith('127.0.0.1:')), 'Ollama port is bound to localhost only');
const gpu = (s) => ((((s || {}).deploy || {}).resources || {}).reservations || {}).devices || [];
const cdi = (s) => gpu(s).some((d) => d.driver === 'cdi' && (d.device_ids || []).includes('nvidia.com/gpu=all') && (d.capabilities || []).includes('gpu'));
check(cdi(ollama), 'Ollama reserves the GPU through CDI (driver: nvidia is ignored by Podman)');
check(cdi(stack.services && stack.services.kokoro), 'Kokoro reserves the GPU through CDI');
for (const [n, s] of Object.entries(stack.services || {})) if (cdi(s)) check((s.security_opt || []).includes('label=disable'), `${n}: GPU container disables SELinux labelling (needed for /dev/nvidia*)`);
const kokoro = stack.services && stack.services.kokoro;
check(kokoro && (kokoro.profiles || []).includes('voice'), 'Kokoro only starts with the "voice" profile');
check(kokoro && kokoro.container_name === 'kokoro', 'kokoro service uses container_name "kokoro"');
check(stack.networks && stack.networks['rig-ai'] && stack.networks['rig-ai'].external === true, 'rig-ai network is external (shared with Odysseus)');
for (const [n, s] of Object.entries(stack.services || {})) {
  check((s.networks || []).includes('rig-ai'), `service ${n} joins the rig-ai network`);
}
const env = (ollama && ollama.environment) || {};
check(env.OLLAMA_KV_CACHE_TYPE && env.OLLAMA_FLASH_ATTENTION === '1', 'KV-cache quantization has flash attention enabled');

// ---------- Override merged onto Odysseus's real compose file ----------
console.log('== Odysseus override (merged) ==');
const toEnvMap = (e) => {
  if (!e) return {};
  if (Array.isArray(e)) return Object.fromEntries(e.map((x) => { const i = String(x).indexOf('='); return i < 0 ? [x, null] : [x.slice(0, i), x.slice(i + 1)]; }));
  return { ...e };
};
const toNetList = (n) => (Array.isArray(n) ? n : Object.keys(n || {}));
const odyPath = path.join(CACHE, 'odysseus-compose.yml');
if (fs.existsSync(odyPath)) {
  const base = YAML.parse(read(odyPath));
  const bs = base.services && base.services.odysseus;
  check(!!bs, 'Odysseus compose defines an "odysseus" service');
  if (bs) {
    check(!bs.network_mode, 'odysseus service does not use network_mode (networks can be added)');
    const merged = JSON.parse(JSON.stringify(base));
    const ms = merged.services.odysseus;
    const os = override.services.odysseus;
    const envMap = { ...toEnvMap(ms.environment), ...toEnvMap(os.environment) };
    ms.environment = Object.entries(envMap).map(([k, v]) => (v === null ? k : `${k}=${v}`));
    ms.networks = [...new Set([...toNetList(ms.networks), ...toNetList(os.networks)])];
    merged.networks = { ...(merged.networks || {}), ...(override.networks || {}) };
    check(envMap.LLM_HOST === 'ollama', 'merged: LLM_HOST=ollama');
    check(envMap.OLLAMA_BASE_URL === 'http://ollama:11434/v1', 'merged: OLLAMA_BASE_URL points at the rig-ai Ollama');
    check(ms.networks.includes('default') && ms.networks.includes('rig-ai'), 'merged: odysseus keeps "default" and joins "rig-ai"');
    const otherServices = Object.keys(base.services).filter((s) => s !== 'odysseus');
    check(otherServices.every((s) => !toNetList(base.services[s].networks).length || toNetList(base.services[s].networks).includes('default')),
      `merged: Odysseus helpers (${otherServices.join(', ')}) stay reachable on "default"`);
    const ports = (bs.ports || []).map(String).join(' ');
    check(/7011/.test(ports), 'Odysseus UI is published on port 7011');
    schemaCheck('merged Odysseus compose', merged);
  }
} else {
  soft('Odysseus compose not cached (offline?); merge checks skipped');
}

// ---------- Desktop entry ----------
console.log('== Desktop entry ==');
const desktopPath = path.join(ROOT, 'system_files', 'usr', 'share', 'applications', 'rig-ai.desktop');
const groups = {}; let cur = null;
for (const line of read(desktopPath).split('\n')) {
  const t = line.trim();
  if (!t || t.startsWith('#')) continue;
  const g = t.match(/^\[(.+)\]$/);
  if (g) { cur = g[1]; groups[cur] = {}; continue; }
  const kv = t.match(/^([A-Za-z0-9-]+(?:\[[^\]]+\])?)=(.*)$/);
  if (!kv || !cur) { bad(`rig-ai.desktop: bad line "${t}"`); continue; }
  groups[cur][kv[1]] = kv[2];
}
const de = groups['Desktop Entry'] || {};
check(de.Type === 'Application' && de.Name && de.Exec, 'Desktop Entry has Type, Name and Exec');
check(de.Terminal === 'false', 'runs without a terminal');
const rigAi = read(path.join(ROOT, 'system_files', 'usr', 'bin', 'rig-ai'));
const subcommands = new Set([...rigAi.matchAll(/^ {4}([a-z][a-z-]*)\)/gm)].map((m) => m[1]));
const execs = [['Desktop Entry', de.Exec]];
for (const a of (de.Actions || '').split(';').filter(Boolean)) {
  const g = groups[`Desktop Action ${a}`];
  check(!!(g && g.Name && g.Exec), `action "${a}" has a [Desktop Action ${a}] section with Name and Exec`);
  if (g) execs.push([`action ${a}`, g.Exec]);
}
for (const [label, exec] of execs) {
  const parts = String(exec || '').split(/\s+/);
  check(parts[0] === 'rig-ai' && parts[1] === '--notify' && subcommands.has(parts[2]),
    `${label}: "${exec}" is a valid rig-ai command with a notification`);
}

// ---------- Containerfile / build.sh wiring ----------
console.log('== Image wiring ==');
const cf = read(path.join(ROOT, 'Containerfile'));
const froms = [...cf.matchAll(/^FROM\s+(\S+)/gm)].map((m) => m[1]);
check(froms.includes('ghcr.io/ublue-os/bazzite-nvidia-open:stable'), 'Containerfile is based on bazzite-nvidia-open:stable');
check(/RUN bootc container lint/.test(cf), 'Containerfile ends with bootc container lint');
for (const m of cf.matchAll(/^COPY\s+(\S+)\s/gm)) check(fs.existsSync(path.join(ROOT, m[1])), `COPY source ${m[1]} exists`);
const build = read(path.join(ROOT, 'build_files', 'build.sh'));
// Every /ctx/... path build.sh uses must exist in the "ctx" stage as the Containerfile lays it
// out (COPY <src> <dst>): build_files/ lands at /ctx itself, system_files/ at /ctx/system_files.
const ctxCopies = [...cf.matchAll(/^COPY\s+(\S+)\s+(\S+)\s*$/gm)].map((m) => ({ src: m[1], dst: m[2].replace(/\/+$/, '') || '/' }));
for (const m of build.matchAll(/\/ctx\/([^\s"')]+)/g)) {
  const inCtx = '/' + m[1].replace(/\/+$/, '');
  const hit = ctxCopies.filter((c) => inCtx === c.dst || inCtx.startsWith(c.dst === '/' ? '/' : c.dst + '/')).sort((a, b) => b.dst.length - a.dst.length)[0];
  const local = hit ? path.join(ROOT, hit.src, inCtx.slice(hit.dst === '/' ? 1 : hit.dst.length + 1)) : null;
  check(local && fs.existsSync(local), `build.sh path /ctx/${m[1]} exists in the build context (${local ? path.relative(ROOT, local) : 'no COPY covers it'})`);
}
for (const m of build.matchAll(/^chmod\s+\d+\s+(.+)$/gm)) {
  for (const target of m[1].trim().split(/\s+/)) {
    check(fs.existsSync(path.join(ROOT, 'system_files', target)), `build.sh chmod target ${target} is shipped in system_files`);
  }
}
const shipped = files.filter((f) => rel(f).startsWith('system_files/usr/bin/') || rel(f).startsWith('system_files/usr/lib/systemd/system-sleep/'));
for (const f of shipped) {
  const target = '/' + rel(f).replace(/^system_files\//, '');
  check(build.includes(target), `${target} is made executable by build.sh`);
}
check(!/dnf5[^\n]*\b(kernel|akmod|dkms)/.test(build), 'build.sh installs no kernel, akmods or dkms packages (keeps Secure Boot signing)');
check(/docker-ce-cli/.test(build) && /docker-compose-plugin/.test(build), 'build.sh installs the docker CLI and compose plugin');
check(!/^\s*(docker-ce|containerd\.io)\s*\\?\s*$/m.test(build) && !/systemctl enable docker\.service/.test(build), 'build.sh installs no root Docker daemon');
check(/systemctl --global enable podman\.socket podman-restart\.service/.test(build), 'build.sh enables the per-user Podman socket and container restart');
const envd = read(path.join(ROOT, 'system_files', 'usr', 'lib', 'environment.d', '60-rig-docker-host.conf'));
check(/^DOCKER_HOST=unix:\/\/\$\{XDG_RUNTIME_DIR\}\/podman\/podman\.sock$/m.test(envd), 'environment.d points the docker CLI at the user Podman socket');
const pub = path.join(ROOT, 'system_files', 'etc', 'pki', 'containers', 'rig-os.pub');
check(fs.existsSync(pub) && read(pub) === read(path.join(ROOT, 'cosign.pub')), 'the public key shipped in the image matches cosign.pub');
check(/sign-policy\.sh \/etc\/containers\/policy\.json \/etc\/pki\/containers\/rig-os\.pub ghcr\.io\/yemiw67\/rig-os/.test(build), 'build.sh adds the rig-os signature policy');
const regd = read(path.join(ROOT, 'system_files', 'etc', 'containers', 'registries.d', 'rig-os.yaml'));
check(/ghcr\.io\/yemiw67\/rig-os:\s*\n\s*use-sigstore-attachments: true/.test(regd), 'registries.d enables sigstore attachments for ghcr.io/yemiw67/rig-os');
const envFile = read(path.join(ROOT, 'image-template.env'));
check(/^IMAGE_NAME=rig-os$/m.test(envFile), 'image-template.env: IMAGE_NAME=rig-os');
if (/YOUR_GITHUB_USERNAME/.test(envFile)) soft('image-template.env: REPO_ORGANIZATION is still the placeholder');

console.log(`\nvalidate.js: ${pass} passed, ${fail} failed, ${warn} warnings`);
process.exit(fail ? 1 : 0);
