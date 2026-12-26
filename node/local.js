'use strict';

const {randomUUID} = require('node:crypto');

// Murmur3 x86_32, seed 0. Assignment inputs are ASCII UUIDs.
function hash32(input) {
  var h = 0, i = 0, length = input.length;
  while (i + 4 <= length) {
    var k = (input.charCodeAt(i) & 255) | ((input.charCodeAt(i + 1) & 255) << 8) |
      ((input.charCodeAt(i + 2) & 255) << 16) | ((input.charCodeAt(i + 3) & 255) << 24);
    i += 4;
    k = Math.imul(k, 0xcc9e2d51); k = (k << 15) | (k >>> 17); k = Math.imul(k, 0x1b873593);
    h ^= k; h = (h << 13) | (h >>> 19); h = (Math.imul(h, 5) + 0xe6546b64) | 0;
  }
  var tail = 0;
  if (length - i >= 3) tail ^= (input.charCodeAt(i + 2) & 255) << 16;
  if (length - i >= 2) tail ^= (input.charCodeAt(i + 1) & 255) << 8;
  if (length - i >= 1) {
    tail ^= input.charCodeAt(i) & 255;
    tail = Math.imul(tail, 0xcc9e2d51); tail = (tail << 15) | (tail >>> 17);
    tail = Math.imul(tail, 0x1b873593); h ^= tail;
  }
  h ^= length; h ^= h >>> 16; h = Math.imul(h, 0x85ebca6b);
  h ^= h >>> 13; h = Math.imul(h, 0xc2b2ae35); h ^= h >>> 16;
  return h >>> 0;
}

function stableUUID(clientID, source, value) {
  var input = clientID + '|' + source + '|' + value;
  var hex = '';
  for (var i = 0; i < 4; i++) hex += hash32('kp:unit:' + i + '|' + input).toString(16).padStart(8, '0');
  return hex.slice(0, 8) + '-' + hex.slice(8, 12) + '-' + hex.slice(12, 16) + '-' + hex.slice(16, 20) + '-' + hex.slice(20);
}

function siteUnit(client, kind, value) {
  if (typeof value !== 'string' || !/^[a-zA-Z0-9_.:-]{1,128}$/.test(value)) return null;
  return /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(value) ? value.toLowerCase() : stableUUID(client, kind, value);
}

function matches(rule, context) {
  if (rule.op === 'all') return rule.conditions.every(child => matches(child, context));
  if (rule.op === 'any') return rule.conditions.some(child => matches(child, context));
  return rule.values.includes(context[rule.field]);
}

function configValid(data) {
  return data?.version === 1 && typeof data.client_id === 'string' && data.client_id &&
    Number.isSafeInteger(data.issued_at) && data.experiments && typeof data.experiments === 'object' &&
    !Array.isArray(data.experiments) && Object.values(data.experiments).every(x =>
      x?.id && x.grant && x.salt && x.ttl > 0 && x.ttl <= 900 &&
      Array.isArray(x.paths) && Array.isArray(x.rules) && Array.isArray(x.variants) &&
      x.variants.every(v => /^[A-H]$/.test(v.label) && Number.isInteger(v.until) && v.until <= 10000));
}

function assignVariant(config, experiment, visitor, {path = '/', variant, context = {}}) {
  const empty = {variant: null, decision_id: null};
  if (!config || !Object.hasOwn(config.experiments, experiment)) return empty;
  const x = config.experiments[experiment];
  const age = Math.floor((Date.now() - config.loaded) / 1000);
  if (age < 0 || age >= x.ttl || !x.paths.some(p => path.startsWith(p))) return empty;
  const uid = siteUnit(config.client_id, 'visitor', visitor);
  if (!uid || Buffer.byteLength(path)>500 || /^\/\/|[\s\\*{}:?#%\x00-\x1f]/u.test(path) ||
      x.external !== (variant != null)) throw new TypeError('Invalid local decision input');
  const c = {};
  for (const k of ['language','country','viewport','referrer','utm_source','utm_medium','utm_campaign']) {
    if (context[k] != null) c[k] = context[k];
  }
  if (!x.rules.every(rule => matches(rule,c))) return empty;
  const bucket = hash32('kp:v2|' + uid + '|' + x.salt) % 10000;
  const v = x.variants.find(v => x.external ? variant === v.label : bucket < v.until);
  if (!v) return empty;
  const display = {e:x.id,u:uid,v:v.label,p:path,n:randomUUID(),g:x.grant,t:config.issued_at,age,c};
  return {variant:v.label,decision_id:'l1.' + JSON.stringify(display),visual_changes:v.visual};
}

module.exports = {configValid, assignVariant, siteUnit};
