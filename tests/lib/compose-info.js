// Prints what the mock docker CLI needs to know about a compose file.
//   node compose-info.js <compose-file>
// Output lines:
//   project <name>
//   service <name> <container_name or -> <profiles comma-separated or ->
//   external-network <name>
'use strict';
const fs = require('fs');
const path = require('path');
const YAML = require(path.join(__dirname, '..', 'node_modules', 'yaml'));

const file = process.argv[2];
const doc = YAML.parse(fs.readFileSync(file, 'utf8')) || {};
const project = doc.name || path.basename(path.dirname(path.resolve(file))).toLowerCase();
console.log(`project ${project}`);
for (const [name, svc] of Object.entries(doc.services || {})) {
  const profiles = (svc && svc.profiles && svc.profiles.length) ? svc.profiles.join(',') : '-';
  console.log(`service ${name} ${(svc && svc.container_name) || '-'} ${profiles}`);
}
for (const [key, net] of Object.entries(doc.networks || {})) {
  if (net && net.external) console.log(`external-network ${net.name || key}`);
}
