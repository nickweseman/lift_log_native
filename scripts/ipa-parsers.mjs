// Pure Node.js parsers for IPA inspection (ZIP, binary/XML plists, Mach-O headers & embedded entitlements, project.yml).
// Zero external dependencies and zero macOS-only tools, so inspection runs identically on Linux, macOS, and Windows.
import { inflateRawSync } from 'node:zlib';

const ZIP_EOCD = 0x06054b50;
const ZIP_CD = 0x02014b50;
const ZIP_LOCAL = 0x04034b50;

export function readZip(buf) {
  let eocd = -1;
  const minPos = Math.max(0, buf.length - 65557);
  for (let i = buf.length - 22; i >= minPos; i--) {
    if (buf.readUInt32LE(i) === ZIP_EOCD) {
      eocd = i;
      break;
    }
  }
  if (eocd < 0) throw new Error('Invalid ZIP/IPA: End of Central Directory record not found');

  const entryCount = buf.readUInt16LE(eocd + 10);
  const cdOffset = buf.readUInt32LE(eocd + 16);
  const entries = new Map();

  let pos = cdOffset;
  for (let i = 0; i < entryCount; i++) {
    if (buf.readUInt32LE(pos) !== ZIP_CD) throw new Error(`Invalid ZIP central directory entry at offset ${pos}`);
    const method = buf.readUInt16LE(pos + 10);
    const compSize = buf.readUInt32LE(pos + 20);
    const uncompSize = buf.readUInt32LE(pos + 24);
    const nameLen = buf.readUInt16LE(pos + 28);
    const extraLen = buf.readUInt16LE(pos + 30);
    const commentLen = buf.readUInt16LE(pos + 32);
    const localOffset = buf.readUInt32LE(pos + 42);
    const name = buf.subarray(pos + 46, pos + 46 + nameLen).toString('utf8').replaceAll('\\', '/');
    entries.set(name, { name, method, compSize, uncompSize, localOffset });
    pos += 46 + nameLen + extraLen + commentLen;
  }

  const cache = new Map();
  const read = (name) => {
    if (cache.has(name)) return cache.get(name);
    const entry = entries.get(name);
    if (!entry) return null;
    if (buf.readUInt32LE(entry.localOffset) !== ZIP_LOCAL) {
      throw new Error(`Invalid ZIP local header for ${name}`);
    }
    const localNameLen = buf.readUInt16LE(entry.localOffset + 26);
    const localExtraLen = buf.readUInt16LE(entry.localOffset + 28);
    const start = entry.localOffset + 30 + localNameLen + localExtraLen;
    const raw = buf.subarray(start, start + entry.compSize);
    let data;
    if (entry.method === 0) data = Buffer.from(raw);
    else if (entry.method === 8) data = inflateRawSync(raw);
    else throw new Error(`Unsupported ZIP compression method ${entry.method} for ${name}`);
    cache.set(name, data);
    return data;
  };

  const names = [...entries.keys()];
  const has = (p) => {
    const clean = p.replace(/\/+$/, '');
    return entries.has(clean) || entries.has(`${clean}/`) || names.some((n) => n.startsWith(`${clean}/`));
  };
  const listDir = (dir) => {
    const prefix = dir.endsWith('/') ? dir : `${dir}/`;
    const children = new Set();
    for (const name of names) {
      if (!name.startsWith(prefix) || name === prefix) continue;
      const rest = name.slice(prefix.length);
      const first = rest.split('/')[0];
      if (first) children.add(first);
    }
    return [...children].sort();
  };

  return { names, entries, has, read, listDir };
}

function readUIntBE(buf, offset, size) {
  if (size === 1) return buf.readUInt8(offset);
  if (size === 2) return buf.readUInt16BE(offset);
  if (size === 4) return buf.readUInt32BE(offset);
  if (size === 8) return Number(buf.readBigUInt64BE(offset));
  throw new Error(`Unsupported big-endian integer size: ${size}`);
}

export function parseBinaryPlist(buf) {
  if (buf.length < 40 || buf.subarray(0, 8).toString('ascii') !== 'bplist00') {
    throw new Error('Not a bplist00 buffer');
  }
  const trailer = buf.length - 32;
  const offsetIntSize = buf.readUInt8(trailer + 6);
  const objectRefSize = buf.readUInt8(trailer + 7);
  const numObjects = Number(buf.readBigUInt64BE(trailer + 8));
  const topObject = Number(buf.readBigUInt64BE(trailer + 16));
  const offsetTableOffset = Number(buf.readBigUInt64BE(trailer + 24));

  const offsets = new Array(numObjects);
  for (let i = 0; i < numObjects; i++) {
    offsets[i] = readUIntBE(buf, offsetTableOffset + i * offsetIntSize, offsetIntSize);
  }

  const readIntAt = (pos, info) => {
    const byteLen = 1 << info;
    if (byteLen === 1) return [buf.readUInt8(pos), pos + 1];
    if (byteLen === 2) return [buf.readUInt16BE(pos), pos + 2];
    if (byteLen === 4) return [buf.readUInt32BE(pos), pos + 4];
    if (byteLen === 8) {
      const v = buf.readBigInt64BE(pos);
      return [v >= BigInt(Number.MIN_SAFE_INTEGER) && v <= BigInt(Number.MAX_SAFE_INTEGER) ? Number(v) : v.toString(), pos + 8];
    }
    throw new Error(`Unsupported bplist integer width: ${byteLen}`);
  };

  const readLength = (pos, info) => {
    if (info < 0x0f) return [info, pos];
    const marker = buf.readUInt8(pos);
    if ((marker >> 4) !== 0x1) throw new Error(`Expected integer length marker in bplist at ${pos}`);
    return readIntAt(pos + 1, marker & 0x0f);
  };

  const parseObj = (ref) => {
    const off = offsets[ref];
    const marker = buf.readUInt8(off);
    const type = marker >> 4;
    const info = marker & 0x0f;
    if (type === 0x0) {
      if (info === 0x00) return null;
      if (info === 0x08) return false;
      if (info === 0x09) return true;
      return null;
    }
    if (type === 0x1) return readIntAt(off + 1, info)[0];
    if (type === 0x2) {
      const byteLen = 1 << info;
      if (byteLen === 4) return buf.readFloatBE(off + 1);
      if (byteLen === 8) return buf.readDoubleBE(off + 1);
      throw new Error(`Unsupported bplist real width: ${byteLen}`);
    }
    if (type === 0x3) {
      const secs = buf.readDoubleBE(off + 1);
      return new Date(Date.UTC(2001, 0, 1) + secs * 1000).toISOString();
    }
    if (type === 0x4) {
      const [len, pos] = readLength(off + 1, info);
      return Buffer.from(buf.subarray(pos, pos + len));
    }
    if (type === 0x5) {
      const [len, pos] = readLength(off + 1, info);
      return buf.subarray(pos, pos + len).toString('latin1');
    }
    if (type === 0x6) {
      const [len, pos] = readLength(off + 1, info);
      const raw = Buffer.from(buf.subarray(pos, pos + len * 2));
      raw.swap16();
      return raw.toString('utf16le');
    }
    if (type === 0x8) return readUIntBE(buf, off + 1, info + 1);
    if (type === 0xa || type === 0xc) {
      const [len, pos] = readLength(off + 1, info);
      const arr = new Array(len);
      for (let i = 0; i < len; i++) {
        arr[i] = parseObj(readUIntBE(buf, pos + i * objectRefSize, objectRefSize));
      }
      return arr;
    }
    if (type === 0xd) {
      const [len, pos] = readLength(off + 1, info);
      const obj = {};
      const valBase = pos + len * objectRefSize;
      for (let i = 0; i < len; i++) {
        const key = parseObj(readUIntBE(buf, pos + i * objectRefSize, objectRefSize));
        const val = parseObj(readUIntBE(buf, valBase + i * objectRefSize, objectRefSize));
        obj[String(key)] = val;
      }
      return obj;
    }
    throw new Error(`Unsupported bplist marker 0x${marker.toString(16)} at offset ${off}`);
  };

  return parseObj(topObject);
}

function decodeXmlEntities(str) {
  return str
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&apos;', "'")
    .replace(/&#x([0-9a-fA-F]+);/g, (_, hex) => String.fromCodePoint(parseInt(hex, 16)))
    .replace(/&#(\d+);/g, (_, dec) => String.fromCodePoint(parseInt(dec, 10)))
    .replaceAll('&amp;', '&');
}

export function parseXmlPlist(text) {
  const cleaned = text
    .replace(/<\?[\s\S]*?\?>/g, '')
    .replace(/<!DOCTYPE[\s\S]*?>/g, '')
    .replace(/<!--[\s\S]*?-->/g, '');
  const tokens = [];
  const tagRe = /<(\/?)([A-Za-z0-9_:-]+)(?:\s[^>]*)?(\/?)>/g;
  let last = 0;
  let m;
  while ((m = tagRe.exec(cleaned))) {
    if (m.index > last) {
      const chunk = cleaned.slice(last, m.index);
      if (chunk.length) tokens.push({ kind: 'text', value: chunk });
    }
    const [, closing, tag, selfClosing] = m;
    tokens.push({ kind: closing ? 'close' : selfClosing ? 'self' : 'open', tag });
    last = tagRe.lastIndex;
  }

  let idx = 0;
  const skipWs = () => {
    while (idx < tokens.length && tokens[idx].kind === 'text' && !tokens[idx].value.trim()) idx++;
  };
  const readTextUntilClose = (tag) => {
    let out = '';
    while (idx < tokens.length) {
      const tok = tokens[idx++];
      if (tok.kind === 'close' && tok.tag === tag) return decodeXmlEntities(out);
      if (tok.kind === 'text') out += tok.value;
    }
    throw new Error(`Unclosed XML plist tag <${tag}>`);
  };
  const readValue = () => {
    skipWs();
    if (idx >= tokens.length) throw new Error('Unexpected end of XML plist');
    const tok = tokens[idx++];
    if (tok.kind === 'self') {
      if (tok.tag === 'true') return true;
      if (tok.tag === 'false') return false;
      if (tok.tag === 'dict') return {};
      if (tok.tag === 'array') return [];
      if (tok.tag === 'string') return '';
      if (tok.tag === 'data') return Buffer.alloc(0);
      throw new Error(`Unsupported self-closing XML plist tag <${tok.tag}/>`);
    }
    if (tok.kind !== 'open') throw new Error(`Unexpected XML plist token ${tok.kind}:${tok.tag}`);
    if (tok.tag === 'plist') {
      const val = readValue();
      skipWs();
      if (tokens[idx]?.kind === 'close' && tokens[idx]?.tag === 'plist') idx++;
      return val;
    }
    if (tok.tag === 'string') return readTextUntilClose('string');
    if (tok.tag === 'integer') return Number(readTextUntilClose('integer').trim());
    if (tok.tag === 'real') return Number(readTextUntilClose('real').trim());
    if (tok.tag === 'date') return readTextUntilClose('date').trim();
    if (tok.tag === 'data') return Buffer.from(readTextUntilClose('data').replace(/\s+/g, ''), 'base64');
    if (tok.tag === 'array') {
      const arr = [];
      while (true) {
        skipWs();
        if (tokens[idx]?.kind === 'close' && tokens[idx]?.tag === 'array') {
          idx++;
          return arr;
        }
        arr.push(readValue());
      }
    }
    if (tok.tag === 'dict') {
      const obj = {};
      while (true) {
        skipWs();
        if (tokens[idx]?.kind === 'close' && tokens[idx]?.tag === 'dict') {
          idx++;
          return obj;
        }
        const keyTok = tokens[idx++];
        if (!keyTok || keyTok.kind !== 'open' || keyTok.tag !== 'key') {
          throw new Error(`Expected <key> in XML plist <dict>, got ${keyTok?.kind}:${keyTok?.tag}`);
        }
        const key = readTextUntilClose('key');
        obj[key] = readValue();
      }
    }
    throw new Error(`Unsupported XML plist tag <${tok.tag}>`);
  };

  return readValue();
}

export function parsePlist(buf) {
  if (Buffer.isBuffer(buf) && buf.length >= 8 && buf.subarray(0, 8).toString('ascii') === 'bplist00') {
    return parseBinaryPlist(buf);
  }
  const text = Buffer.isBuffer(buf) ? buf.toString('utf8') : String(buf);
  return parseXmlPlist(text);
}

const MH_MAGIC = 0xfeedface;
const MH_CIGAM = 0xcefaedfe;
const MH_MAGIC_64 = 0xfeedfacf;
const MH_CIGAM_64 = 0xcffaedfe;
const FAT_MAGIC = 0xcafebabe;
const FAT_MAGIC_64 = 0xcafebabf;
const LC_SEGMENT = 0x01;
const LC_SEGMENT_64 = 0x19;
const LC_CODE_SIGNATURE = 0x1d;
const CSMAGIC_EMBEDDED_SIGNATURE = 0xfade0cc0;
const CSMAGIC_EMBEDDED_ENTITLEMENTS = 0xfade7171;
const CSSLOT_ENTITLEMENTS = 5;

function archName(cputype, cpusubtype) {
  const subtype = cpusubtype & 0x00ffffff;
  if (cputype === 0x0100000c) return subtype === 2 ? 'arm64e' : 'arm64';
  if (cputype === 0x0200000c) return 'arm64_32';
  if (cputype === 0x01000007) return 'x86_64';
  if (cputype === 0x0000000c) return 'arm';
  if (cputype === 0x00000007) return 'i386';
  return `cpu_0x${cputype.toString(16)}`;
}

function parseEntitlementsFromSuperBlob(buf, baseOffset, size) {
  if (baseOffset + 12 > buf.length || size < 12) return null;
  if (buf.readUInt32BE(baseOffset) !== CSMAGIC_EMBEDDED_SIGNATURE) return null;
  const count = buf.readUInt32BE(baseOffset + 8);
  for (let i = 0; i < count; i++) {
    const idxPos = baseOffset + 12 + i * 8;
    if (idxPos + 8 > buf.length) break;
    const slotType = buf.readUInt32BE(idxPos);
    const blobRel = buf.readUInt32BE(idxPos + 4);
    const blobPos = baseOffset + blobRel;
    if (blobPos + 8 > buf.length) continue;
    const blobMagic = buf.readUInt32BE(blobPos);
    const blobLen = buf.readUInt32BE(blobPos + 4);
    if (slotType === CSSLOT_ENTITLEMENTS || blobMagic === CSMAGIC_EMBEDDED_ENTITLEMENTS) {
      if (blobLen <= 8 || blobPos + blobLen > buf.length) continue;
      const xml = buf.subarray(blobPos + 8, blobPos + blobLen).toString('utf8').replace(/\0+$/, '').trim();
      if (xml.startsWith('<')) return parseXmlPlist(xml);
    }
  }
  return null;
}

function inspectThinMachO(buf, sliceOffset, sliceSize) {
  const end = Math.min(buf.length, sliceOffset + sliceSize);
  if (end - sliceOffset < 28) throw new Error('Truncated Mach-O header');
  const magicLE = buf.readUInt32LE(sliceOffset);
  const magicBE = buf.readUInt32BE(sliceOffset);
  let is64;
  let le;
  if (magicLE === MH_MAGIC_64) { is64 = true; le = true; }
  else if (magicBE === MH_MAGIC_64) { is64 = true; le = false; }
  else if (magicLE === MH_MAGIC) { is64 = false; le = true; }
  else if (magicBE === MH_MAGIC) { is64 = false; le = false; }
  else throw new Error(`Unrecognized Mach-O magic 0x${magicBE.toString(16)}`);

  const u32 = (off) => (le ? buf.readUInt32LE(off) : buf.readUInt32BE(off));
  const cputype = u32(sliceOffset + 4);
  const cpusubtype = u32(sliceOffset + 8);
  const ncmds = u32(sliceOffset + 16);
  const headerSize = is64 ? 32 : 28;

  let hasCodeSignature = false;
  let entitlements = null;
  let cmdOff = sliceOffset + headerSize;
  for (let i = 0; i < ncmds && cmdOff + 8 <= end; i++) {
    const cmd = u32(cmdOff);
    const cmdsize = u32(cmdOff + 4);
    if (cmdsize < 8 || cmdOff + cmdsize > end) break;
    if (cmd === LC_CODE_SIGNATURE && cmdsize >= 16) {
      hasCodeSignature = true;
      const dataoff = u32(cmdOff + 8);
      const datasize = u32(cmdOff + 12);
      const parsed = parseEntitlementsFromSuperBlob(buf, sliceOffset + dataoff, datasize);
      if (parsed) entitlements = parsed;
    } else if ((cmd === LC_SEGMENT_64 || cmd === LC_SEGMENT) && !entitlements) {
      const segName = buf.subarray(cmdOff + 8, cmdOff + 24).toString('ascii').replace(/\0.*$/, '');
      if (segName === '__TEXT') {
        const nsects = u32(cmdOff + (cmd === LC_SEGMENT_64 ? 64 : 48));
        let sectOff = cmdOff + (cmd === LC_SEGMENT_64 ? 72 : 56);
        const sectSize = cmd === LC_SEGMENT_64 ? 80 : 68;
        for (let s = 0; s < nsects && sectOff + sectSize <= cmdOff + cmdsize; s++) {
          const sectName = buf.subarray(sectOff, sectOff + 16).toString('ascii').replace(/\0.*$/, '');
          if (sectName === '__entitlements') {
            const fileOff = u32(sectOff + (cmd === LC_SEGMENT_64 ? 48 : 40));
            const size = cmd === LC_SEGMENT_64 ? Number(buf.readBigUInt64LE(sectOff + 40)) : u32(sectOff + 36);
            if (sliceOffset + fileOff + size <= end) {
              const xml = buf.subarray(sliceOffset + fileOff, sliceOffset + fileOff + size).toString('utf8').replace(/\0+$/, '').trim();
              if (xml.startsWith('<')) entitlements = parseXmlPlist(xml);
            }
          }
          sectOff += sectSize;
        }
      }
    }
    cmdOff += cmdsize;
  }

  return { arch: archName(cputype, cpusubtype), hasCodeSignature, entitlements };
}

export function inspectMachO(buf) {
  if (buf.length < 8) throw new Error('Binary too small to be a Mach-O executable');
  const magicBE = buf.readUInt32BE(0);
  if (magicBE === FAT_MAGIC || magicBE === FAT_MAGIC_64) {
    const is64 = magicBE === FAT_MAGIC_64;
    const nfat = buf.readUInt32BE(4);
    const entrySize = is64 ? 32 : 20;
    const archs = [];
    let hasCodeSignature = false;
    let entitlements = null;
    for (let i = 0; i < nfat; i++) {
      const base = 8 + i * entrySize;
      const offset = is64 ? Number(buf.readBigUInt64BE(base + 8)) : buf.readUInt32BE(base + 8);
      const size = is64 ? Number(buf.readBigUInt64BE(base + 16)) : buf.readUInt32BE(base + 16);
      const info = inspectThinMachO(buf, offset, size);
      archs.push(info.arch);
      hasCodeSignature ||= info.hasCodeSignature;
      entitlements ||= info.entitlements;
    }
    return { archs, hasCodeSignature, entitlements };
  }
  const info = inspectThinMachO(buf, 0, buf.length);
  return { archs: [info.arch], hasCodeSignature: info.hasCodeSignature, entitlements: info.entitlements };
}

// Parses target entitlement declarations (including YAML anchors/aliases) from XcodeGen project.yml.
export function parseProjectEntitlements(yamlText) {
  const lines = yamlText.split(/\r?\n/);
  const result = {};
  const anchors = {};
  let inTargets = false;
  let currentTarget = null;
  let inEntitlements = false;
  let currentAnchor = null;
  let inProperties = false;
  let currentPropKey = null;

  const stripComment = (line) => {
    let inSingle = false;
    let inDouble = false;
    for (let i = 0; i < line.length; i++) {
      const ch = line[i];
      if (ch === "'" && !inDouble) inSingle = !inSingle;
      else if (ch === '"' && !inSingle) inDouble = !inDouble;
      else if (ch === '#' && !inSingle && !inDouble && (i === 0 || /\s/.test(line[i - 1]))) {
        return line.slice(0, i).trimEnd();
      }
    }
    return line.trimEnd();
  };

  const unquote = (s) => s.trim().replace(/^(['"])(.*)\1$/, '$2');

  const parseFlowProps = (inner) => {
    const props = {};
    const pairRe = /([A-Za-z0-9._-]+)\s*:\s*(\[[^\]]*\]|[^,}]+)/g;
    let m;
    while ((m = pairRe.exec(inner))) {
      const key = m[1].trim();
      const rawVal = m[2].trim();
      if (rawVal.startsWith('[') && rawVal.endsWith(']')) {
        const items = rawVal.slice(1, -1).split(',').map((x) => unquote(x)).filter(Boolean);
        props[key] = items;
      } else if (rawVal === 'true' || rawVal === 'false') {
        props[key] = rawVal === 'true';
      } else {
        props[key] = unquote(rawVal);
      }
    }
    return props;
  };

  for (const rawLine of lines) {
    const line = stripComment(rawLine);
    if (!line.trim()) continue;
    const indent = line.length - line.trimStart().length;
    const trimmed = line.trim();

    if (indent === 0) {
      inTargets = trimmed === 'targets:';
      currentTarget = null;
      inEntitlements = false;
      inProperties = false;
      continue;
    }
    if (!inTargets) continue;

    if (indent === 2 && trimmed.endsWith(':')) {
      currentTarget = trimmed.slice(0, -1);
      inEntitlements = false;
      inProperties = false;
      currentAnchor = null;
      currentPropKey = null;
      continue;
    }
    if (!currentTarget) continue;

    if (indent === 4) {
      inProperties = false;
      currentPropKey = null;
      const entMatch = trimmed.match(/^entitlements:\s*(.*)$/);
      if (!entMatch) {
        inEntitlements = false;
        continue;
      }
      const rest = entMatch[1].trim();
      if (rest.startsWith('*')) {
        const alias = rest.slice(1).trim();
        result[currentTarget] = structuredClone(anchors[alias] || {});
        inEntitlements = false;
      } else {
        inEntitlements = true;
        result[currentTarget] = { path: null, properties: {} };
        currentAnchor = rest.startsWith('&') ? rest.slice(1).trim() : null;
        if (currentAnchor) anchors[currentAnchor] = result[currentTarget];
      }
      continue;
    }

    if (!inEntitlements) continue;

    if (indent === 6) {
      currentPropKey = null;
      const pathMatch = trimmed.match(/^path:\s*(.+)$/);
      if (pathMatch) {
        result[currentTarget].path = unquote(pathMatch[1]);
        continue;
      }
      const flowProps = trimmed.match(/^properties:\s*\{(.+)\}\s*$/);
      if (flowProps) {
        Object.assign(result[currentTarget].properties, parseFlowProps(flowProps[1]));
        inProperties = false;
        continue;
      }
      if (trimmed === 'properties:') {
        inProperties = true;
      }
      continue;
    }

    if (inProperties && indent >= 8) {
      const listItem = trimmed.match(/^-\s*(.+)$/);
      if (listItem && currentPropKey) {
        if (!Array.isArray(result[currentTarget].properties[currentPropKey])) {
          result[currentTarget].properties[currentPropKey] = [];
        }
        result[currentTarget].properties[currentPropKey].push(unquote(listItem[1]));
        continue;
      }
      const propMatch = trimmed.match(/^([A-Za-z0-9._-]+):\s*(.*)$/);
      if (propMatch) {
        currentPropKey = propMatch[1];
        const rawVal = propMatch[2].trim();
        if (!rawVal) {
          result[currentTarget].properties[currentPropKey] = [];
        } else if (rawVal.startsWith('[') && rawVal.endsWith(']')) {
          result[currentTarget].properties[currentPropKey] = rawVal.slice(1, -1).split(',').map((x) => unquote(x)).filter(Boolean);
        } else if (rawVal === 'true' || rawVal === 'false') {
          result[currentTarget].properties[currentPropKey] = rawVal === 'true';
        } else {
          result[currentTarget].properties[currentPropKey] = unquote(rawVal);
        }
      }
    }
  }

  return result;
}
