#!/usr/bin/env node
// JuiceWeb: a small, dependency-free HTTP server that exposes the JuiceFS mount to a browser
// (the Drive-style portal in ./public) and to the iPhone/iPad app through one JSON API.
//
//   node web/server.mjs            # serves http://127.0.0.1:8787
//
// Configuration (environment variables):
//   JUICEWEB_ROOT     mount point to serve                (default: from the JuiceBar launch agent, else ~/JuiceFS)
//   JUICEWEB_META     SQLite metadata file, for search/recents/trash paths (default: from the launch agent)
//   JUICEWEB_HOST     address to bind                     (default: 127.0.0.1)
//   JUICEWEB_PORT     port                                (default: 8787)
//   JUICEWEB_TOKEN    access token                        (default: generated once into ~/.juicefs/juiceweb-token)
//   JUICEWEB_BACKUPS  folder shown under Backups          (default: /Backups)
//   JUICEWEB_QUOTA    total bytes shown in the storage meter when the volume has no quota

import http from 'node:http';
import fs from 'node:fs';
import fsp from 'node:fs/promises';
import path from 'node:path';
import os from 'node:os';
import crypto from 'node:crypto';
import { pipeline } from 'node:stream/promises';
import zlib from 'node:zlib';
import { fileURLToPath } from 'node:url';

const HOME = os.homedir();
const HERE = path.dirname(fileURLToPath(import.meta.url));
const PUBLIC = path.join(HERE, 'public');
const STATE_DIR = path.join(HOME, '.juicefs');
const AGENT_PLIST = path.join(HOME, 'Library/LaunchAgents/com.falksinke.juicefs.plist');
const expand = p => (p && p.startsWith('~') ? path.join(HOME, p.slice(1)) : p);

// ---------- configuration ----------

function agentArguments() {
  try {
    const xml = fs.readFileSync(AGENT_PLIST, 'utf8');
    const block = xml.match(/<key>ProgramArguments<\/key>\s*<array>([\s\S]*?)<\/array>/);
    if (!block) return [];
    return [...block[1].matchAll(/<string>([\s\S]*?)<\/string>/g)].map(m =>
      m[1].replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"').replace(/&apos;/g, "'").replace(/&amp;/g, '&'));
  } catch { return []; }
}
const agent = agentArguments();               // [juicefs, mount, <meta-url>, <mount point>, ...flags]
const ROOT = path.resolve(expand(process.env.JUICEWEB_ROOT) || agent[3] || path.join(HOME, 'JuiceFS'));
const META = (() => {
  if (process.env.JUICEWEB_META) return expand(process.env.JUICEWEB_META);
  const url = agent[2] || '';
  if (url.startsWith('sqlite3://')) return url.slice('sqlite3://'.length).split('?')[0];
  const guess = path.join(STATE_DIR, 'space.db');
  return fs.existsSync(guess) ? guess : null;
})();
const HOST = process.env.JUICEWEB_HOST || '127.0.0.1';
const PORT = Number(process.env.JUICEWEB_PORT || 8787);
const BACKUPS = '/' + (process.env.JUICEWEB_BACKUPS || '/Backups').replace(/^\/+/, '');
const QUOTA = Number(process.env.JUICEWEB_QUOTA) || null;
const TOKEN = (() => {
  if (process.env.JUICEWEB_TOKEN) return process.env.JUICEWEB_TOKEN;
  const file = path.join(STATE_DIR, 'juiceweb-token');
  try { const t = fs.readFileSync(file, 'utf8').trim(); if (t) return t; } catch {}
  const t = crypto.randomBytes(24).toString('base64url');
  fs.mkdirSync(STATE_DIR, { recursive: true });
  fs.writeFileSync(file, t + '\n', { mode: 0o600 });
  return t;
})();
const SHARES_FILE = path.join(STATE_DIR, 'juiceweb-shares.json');
const CONTROL = new Set(['.trash', '.config', '.stats', '.accesslog', '.control']);
const SKIP_DIRS = new Set(['node_modules', '.git', '.svn', '.hg', '__pycache__', '.venv', '.cache', '.Trash', '.DS_Store']);
const TRASH_INODE = 0x7FFFFFFF10000000n;

// ---------- helpers ----------

class HttpError extends Error { constructor(status, message) { super(message); this.status = status; } }

/** Normalises an API path ("/Docs/a.pdf") and maps it inside ROOT; rejects anything that escapes. */
function resolvePath(p, { write = false, allowTrash = false } = {}) {
  if (typeof p !== 'string' || p === '') p = '/';
  if (p.includes('\0')) throw new HttpError(400, 'Invalid path.');
  const parts = p.split('/').filter(Boolean);
  if (parts.some(x => x === '..' || x === '.')) throw new HttpError(400, 'Invalid path.');
  if (parts.length && CONTROL.has(parts[0]) && !(allowTrash && parts[0] === '.trash'))
    throw new HttpError(403, 'That folder belongs to JuiceFS.');
  if (write && parts.length === 0) throw new HttpError(400, 'The root folder cannot be changed.');
  return { rel: '/' + parts.join('/'), abs: path.join(ROOT, ...parts), parts };
}

const MIME = {
  txt: 'text/plain; charset=utf-8', md: 'text/markdown; charset=utf-8', csv: 'text/csv; charset=utf-8', log: 'text/plain; charset=utf-8',
  json: 'application/json', xml: 'application/xml', yaml: 'text/yaml; charset=utf-8', yml: 'text/yaml; charset=utf-8',
  html: 'text/plain; charset=utf-8', htm: 'text/plain; charset=utf-8', js: 'text/plain; charset=utf-8', css: 'text/plain; charset=utf-8',
  svg: 'image/svg+xml', png: 'image/png', jpg: 'image/jpeg', jpeg: 'image/jpeg', gif: 'image/gif', webp: 'image/webp',
  heic: 'image/heic', heif: 'image/heif', avif: 'image/avif', bmp: 'image/bmp', ico: 'image/x-icon', tif: 'image/tiff', tiff: 'image/tiff',
  pdf: 'application/pdf', zip: 'application/zip', gz: 'application/gzip', tar: 'application/x-tar', '7z': 'application/x-7z-compressed',
  mp4: 'video/mp4', m4v: 'video/mp4', mov: 'video/quicktime', webm: 'video/webm', mkv: 'video/x-matroska',
  mp3: 'audio/mpeg', m4a: 'audio/mp4', aac: 'audio/aac', wav: 'audio/wav', flac: 'audio/flac', ogg: 'audio/ogg', opus: 'audio/ogg',
  doc: 'application/msword', docx: 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  xls: 'application/vnd.ms-excel', xlsx: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  ppt: 'application/vnd.ms-powerpoint', pptx: 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
  pages: 'application/x-iwork-pages-sffpages', numbers: 'application/x-iwork-numbers-sffnumbers', key: 'application/x-iwork-keynote-sffkey',
  woff: 'font/woff', woff2: 'font/woff2', ttf: 'font/ttf', otf: 'font/otf',
};
const extOf = name => { const i = name.lastIndexOf('.'); return i > 0 ? name.slice(i + 1).toLowerCase() : ''; };
const mimeOf = name => MIME[extOf(name)] || 'application/octet-stream';

let currentSizes = null; // set from the folder-size cache while a request builds entries
function entry(rel, st, extra = {}) {
  const name = rel === '/' ? '' : rel.slice(rel.lastIndexOf('/') + 1);
  const isDir = st.isDirectory();
  const out = { name, path: rel, isDir, size: isDir ? 0 : st.size, modified: st.mtime.toISOString(), ext: isDir ? '' : extOf(name), ...extra };
  if (isDir && currentSizes) { const t = currentSizes.get(Number(st.ino)); if (t) { out.size = t.bytes; out.items = t.files; } }
  return out;
}

function send(res, status, body, headers = {}) {
  const data = body === undefined ? '' : JSON.stringify(body);
  res.writeHead(status, { 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store', ...headers });
  res.end(data);
}

async function readJSON(req, limit = 1 << 20) {
  let size = 0; const chunks = [];
  for await (const c of req) { size += c.length; if (size > limit) throw new HttpError(413, 'Request too large.'); chunks.push(c); }
  if (!size) return {};
  try { return JSON.parse(Buffer.concat(chunks).toString('utf8')); } catch { throw new HttpError(400, 'Invalid JSON.'); }
}

function fsError(e) {
  if (e instanceof HttpError) return e;
  const map = { ENOENT: [404, 'Not found.'], EEXIST: [409, 'Something with that name already exists.'], ENOTDIR: [400, 'Not a folder.'],
    EISDIR: [400, 'That is a folder.'], EACCES: [403, 'Permission denied.'], EPERM: [403, 'Permission denied.'],
    ENOTEMPTY: [409, 'The folder is not empty.'], ENOSPC: [507, 'The volume is full.'], EXDEV: [400, 'Cannot move across volumes.'],
    ENOTCONN: [503, 'JuiceFS is not mounted.'], EIO: [502, 'JuiceFS reported an I/O error.'] };
  const [s, m] = map[e.code] || [500, e.message || 'Unexpected error.'];
  return new HttpError(s, m);
}

async function freeName(dirAbs, name) {
  const ext = path.extname(name), base = name.slice(0, name.length - ext.length);
  for (let i = 0; i < 1000; i++) {
    const candidate = i === 0 ? name : `${base} (${i})${ext}`;
    try { await fsp.lstat(path.join(dirAbs, candidate)); } catch (e) { if (e.code === 'ENOENT') return candidate; throw e; }
  }
  throw new HttpError(409, 'Could not find a free name.');
}

/** Link targets made by JuiceBar's ignore feature (~/Library/Application Support/JuiceBar/Ignored/...). */
const IGNORED_LINK = /(^|\/)Library\/Application Support\/JuiceBar\/Ignored(\/|$)/;

let ROOT_REAL = null;
/** Refuses symlinks that lead outside the volume. */
async function assertInside(abs) {
  ROOT_REAL ??= await fsp.realpath(ROOT).catch(() => ROOT);
  const real = await fsp.realpath(abs);
  if (real !== ROOT_REAL && !real.startsWith(ROOT_REAL + path.sep)) throw new HttpError(403, 'That link points outside the drive.');
}

const validName = n => typeof n === 'string' && n.length > 0 && n.length <= 255 && !n.includes('/') && !n.includes('\0') && n !== '.' && n !== '..';

// ---------- metadata (optional, read-only) ----------

let sqlite = null;
try { process.removeAllListeners('warning'); sqlite = await import('node:sqlite'); } catch { sqlite = null; }

function openMeta() {
  if (!sqlite || !META || !fs.existsSync(META)) return null;
  try { return new sqlite.DatabaseSync(META, { readOnly: true }); } catch { return null; }
}

/** Resolves an inode to a path relative to the mount, or null when it is in the trash or unknown. */
function inodePath(db, inode, cache = new Map()) {
  const stmt = db.prepare('SELECT parent, name FROM jfs_edge WHERE inode = ? LIMIT 1');
  const parts = []; let cur = BigInt(inode); const seen = new Set();
  while (cur !== 1n) {
    if (cache.has(cur)) { const p = cache.get(cur); if (p === null) return null; parts.unshift(p === '/' ? '' : p.slice(1)); cur = 1n; break; }
    if (seen.has(cur) || cur >= TRASH_INODE || parts.length > 256) return null;
    seen.add(cur);
    stmt.setReadBigInts(true);
    const row = stmt.get(cur);
    if (!row) return null;
    const name = Buffer.isBuffer(row.name) || row.name instanceof Uint8Array ? Buffer.from(row.name).toString('utf8') : String(row.name);
    parts.unshift(name);
    cur = BigInt(row.parent);
  }
  return '/' + parts.filter(Boolean).join('/');
}

// ---------- folder sizes ----------

// Recursive folder totals from the metadata: JuiceFS keeps per-folder usage of direct children in
// jfs_dir_stats (dir stats are on by default since 1.1). Children are rolled up into every ancestor.
// Without that table, file lengths from jfs_node are summed instead. Cached for a minute.
let sizeCache = null; // { at, map: Map<inodeNumber, {bytes, files}> }, refreshed in the background
let sizeBuilding = null;
function buildDirSizes() {
  const db = openMeta();
  if (!db) return null;
  try {
    const parentOf = new Map();
    const dirs = db.prepare(`SELECT parent, inode FROM jfs_edge WHERE type = 2 AND parent < ${TRASH_INODE} AND inode < ${TRASH_INODE}`);
    dirs.setReadBigInts(false);
    for (const r of dirs.iterate()) parentOf.set(Number(r.inode), Number(r.parent));
    const own = new Map(); // direct usage per folder
    const add = (dir, bytes, files) => { const o = own.get(dir) || { bytes: 0, files: 0 }; o.bytes += bytes; o.files += files; own.set(dir, o); };
    let usedStats = false;
    try {
      // Skip trash folders: their inode numbers don't fit in a JS number, and a throw halfway would
      // leave partial totals that the fallback below then counts a second time.
      const st = db.prepare(`SELECT inode, data_length, used_inodes FROM jfs_dir_stats WHERE inode < ${TRASH_INODE}`);
      for (const r of st.iterate()) { usedStats = true; add(Number(r.inode), Number(r.data_length), Number(r.used_inodes)); }
    } catch (e) { console.error('dir stats:', e.message); usedStats = false; own.clear(); }
    if (!usedStats) {
      const files = db.prepare(`SELECT e.parent AS parent, n.length AS length FROM jfs_edge e JOIN jfs_node n ON n.inode = e.inode WHERE e.type = 1 AND e.parent < ${TRASH_INODE}`);
      for (const r of files.iterate()) add(Number(r.parent), Number(r.length), 1);
    }
    const total = new Map();
    for (const [dir, o] of own) {
      // walk up to the root, adding this folder's own usage to itself and every ancestor
      let cur = dir; const seen = new Set();
      while (cur != null && !seen.has(cur)) {
        seen.add(cur);
        const t = total.get(cur) || { bytes: 0, files: 0 }; t.bytes += o.bytes; t.files += o.files; total.set(cur, t);
        if (cur === 1) break;
        cur = parentOf.get(cur);
      }
    }
    return { at: Date.now(), map: total, source: usedStats ? 'dir_stats' : 'nodes' };
  } catch (e) { console.error('folder sizes:', e.message); return null; }
  finally { db.close(); }
}
function dirSizes() {
  const stale = !sizeCache || Date.now() - sizeCache.at > 60000;
  if (stale && !sizeBuilding) {
    sizeBuilding = new Promise(r => setImmediate(() => { const v = buildDirSizes(); if (v) sizeCache = v; sizeBuilding = null; r(); }));
  }
  return sizeCache ? Promise.resolve(sizeCache) : (sizeBuilding || Promise.resolve(null)).then(() => sizeCache);
}

// ---------- walking fallback ----------

async function walk(visit, { deadline = 4000, limit = 300000 } = {}) {
  const until = Date.now() + deadline; let seen = 0;
  const queue = ['/'];
  while (queue.length && Date.now() < until && seen < limit) {
    const rel = queue.shift();
    let items; try { items = await fsp.readdir(path.join(ROOT, rel), { withFileTypes: true }); } catch { continue; }
    for (const d of items) {
      if (rel === '/' && CONTROL.has(d.name)) continue;
      if (SKIP_DIRS.has(d.name)) continue;
      const child = (rel === '/' ? '' : rel) + '/' + d.name; seen++;
      if (d.isDirectory()) queue.push(child);
      await visit(child, d);
    }
  }
}

// ---------- search ----------

function score(name, q) {
  const n = name.toLowerCase();
  const i = n.indexOf(q);
  if (i >= 0) return 1000 - i - (n.length - q.length) * 0.5 + (i === 0 ? 200 : 0);
  // fuzzy subsequence, rewarding consecutive runs
  let s = 0, run = 0, j = 0;
  for (let k = 0; k < n.length && j < q.length; k++) {
    if (n[k] === q[j]) { j++; run++; s += 5 + run * 3; } else run = 0;
  }
  return j === q.length ? s - n.length * 0.2 : -1;
}

let edgeCache = null; // { at, rows: [{parent, inode, name, type}] }
function loadEdges(db) {
  if (edgeCache && Date.now() - edgeCache.at < 30000) return edgeCache.rows;
  const stmt = db.prepare('SELECT parent, inode, name, type FROM jfs_edge');
  stmt.setReadBigInts(true);
  const rows = [];
  for (const r of stmt.iterate()) {
    if (r.parent >= TRASH_INODE || r.inode >= TRASH_INODE) continue;
    const name = typeof r.name === 'string' ? r.name : Buffer.from(r.name).toString('utf8');
    rows.push({ parent: r.parent, inode: r.inode, name, type: Number(r.type) });
  }
  edgeCache = { at: Date.now(), rows };
  return rows;
}

async function search(q, limit = 60) {
  q = q.trim().toLowerCase();
  if (!q) return [];
  const terms = q.split(/\s+/);
  const hits = [];
  const db = openMeta();
  if (db) {
    try {
      const ranked = [];
      for (const r of loadEdges(db)) {
        let s = 0;
        for (const t of terms) { const v = score(r.name, t); if (v < 0) { s = -1; break; } s += v; }
        if (s >= 0) ranked.push([s, r]);
      }
      ranked.sort((a, b) => b[0] - a[0]);
      const cache = new Map();
      for (const [, r] of ranked) {
        if (hits.length >= limit) break;
        const rel = inodePath(db, r.inode, cache);
        if (!rel) continue;
        const parts = rel.split('/');
        if (parts.some(p => SKIP_DIRS.has(p)) || CONTROL.has(parts[1])) continue;
        try { hits.push(entry(rel, await fsp.stat(path.join(ROOT, rel)))); } catch {}
      }
      return hits;
    } catch { /* fall through to walking */ } finally { db.close(); }
  }
  const ranked = [];
  await walk(async (rel, d) => {
    let s = 0;
    for (const t of terms) { const v = score(d.name, t); if (v < 0) { s = -1; break; } s += v; }
    if (s >= 0) ranked.push([s, rel]);
  });
  ranked.sort((a, b) => b[0] - a[0]);
  for (const [, rel] of ranked.slice(0, limit)) { try { hits.push(entry(rel, await fsp.stat(path.join(ROOT, rel)))); } catch {} }
  return hits;
}

// ---------- recents ----------

async function recents(limit = 50) {
  limit = Math.max(1, Math.min(500, limit));
  const db = openMeta();
  if (db) {
    try {
      const stmt = db.prepare(`SELECT e.inode AS inode FROM jfs_node n JOIN jfs_edge e ON e.inode = n.inode
        WHERE n.type = 1 AND e.parent < ${TRASH_INODE} ORDER BY n.mtime DESC LIMIT ?`);
      stmt.setReadBigInts(true);
      const cache = new Map(), out = [];
      for (const r of stmt.all(limit * 4)) {
        if (out.length >= limit) break;
        const rel = inodePath(db, r.inode, cache);
        if (!rel) continue;
        const parts = rel.split('/');
        if (parts.some(p => SKIP_DIRS.has(p) || p.startsWith('.')) || CONTROL.has(parts[1])) continue;
        try { out.push(entry(rel, await fsp.stat(path.join(ROOT, rel)))); } catch {}
      }
      return out;
    } catch { /* fall back */ } finally { db.close(); }
  }
  const files = [];
  await walk(async (rel, d) => {
    if (!d.isFile() || d.name.startsWith('.')) return;
    try { const st = await fsp.stat(path.join(ROOT, rel)); files.push(entry(rel, st)); } catch {}
  }, { deadline: 6000 });
  return files.sort((a, b) => b.modified.localeCompare(a.modified)).slice(0, limit);
}

// ---------- trash ----------

// JuiceFS keeps deleted entries in /.trash/<YYYY-MM-DD-HH>/<parentInode>-<inode>-<name> (UTC hour buckets).
async function trashList() {
  const base = path.join(ROOT, '.trash');
  let buckets; try { buckets = await fsp.readdir(base); } catch (e) { if (e.code === 'ENOENT') return []; throw fsError(e); }
  const db = openMeta(); const cache = new Map(); const out = [];
  try {
    for (const b of buckets.sort().reverse()) {
      const bm = b.match(/^(\d{4})-(\d{2})-(\d{2})-(\d{2})$/);
      let items; try { items = await fsp.readdir(path.join(base, b)); } catch { continue; }
      for (const raw of items) {
        const m = raw.match(/^(\d+)-(\d+)-(.+)$/);
        const name = m ? m[3] : raw;
        let st; try { st = await fsp.lstat(path.join(base, b, raw)); } catch { continue; }
        let originalPath = null;
        if (m && m[1] === '1') originalPath = '/' + name;
        else if (m && db) {
          try { const parent = inodePath(db, BigInt(m[1]), cache); if (parent) originalPath = (parent === '/' ? '' : parent) + '/' + name; } catch {}
        }
        const deletedAt = bm ? new Date(Date.UTC(+bm[1], +bm[2] - 1, +bm[3], +bm[4])).toISOString() : st.ctime.toISOString();
        out.push({ ...entry(`/.trash/${b}/${raw}`, st), name, deletedAt, originalPath });
      }
    }
  } finally { db?.close(); }
  return out.sort((a, b) => b.deletedAt.localeCompare(a.deletedAt) || a.name.localeCompare(b.name));
}

async function trashRestore(p) {
  const { abs, parts } = resolvePath(p, { allowTrash: true });
  if (parts[0] !== '.trash' || parts.length !== 3) throw new HttpError(400, 'Not a trash entry.');
  const m = parts[2].match(/^(\d+)-(\d+)-(.+)$/);
  const name = m ? m[3] : parts[2];
  let targetDir = '/';
  const db = openMeta();
  if (m && db) { try { targetDir = inodePath(db, BigInt(m[1])) || '/'; } catch {} finally { db.close(); } }
  else db?.close();
  let dirAbs = resolvePath(targetDir).abs;
  try { if (!(await fsp.stat(dirAbs)).isDirectory()) throw 0; } catch { targetDir = '/'; dirAbs = ROOT; }
  const finalName = await freeName(dirAbs, name);
  await fsp.rename(abs, path.join(dirAbs, finalName));
  const rel = (targetDir === '/' ? '' : targetDir) + '/' + finalName;
  return entry(rel, await fsp.stat(path.join(ROOT, rel)));
}

// ---------- shares ----------

function loadShares() { try { return JSON.parse(fs.readFileSync(SHARES_FILE, 'utf8')); } catch { return {}; } }
function saveShares(s) { fs.mkdirSync(STATE_DIR, { recursive: true }); fs.writeFileSync(SHARES_FILE, JSON.stringify(s, null, 2), { mode: 0o600 }); }
const origin = req => {
  const proto = req.headers['x-forwarded-proto'] || (req.socket.encrypted ? 'https' : 'http');
  return `${proto}://${req.headers['x-forwarded-host'] || req.headers.host}`;
};

// ---------- file streaming ----------

async function streamFile(req, res, abs, name, { download = false } = {}) {
  await assertInside(abs);
  const st = await fsp.stat(abs);
  if (st.isDirectory()) throw new HttpError(400, 'That is a folder.');
  const etag = `W/"${st.size.toString(16)}-${Math.floor(st.mtimeMs).toString(16)}"`;
  const headers = {
    'Content-Type': mimeOf(name), 'Accept-Ranges': 'bytes', 'Last-Modified': st.mtime.toUTCString(), ETag: etag,
    'Cache-Control': 'private, no-cache', 'X-Content-Type-Options': 'nosniff',
    'Content-Disposition': `${download ? 'attachment' : 'inline'}; filename*=UTF-8''${encodeURIComponent(name)}`,
    'Content-Security-Policy': "default-src 'none'; img-src 'self' data:; media-src 'self'; style-src 'unsafe-inline'; sandbox",
  };
  if (req.headers['if-none-match'] === etag) { res.writeHead(304, headers); return res.end(); }
  let start = 0, end = st.size - 1, status = 200;
  const range = req.headers.range && /^bytes=(\d*)-(\d*)$/.exec(req.headers.range);
  if (range && st.size > 0) {
    if (range[1] === '') { start = Math.max(0, st.size - Number(range[2])); }
    else { start = Number(range[1]); if (range[2] !== '') end = Math.min(end, Number(range[2])); }
    if (start > end || start >= st.size) { res.writeHead(416, { 'Content-Range': `bytes */${st.size}` }); return res.end(); }
    status = 206; headers['Content-Range'] = `bytes ${start}-${end}/${st.size}`;
  }
  headers['Content-Length'] = st.size === 0 ? 0 : end - start + 1;
  res.writeHead(status, headers);
  if (req.method === 'HEAD' || st.size === 0) return res.end();
  await pipeline(fs.createReadStream(abs, { start, end }), res).catch(() => {});
}

// ---------- folder zips ----------
// Streamed ZIP with STORE (no compression), so a 100 GB folder needs no temp file and little memory.
// Each file gets a data descriptor (its CRC is only known after reading it); ZIP64 records are added
// per entry and at the end only where a size, offset or the entry count needs them, so ordinary zips
// stay plain for Archive Utility.
const U32 = 0xFFFFFFFF;
function dosTime(d) {
  const y = Math.max(1980, d.getFullYear());
  return { time: (d.getHours() << 11) | (d.getMinutes() << 5) | (d.getSeconds() >> 1), date: ((y - 1980) << 9) | ((d.getMonth() + 1) << 5) | d.getDate() };
}
async function* zipEntries(roots) {
  for (const { abs, name } of roots) {
    await assertInside(abs);
    const st = await fsp.lstat(abs);
    if (st.isSymbolicLink()) continue;
    if (!st.isDirectory()) { yield { abs, name, st }; continue; }
    const stack = [{ abs, name, st }];
    while (stack.length) {
      const dir = stack.pop();
      yield { abs: dir.abs, name: dir.name + '/', st: dir.st, dir: true };
      let items; try { items = await fsp.readdir(dir.abs, { withFileTypes: true }); } catch { continue; }
      items.sort((a, b) => a.name.localeCompare(b.name));
      const sub = [];
      for (const d of items) {
        if (d.isSymbolicLink() || d.name === '.DS_Store' || d.name.startsWith('._') || d.name.endsWith('.juiceweb.part') || /\.juiceweb-[0-9a-f]{8}\.part$/.test(d.name)) continue;
        const childAbs = path.join(dir.abs, d.name);
        if (dir.abs === ROOT && CONTROL.has(d.name)) continue;
        let cst; try { cst = await fsp.lstat(childAbs); } catch { continue; }
        if (cst.isSymbolicLink()) continue;
        if (cst.isDirectory()) sub.push({ abs: childAbs, name: dir.name + '/' + d.name, st: cst });
        else if (cst.isFile()) yield { abs: childAbs, name: dir.name + '/' + d.name, st: cst };
      }
      for (let i = sub.length - 1; i >= 0; i--) stack.push(sub[i]);
    }
  }
}
// Reads small files ahead in parallel: on JuiceFS each uncached file costs an object-store round
// trip, so reading them one by one is slow. At most 16 files / 64 MB are held at a time.
async function* withReadAhead(entries, { maxFiles = 16, maxBytes = 64 << 20, small = 8 << 20 } = {}) {
  const queue = []; let held = 0;
  const it = entries[Symbol.asyncIterator]();
  let done = false;
  const fill = async () => {
    while (!done && queue.length < maxFiles && held < maxBytes) {
      const { value, done: end } = await it.next();
      if (end) { done = true; break; }
      if (!value.dir && value.st.size > 0 && value.st.size <= small) {
        held += value.st.size;
        value.data = fsp.readFile(value.abs).catch(() => null);
      }
      queue.push(value);
    }
  };
  try {
    while (true) {
      await fill();
      if (!queue.length) return;
      const e = queue.shift();
      if (e.data) { const buf = await e.data; held -= e.st.size; e.data = buf; }
      yield e;
    }
  } finally { await it.return?.(); }
}
async function streamZip(req, res, paths) {
  if (!paths.length) throw new HttpError(400, 'Nothing to download.');
  const roots = [];
  const used = new Set();
  for (const p of paths) {
    const { abs, rel, parts } = resolvePath(p);
    if (!parts.length) throw new HttpError(400, 'Choose a folder to download, not the whole drive.');
    await assertInside(abs);
    await fsp.lstat(abs).catch(e => { throw fsError(e); });
    let name = path.basename(rel), n = 1;
    while (used.has(name)) name = `${path.basename(rel)} (${n++})`;
    used.add(name); roots.push({ abs, name });
  }
  const zipName = paths.length === 1 ? `${roots[0].name}.zip` : `JuiceDrive ${paths.length} items.zip`;
  res.writeHead(200, {
    'Content-Type': 'application/zip', 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff',
    'Content-Disposition': `attachment; filename*=UTF-8''${encodeURIComponent(zipName)}`,
  });
  let closed = false;
  res.on('close', () => { closed = true; });
  let offset = 0;
  const write = async buf => {
    if (closed) throw new Error('client gone');
    offset += buf.length;
    if (!res.write(buf)) await new Promise(r => {   // wait for drain, or stop if the client hangs up
      const done = () => { res.off('drain', done); res.off('close', done); r(); };
      res.on('drain', done); res.on('close', done);
    });
  };
  const central = [];
  try {
    for await (const e of withReadAhead(zipEntries(roots))) {
      const nameBuf = Buffer.from(e.name, 'utf8');
      const { time, date } = dosTime(e.st.mtime);
      const size = e.dir ? 0 : e.st.size;
      const start = offset;
      const z64 = size >= U32;           // a ZIP64 local header is needed when the size itself overflows
      const flags = 0x0800 | (e.dir ? 0 : 0x0008);
      const extra = z64 ? Buffer.alloc(20) : Buffer.alloc(0);
      if (z64) { extra.writeUInt16LE(1, 0); extra.writeUInt16LE(16, 2); }  // sizes follow in the descriptor
      const lh = Buffer.alloc(30);
      lh.writeUInt32LE(0x04034b50, 0); lh.writeUInt16LE(z64 ? 45 : 20, 4); lh.writeUInt16LE(flags, 6); lh.writeUInt16LE(0, 8);
      lh.writeUInt16LE(time, 10); lh.writeUInt16LE(date, 12); lh.writeUInt32LE(0, 14);
      lh.writeUInt32LE(z64 ? U32 : 0, 18); lh.writeUInt32LE(z64 ? U32 : 0, 22);
      lh.writeUInt16LE(nameBuf.length, 26); lh.writeUInt16LE(extra.length, 28);
      await write(Buffer.concat([lh, nameBuf, extra]));
      let crc = 0, n = 0;
      if (!e.dir && size > 0 && e.data !== undefined) {
        const buf = e.data ? (e.data.length >= size ? e.data.subarray(0, size) : Buffer.concat([e.data, Buffer.alloc(size - e.data.length)])) : Buffer.alloc(size);
        crc = zlib.crc32(buf); n = size; await write(buf);
      } else if (!e.dir && size > 0) {
        // Read exactly the size we announced; a file that shrinks mid-read is padded so the archive stays valid.
        const rs = fs.createReadStream(e.abs, { start: 0, end: size - 1, highWaterMark: 1 << 20 });
        try { for await (const chunk of rs) { crc = zlib.crc32(chunk, crc); n += chunk.length; await write(chunk); } }
        catch (err) { rs.destroy(); if (closed) throw err; }
        if (n < size) { const pad = Buffer.alloc(size - n); crc = zlib.crc32(pad, crc); n = size; await write(pad); }
      }
      if (!e.dir) {
        const dd = Buffer.alloc(z64 ? 24 : 16);
        dd.writeUInt32LE(0x08074b50, 0); dd.writeUInt32LE(crc >>> 0, 4);
        if (z64) { dd.writeBigUInt64LE(BigInt(n), 8); dd.writeBigUInt64LE(BigInt(n), 16); }
        else { dd.writeUInt32LE(n, 8); dd.writeUInt32LE(n, 12); }
        await write(dd);
      }
      central.push({ nameBuf, time, date, flags, crc: crc >>> 0, size: n, start, dir: !!e.dir, mode: e.st.mode & 0o7777 });
    }
    const cdStart = offset;
    for (const c of central) {
      const needSize = c.size >= U32, needOff = c.start >= U32;
      const x = [];
      if (needSize) x.push(BigInt(c.size), BigInt(c.size));
      if (needOff) x.push(BigInt(c.start));
      const extra = Buffer.alloc(x.length ? 4 + 8 * x.length : 0);
      if (x.length) { extra.writeUInt16LE(1, 0); extra.writeUInt16LE(8 * x.length, 2); x.forEach((v, i) => extra.writeBigUInt64LE(v, 4 + 8 * i)); }
      const z64 = x.length > 0;
      const ch = Buffer.alloc(46);
      ch.writeUInt32LE(0x02014b50, 0); ch.writeUInt16LE((3 << 8) | 45, 4); ch.writeUInt16LE(z64 ? 45 : 20, 6);
      ch.writeUInt16LE(c.flags, 8); ch.writeUInt16LE(0, 10); ch.writeUInt16LE(c.time, 12); ch.writeUInt16LE(c.date, 14);
      ch.writeUInt32LE(c.crc, 16); ch.writeUInt32LE(needSize ? U32 : c.size, 20); ch.writeUInt32LE(needSize ? U32 : c.size, 24);
      ch.writeUInt16LE(c.nameBuf.length, 28); ch.writeUInt16LE(extra.length, 30); ch.writeUInt16LE(0, 32);
      ch.writeUInt16LE(0, 34); ch.writeUInt16LE(0, 36);
      ch.writeUInt32LE((((c.dir ? 0o040000 : 0o100000) | (c.mode || (c.dir ? 0o755 : 0o644))) << 16 | (c.dir ? 0x10 : 0)) >>> 0, 38);
      ch.writeUInt32LE(needOff ? U32 : c.start, 42);
      await write(Buffer.concat([ch, c.nameBuf, extra]));
    }
    const cdSize = offset - cdStart, count = central.length;
    if (count >= 0xFFFF || cdSize >= U32 || cdStart >= U32) {
      const z64At = offset;
      const r = Buffer.alloc(56);
      r.writeUInt32LE(0x06064b50, 0); r.writeBigUInt64LE(44n, 4); r.writeUInt16LE((3 << 8) | 45, 12); r.writeUInt16LE(45, 14);
      r.writeUInt32LE(0, 16); r.writeUInt32LE(0, 20); r.writeBigUInt64LE(BigInt(count), 24); r.writeBigUInt64LE(BigInt(count), 32);
      r.writeBigUInt64LE(BigInt(cdSize), 40); r.writeBigUInt64LE(BigInt(cdStart), 48);
      const loc = Buffer.alloc(20);
      loc.writeUInt32LE(0x07064b50, 0); loc.writeUInt32LE(0, 4); loc.writeBigUInt64LE(BigInt(z64At), 8); loc.writeUInt32LE(1, 16);
      await write(Buffer.concat([r, loc]));
    }
    const end = Buffer.alloc(22);
    end.writeUInt32LE(0x06054b50, 0);
    end.writeUInt16LE(Math.min(count, 0xFFFF), 8); end.writeUInt16LE(Math.min(count, 0xFFFF), 10);
    end.writeUInt32LE(Math.min(cdSize, U32), 12); end.writeUInt32LE(Math.min(cdStart, U32), 16);
    await write(end);
    res.end();
  } catch (err) {
    if (!closed) console.error('zip:', err.message);
    res.destroy();
  }
}

async function receiveFile(req, p, { mkdirs = false, overwrite = true } = {}) {
  const { abs, rel } = resolvePath(p, { write: true });
  const dir = path.dirname(abs);
  if (mkdirs) await fsp.mkdir(dir, { recursive: true });
  try { if ((await fsp.stat(abs)).isDirectory()) throw new HttpError(409, 'A folder with that name already exists.'); }
  catch (e) { if (e.code !== 'ENOENT') throw e; }
  if (!overwrite) { try { await fsp.lstat(abs); throw new HttpError(409, 'Something with that name already exists.'); } catch (e) { if (e.code !== 'ENOENT') throw e; } }
  const tmp = path.join(dir, `.${path.basename(abs)}.juiceweb-${crypto.randomBytes(4).toString('hex')}.part`);
  try {
    await pipeline(req, fs.createWriteStream(tmp, { flags: 'wx' }));
    const mtime = Number(req.headers['x-mtime']);
    if (mtime > 0) await fsp.utimes(tmp, new Date(), new Date(mtime));
    await fsp.rename(tmp, abs);
  } catch (e) { await fsp.rm(tmp, { force: true }).catch(() => {}); throw e; }
  return entry(rel, await fsp.stat(abs));
}

/** Resumable, chunked upload: PUT /api/file?path=&upload=<id>&offset=<n>&total=<bytes>.
 *  Chunks append to a hidden part file; the last one renames it into place. Keeps each request
 *  small, which suits proxies with body-size or time limits (such as the Vercel front end). */
async function receiveChunk(req, p, { id, offset, total, mkdirs = false, mtime = 0 }) {
  if (!/^[A-Za-z0-9_-]{8,64}$/.test(id || '')) throw new HttpError(400, 'Invalid upload id.');
  if (!(offset >= 0) || !(total >= 0) || offset > total) throw new HttpError(400, 'Invalid offset.');
  const { abs, rel } = resolvePath(p, { write: true });
  const dir = path.dirname(abs);
  if (mkdirs) await fsp.mkdir(dir, { recursive: true });
  try { if ((await fsp.stat(abs)).isDirectory()) throw new HttpError(409, 'A folder with that name already exists.'); }
  catch (e) { if (e.code !== 'ENOENT') throw e; }
  const tmp = path.join(dir, `.${path.basename(abs)}.juiceweb-${id}.part`);
  if (offset === 0) await fsp.writeFile(tmp, '');
  let have; try { have = (await fsp.stat(tmp)).size; } catch { throw new HttpError(409, 'Upload expired; start again.'); }
  if (have !== offset) { const e = new HttpError(409, 'Out of order chunk.'); e.extra = { received: have }; throw e; }
  await pipeline(req, fs.createWriteStream(tmp, { flags: 'r+', start: offset }));
  const size = (await fsp.stat(tmp)).size;
  if (size > total) { await fsp.rm(tmp, { force: true }); throw new HttpError(400, 'More data than announced.'); }
  if (size < total) return { received: size, done: false };
  if (mtime > 0) await fsp.utimes(tmp, new Date(), new Date(mtime));
  await fsp.rename(tmp, abs);
  return { ...entry(rel, await fsp.stat(abs)), received: size, done: true };
}

// ---------- auth ----------

function cookies(req) {
  const out = {};
  for (const part of (req.headers.cookie || '').split(';')) { const i = part.indexOf('='); if (i > 0) out[part.slice(0, i).trim()] = decodeURIComponent(part.slice(i + 1).trim()); }
  return out;
}
const safeEqual = (a, b) => { const x = Buffer.from(String(a)), y = Buffer.from(String(b)); return x.length === y.length && crypto.timingSafeEqual(x, y); };
function authorize(req) {
  const h = req.headers.authorization || '';
  if (h.startsWith('Bearer ') && safeEqual(h.slice(7).trim(), TOKEN)) return 'bearer';
  const c = cookies(req).juiceweb;
  if (c && safeEqual(c, TOKEN)) return 'cookie';
  return null;
}
const failures = new Map(); // ip -> {count, until}
function throttled(ip) { const f = failures.get(ip); return f && f.until > Date.now() && f.count >= 10; }
function recordFailure(ip) {
  const f = failures.get(ip) || { count: 0, until: 0 };
  if (f.until < Date.now()) f.count = 0;
  f.count++; f.until = Date.now() + 10 * 60 * 1000; failures.set(ip, f);
}

// ---------- static files ----------

async function serveStatic(req, res, url) {
  const file = url.pathname === '/' ? '/index.html' : url.pathname;
  const abs = path.resolve(PUBLIC, '.' + file);
  if (!abs.startsWith(PUBLIC + path.sep)) throw new HttpError(404, 'Not found.');
  let data; try { data = await fsp.readFile(abs); } catch { throw new HttpError(404, 'Not found.'); }
  const type = { '.html': 'text/html; charset=utf-8', '.css': 'text/css; charset=utf-8', '.js': 'text/javascript; charset=utf-8',
    '.svg': 'image/svg+xml', '.ttf': 'font/ttf', '.webmanifest': 'application/manifest+json', '.png': 'image/png' }[path.extname(abs)] || 'application/octet-stream';
  res.writeHead(200, { 'Content-Type': type, 'Cache-Control': 'no-cache', 'X-Content-Type-Options': 'nosniff',
    ...(type.startsWith('text/html') ? { 'Content-Security-Policy': "default-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' blob: data:; media-src 'self' blob:; frame-src 'self'; object-src 'none'; base-uri 'none'", 'X-Frame-Options': 'DENY' } : {}) });
  res.end(data);
}

// ---------- router ----------

async function handle(req, res) {
  const url = new URL(req.url, 'http://localhost');
  const q = url.searchParams;
  // Behind a local tunnel (Tailscale Funnel) every request arrives from loopback; use the forwarded client.
  const loopback = /^(::1|127\.|::ffff:127\.)/.test(req.socket.remoteAddress || '');
  const ip = loopback && req.headers['x-forwarded-for'] ? String(req.headers['x-forwarded-for']).split(',')[0].trim() : req.socket.remoteAddress;

  if (!url.pathname.startsWith('/api/') && !url.pathname.startsWith('/s/')) {
    if (req.method !== 'GET' && req.method !== 'HEAD') throw new HttpError(405, 'Method not allowed.');
    return serveStatic(req, res, url);
  }

  // Public share links.
  if (url.pathname.startsWith('/s/')) {
    const share = loadShares()[url.pathname.slice(3)];
    if (!share) throw new HttpError(404, 'This link is no longer shared.');
    const { abs, rel } = resolvePath(share.path);
    return streamFile(req, res, abs, path.basename(rel), { download: q.get('download') === '1' });
  }

  if (url.pathname === '/api/login' && req.method === 'POST') {
    if (throttled(ip)) throw new HttpError(429, 'Too many attempts. Try again in a few minutes.');
    const { token } = await readJSON(req);
    if (!token || !safeEqual(token.trim(), TOKEN)) { recordFailure(ip); throw new HttpError(401, 'That token is not right.'); }
    const secure = req.headers['x-forwarded-proto'] === 'https' ? '; Secure' : '';
    return send(res, 200, { ok: true }, { 'Set-Cookie': `juiceweb=${encodeURIComponent(TOKEN)}; HttpOnly; SameSite=Strict; Path=/; Max-Age=31536000${secure}` });
  }
  if (url.pathname === '/api/logout') return send(res, 200, { ok: true }, { 'Set-Cookie': 'juiceweb=; HttpOnly; SameSite=Strict; Path=/; Max-Age=0' });

  const auth = authorize(req);
  if (!auth) { if (req.headers.authorization) recordFailure(ip); throw new HttpError(401, 'Sign in first.'); }
  // Cookie-authenticated writes must come from our own page (SameSite plus a header a form cannot set).
  if (auth === 'cookie' && !['GET', 'HEAD'].includes(req.method) && req.headers['x-juiceweb'] !== '1') throw new HttpError(403, 'Missing request header.');

  const route = `${req.method} ${url.pathname}`;
  if (['GET /api/list', 'GET /api/search', 'GET /api/stat'].includes(route)) { const sz = await dirSizes(); if (sz) currentSizes = sz.map; }
  switch (route) {
    case 'GET /api/info':
      return send(res, 200, { root: ROOT, mounted: await isMounted(), metadata: Boolean(openMetaProbe()), backups: BACKUPS, managedLogin: req.headers['x-juiceweb-proxy'] === 'vercel', version: 1 });

    case 'GET /api/list': {
      const { abs, rel } = resolvePath(q.get('path') || '/');
      await assertInside(abs);
      const st = await fsp.stat(abs);
      if (!st.isDirectory()) throw new HttpError(400, 'Not a folder.');
      const items = await fsp.readdir(abs, { withFileTypes: true });
      const showHidden = q.get('hidden') === '1';
      const entries = [];
      await Promise.all(items.map(async d => {
        if (rel === '/' && CONTROL.has(d.name)) return;
        if (!showHidden && (d.name.startsWith('.') || d.name.endsWith('.juiceweb.part'))) return;
        const childRel = (rel === '/' ? '' : rel) + '/' + d.name;
        const childAbs = path.join(abs, d.name);
        if (d.isSymbolicLink()) {
          // JuiceBar's ignore feature swaps folders like node_modules for links into local Mac storage.
          // Those never reach the drive, so show them as "ignored" instead of as broken or escaping links.
          const target = await fsp.readlink(childAbs).catch(() => '');
          if (IGNORED_LINK.test(target)) {
            const lst = await fsp.lstat(childAbs).catch(() => null);
            if (lst) entries.push({ ...entry(childRel, lst), isDir: true, ext: '', size: 0, ignored: true });
            return;
          }
          try { await assertInside(childAbs); } catch { return; } // links that lead off the drive can't be opened here
        }
        try { entries.push(entry(childRel, await fsp.stat(childAbs))); } catch {}
      }));
      entries.sort((a, b) => (b.isDir - a.isDir) || a.name.localeCompare(b.name, undefined, { numeric: true, sensitivity: 'base' }));
      return send(res, 200, { path: rel, entries });
    }

    case 'GET /api/stat': {
      const { abs, rel } = resolvePath(q.get('path') || '/');
      return send(res, 200, entry(rel, await fsp.stat(abs)));
    }

    case 'HEAD /api/file':
    case 'GET /api/thumb':
    case 'GET /api/file': {
      const { abs, rel } = resolvePath(q.get('path'), { allowTrash: true });
      return streamFile(req, res, abs, path.basename(rel), { download: q.get('download') === '1' });
    }

    case 'GET /api/zip':
      return streamZip(req, res, q.getAll('path'));

    case 'PUT /api/file':
      if (q.get('upload')) return send(res, 200, await receiveChunk(req, q.get('path'), {
        id: q.get('upload'), offset: Number(q.get('offset')), total: Number(q.get('total')),
        mkdirs: q.get('mkdirs') === '1', mtime: Number(req.headers['x-mtime']) }));
      return send(res, 201, await receiveFile(req, q.get('path'), { mkdirs: q.get('mkdirs') === '1', overwrite: q.get('overwrite') !== '0' }));

    case 'DELETE /api/file': {
      const { abs } = resolvePath(q.get('path'), { write: true });
      await fsp.rm(abs, { recursive: true });   // JuiceFS moves deleted entries into /.trash when trash is enabled
      for (const [id, s] of Object.entries(loadShares())) if (s.path === resolvePath(q.get('path')).rel) { const all = loadShares(); delete all[id]; saveShares(all); }
      res.writeHead(204); return res.end();
    }

    case 'POST /api/mkdir': {
      const { abs, rel } = resolvePath(q.get('path'), { write: true });
      if (!validName(path.basename(abs))) throw new HttpError(400, 'Invalid folder name.');
      await fsp.mkdir(abs);
      return send(res, 201, entry(rel, await fsp.stat(abs)));
    }

    case 'POST /api/move': {
      const body = await readJSON(req);
      const from = resolvePath(body.from, { write: true });
      const to = resolvePath(body.to, { write: true });
      if (!validName(path.basename(to.abs))) throw new HttpError(400, 'Invalid name.');
      if ((to.rel + '/').startsWith(from.rel + '/')) throw new HttpError(400, 'A folder cannot be moved into itself.');
      if (from.rel.toLowerCase() !== to.rel.toLowerCase()) {
        try { await fsp.lstat(to.abs); throw new HttpError(409, 'Something with that name already exists.'); } catch (e) { if (e.code !== 'ENOENT') throw e; }
      }
      await fsp.rename(from.abs, to.abs);
      const shares = loadShares(); let changed = false;
      for (const s of Object.values(shares)) if (s.path === from.rel) { s.path = to.rel; changed = true; }
      if (changed) saveShares(shares);
      return send(res, 200, entry(to.rel, await fsp.stat(to.abs)));
    }

    case 'GET /api/trash':
      return send(res, 200, { path: '/.trash', entries: await trashList() });

    case 'POST /api/trash/restore': {
      const body = await readJSON(req);
      return send(res, 200, await trashRestore(body.path));
    }

    case 'GET /api/recents':
      return send(res, 200, { entries: await recents(Number(q.get('limit')) || 50) });

    case 'GET /api/search':
      return send(res, 200, { query: q.get('q') || '', entries: await search(q.get('q') || '', Math.min(200, Number(q.get('limit')) || 60)) });

    case 'GET /api/usage': {
      const s = await fsp.statfs(ROOT);
      let total = s.blocks * s.bsize; const used = (s.blocks - s.bfree) * s.bsize;
      if (total >= 2 ** 50) total = null;           // JuiceFS reports 1 PiB when the volume has no quota
      const files = s.files >= 2 ** 40 || !s.files ? null : s.files - s.ffree;
      return send(res, 200, { usedBytes: used, totalBytes: QUOTA || total, files });
    }

    case 'GET /api/shares': {
      const shares = loadShares(); const out = [];
      for (const [id, s] of Object.entries(shares)) {
        let st = null; try { st = await fsp.stat(resolvePath(s.path).abs); } catch {}
        out.push({ id, url: `${origin(req)}/s/${id}`, created: s.created, ...(st ? entry(s.path, st) : { path: s.path, name: path.basename(s.path), missing: true }) });
      }
      return send(res, 200, { entries: out.sort((a, b) => b.created.localeCompare(a.created)) });
    }

    case 'POST /api/share': {
      const body = await readJSON(req);
      const { abs, rel } = resolvePath(body.path, { write: true });
      if ((await fsp.stat(abs)).isDirectory()) throw new HttpError(400, 'Only files can be shared by link.');
      const shares = loadShares();
      let id = Object.keys(shares).find(k => shares[k].path === rel);
      if (!id) { id = crypto.randomBytes(12).toString('base64url'); shares[id] = { path: rel, created: new Date().toISOString() }; saveShares(shares); }
      return send(res, 200, { id, url: `${origin(req)}/s/${id}`, path: rel });
    }

    case 'DELETE /api/share': {
      const shares = loadShares(); delete shares[q.get('id')]; saveShares(shares);
      res.writeHead(204); return res.end();
    }
  }
  throw new HttpError(404, 'Unknown endpoint.');
}

function openMetaProbe() { const db = openMeta(); db?.close(); return db; }
async function isMounted() {
  try { const s = await fsp.statfs(ROOT); const parent = await fsp.statfs(path.dirname(ROOT)); return s.type !== parent.type || s.blocks !== parent.blocks; } catch { return false; }
}

const server = http.createServer((req, res) => {
  handle(req, res).catch(e => {
    const err = fsError(e);
    if (err.status >= 500) console.error(new Date().toISOString(), req.method, req.url, e);
    if (res.headersSent) return res.destroy();
    send(res, err.status, { error: err.message, ...(e.extra || {}) });
  });
});
server.requestTimeout = 0;   // large uploads can take a while
server.listen(PORT, HOST, () => {
  console.log(`JuiceWeb serving ${ROOT} on http://${HOST}:${PORT}`);
  console.log(`Metadata: ${META && sqlite ? META : 'not used (search and recents walk the mount)'}`);
  if (!process.env.JUICEWEB_TOKEN) console.log(`Token: ${path.join(STATE_DIR, 'juiceweb-token')}`);
});
