'use strict';
// JuiceFS Drive: the browser portal for the JuiceWeb server (web/server.mjs).

const $ = s => document.querySelector(s);
const $$ = s => [...document.querySelectorAll(s)];
const esc = s => String(s).replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
const isMac = /Mac|iPhone|iPad/.test(navigator.platform) || /Mac OS/.test(navigator.userAgent);

// ---------- icons (stroke icons in the style of Lucide, MIT) ----------
const stroke = d => `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round">${d}</svg>`;
const ICONS = {
  drive: `<svg viewBox="0 0 24 24"><path fill="currentColor" d="M2.5 6.5A2.5 2.5 0 0 1 5 4h4.2a2 2 0 0 1 1.4.6L12.2 6H19a2.5 2.5 0 0 1 2.5 2.5v9A2.5 2.5 0 0 1 19 20H5a2.5 2.5 0 0 1-2.5-2.5z"/></svg>`,
  backups: stroke('<path d="M3 12a9 9 0 1 0 3-6.7L3 8"/><path d="M3 3v5h5"/><path d="M12 7v5l3 2"/>'),
  shared: stroke('<path d="M16 20v-1.5a3.5 3.5 0 0 0-3.5-3.5h-5A3.5 3.5 0 0 0 4 18.5V20"/><circle cx="10" cy="8" r="3.5"/><path d="M20 20v-1.5a3.5 3.5 0 0 0-2.5-3.35"/><path d="M15.5 4.65a3.5 3.5 0 0 1 0 6.7"/>'),
  recents: stroke('<circle cx="12" cy="12" r="9"/><path d="M12 7v5l3 2"/>'),
  trash: stroke('<path d="M4 6h16"/><path d="M9 6V4h6v2"/><path d="M6 6l1 14h10l1-14"/><path d="M10 10v6M14 10v6"/>'),
  search: stroke('<circle cx="11" cy="11" r="7"/><path d="m20 20-3.5-3.5"/>'),
  upload: stroke('<path d="M12 16V4"/><path d="m7 9 5-5 5 5"/><path d="M4 16v3a1 1 0 0 0 1 1h14a1 1 0 0 0 1-1v-3"/>'),
  download: stroke('<path d="M12 4v12"/><path d="m7 11 5 5 5-5"/><path d="M4 16v3a1 1 0 0 0 1 1h14a1 1 0 0 0 1-1v-3"/>'),
  folderPlus: stroke('<path d="M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/><path d="M12 10v6M9 13h6"/>'),
  folder: stroke('<path d="M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/>'),
  file: stroke('<path d="M14 3H7a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2V8z"/><path d="M14 3v5h5"/>'),
  x: stroke('<path d="M18 6 6 18M6 6l12 12"/>'),
  chevronDown: stroke('<path d="m6 9 6 6 6-6"/>'),
  chevronRight: stroke('<path d="m9 6 6 6-6 6"/>'),
  chevronLeft: stroke('<path d="m15 6-6 6 6 6"/>'),
  arrowUp: stroke('<path d="M12 19V5M6 11l6-6 6 6"/>'),
  arrowDown: stroke('<path d="M12 5v14M6 13l6 6 6-6"/>'),
  more: `<svg viewBox="0 0 24 24" fill="currentColor"><circle cx="5" cy="12" r="1.7"/><circle cx="12" cy="12" r="1.7"/><circle cx="19" cy="12" r="1.7"/></svg>`,
  check: stroke('<path d="m5 12 5 5L20 7"/>'),
  clock: stroke('<circle cx="12" cy="12" r="9"/><path d="M12 7v5l3 2"/>'),
  spinner: `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round"><path d="M12 3a9 9 0 1 0 9 9"/></svg>`,
  menu: stroke('<path d="M4 7h16M4 12h16M4 17h16"/>'),
  pencil: stroke('<path d="M4 20h4L19 9l-4-4L4 16z"/><path d="m13.5 6.5 4 4"/>'),
  link: stroke('<path d="M10 14a4 4 0 0 0 5.66 0l3-3a4 4 0 0 0-5.66-5.66l-1 1"/><path d="M14 10a4 4 0 0 0-5.66 0l-3 3a4 4 0 0 0 5.66 5.66l1-1"/>'),
  restore: stroke('<path d="M3 12a9 9 0 1 0 3-6.7L3 8"/><path d="M3 3v5h5"/>'),
  open: stroke('<path d="M14 4h6v6"/><path d="M20 4 10 14"/><path d="M19 14v5a1 1 0 0 1-1 1H5a1 1 0 0 1-1-1V6a1 1 0 0 1 1-1h5"/>'),
  users: stroke('<circle cx="9" cy="9" r="3"/><circle cx="17" cy="10" r="2.3"/><path d="M3.5 19a5.5 5.5 0 0 1 11 0M14.5 19a4 4 0 0 1 6.5-3"/>'),
};
const icon = name => `<span data-icon="${name}">${ICONS[name] || ''}</span>`;
function paintIcons(root = document) { for (const el of root.querySelectorAll('[data-icon]')) if (!el.firstChild) el.innerHTML = ICONS[el.dataset.icon] || ''; }

// File-type artwork: a light-blue folder and paper documents with a coloured mark, like the reference design.
const FOLDER_SVG = `<svg viewBox="0 0 50 50"><path d="M4 12a4 4 0 0 1 4-4h10.5a3 3 0 0 1 2.2 1l2.6 2.8H42a4 4 0 0 1 4 4V38a4 4 0 0 1-4 4H8a4 4 0 0 1-4-4z" fill="var(--folder-dark)"/><path d="M4 18a4 4 0 0 1 4-4h34a4 4 0 0 1 4 4v20a4 4 0 0 1-4 4H8a4 4 0 0 1-4-4z" fill="var(--folder)"/></svg>`;
const TYPES = [
  [/^pdf$/, '#e5484d', 'PDF'], [/^(docx?|pages|rtf|odt)$/, '#2b6ce5', 'W'], [/^(xlsx?|csv|numbers|ods|tsv)$/, '#1f9d55', 'X'],
  [/^(pptx?|key|odp)$/, '#ea6a2f', 'P'], [/^(zip|gz|tgz|tar|7z|rar|bz2|xz|dmg|iso)$/, '#8b8b94', 'ZIP'],
  [/^(mp4|m4v|mov|webm|mkv|avi)$/, '#8b5cf6', '▶'], [/^(mp3|m4a|aac|wav|flac|ogg|opus|aiff?)$/, '#ec4899', '♪'],
  [/^(png|jpe?g|gif|webp|heic|heif|avif|bmp|tiff?|svg|raw|cr2|nef|dng)$/, '#14b8a6', 'IMG'],
  [/^(fig|sketch|xd|psd|ai)$/, '#a259ff', '◆'],
  [/^(js|mjs|ts|tsx|jsx|py|rb|go|rs|swift|java|kt|c|h|cpp|cs|php|sh|json|yaml|yml|toml|xml|html|css|sql)$/, '#52525b', '</>'],
  [/^(txt|md|log)$/, '#71717a', 'TXT'],
];
// Drawn glyphs, drawn around (25.5, 27) and lifted 2 so they centre on the badge; text glyphs like ▶ sit off-centre in most fonts.
const GLYPHS = {
  '▶': '<path d="M23 23.2v7.6a.6.6 0 0 0 .9.5l5.9-3.8a.6.6 0 0 0 0-1l-5.9-3.8a.6.6 0 0 0-.9.5z" fill="#fff"/>',
  '♪': '<path d="M27.6 22.5v6.3a2 2 0 1 1-1.2-1.8v-4.2a.8.8 0 0 1 .6-.8l2.4-.6v1.5z" fill="#fff"/>',
  '◆': '<path d="M25.5 23l4 4-4 4-4-4z" fill="#fff"/>',
};
function docSvg(ext) {
  const t = TYPES.find(([re]) => re.test(ext));
  const [color, label] = t ? [t[1], t[2]] : ['#a1a1aa', ext ? ext.slice(0, 4).toUpperCase() : ''];
  const size = label.length > 3 ? 7 : label.length > 2 ? 8.5 : 11;
  return `<svg viewBox="0 0 50 50"><path d="M13 5h17l10 10v28a2 2 0 0 1-2 2H13a2 2 0 0 1-2-2V7a2 2 0 0 1 2-2z" fill="var(--surface)" stroke="var(--line-strong)"/><path d="M30 5v8a2 2 0 0 0 2 2h8" fill="none" stroke="var(--line-strong)"/>`
    + `<rect x="15.5" y="18" width="20" height="14" rx="3" fill="${color}"/>${GLYPHS[label] ? `<g transform="translate(0 -2)">${GLYPHS[label]}</g>` : `<text x="25.5" y="25.3" text-anchor="middle" dominant-baseline="middle" font-family="Inter, sans-serif" font-weight="700" font-size="${size}" fill="#fff">${esc(label)}</text>`}</svg>`;
}
const IMAGE_EXT = /^(png|jpe?g|gif|webp|avif|bmp|svg)$/;
const VIDEO_EXT = /^(mp4|m4v|mov|webm)$/;
const AUDIO_EXT = /^(mp3|m4a|aac|wav|flac|ogg|opus)$/;
const TEXT_EXT = /^(txt|md|log|csv|tsv|json|yaml|yml|toml|xml|html|css|js|mjs|ts|tsx|jsx|py|rb|go|rs|swift|java|kt|c|h|cpp|cs|php|sh|sql|ini|conf|env)$/;
const fileUrl = (p, extra = '') => `/api/file?path=${encodeURIComponent(p)}${extra}`;
function fileIcon(e, { thumbs = true, badge = '' } = {}) {
  if (e.isDir) return `<span class="ficon">${FOLDER_SVG}${badge}</span>`;
  if (thumbs && IMAGE_EXT.test(e.ext) && e.size < 15e6 && !e.path.startsWith('/.trash'))
    return `<span class="ficon"><img loading="lazy" decoding="async" alt="" src="${esc(`/api/thumb?path=${encodeURIComponent(e.path)}&v=${encodeURIComponent(e.modified)}`)}"></span>`;
  return `<span class="ficon">${docSvg(e.ext)}${badge}</span>`;
}

// ---------- formatting ----------
function bytes(n) {
  if (n == null) return '';
  if (n < 1000) return `${n} B`;
  const u = ['KB', 'MB', 'GB', 'TB', 'PB']; let i = -1;
  do { n /= 1000; i++; } while (n >= 1000 && i < u.length - 1);
  return `${n >= 100 ? n.toFixed(0) : n >= 10 ? n.toFixed(1) : n.toFixed(2)} ${u[i]}`;
}
const dateFmt = new Intl.DateTimeFormat(undefined, { day: 'numeric', month: 'short', year: 'numeric', hour: '2-digit', minute: '2-digit' });
const shortFmt = new Intl.DateTimeFormat(undefined, { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' });
function when(iso) {
  const d = new Date(iso); if (isNaN(d)) return '';
  return d.getFullYear() === new Date().getFullYear() ? shortFmt.format(d) : dateFmt.format(d);
}
const parentOf = p => p.slice(0, p.lastIndexOf('/')) || '/';
const join = (dir, name) => (dir === '/' ? '' : dir) + '/' + name;

// ---------- API ----------
async function api(method, url, body) {
  const opts = { method, headers: { 'X-JuiceWeb': '1' }, credentials: 'same-origin' };
  if (body !== undefined) { opts.headers['Content-Type'] = 'application/json'; opts.body = JSON.stringify(body); }
  const res = await fetch(url, opts);
  if (res.status === 401) { showLogin(); throw new Error('Sign in first.'); }
  if (res.status === 204) return null;
  const data = await res.json().catch(() => ({}));
  if (!res.ok) throw new Error(data.error || `Request failed (${res.status}).`);
  return data;
}

// ---------- state ----------
const state = {
  view: 'drive', path: '/', query: '', entries: [], selected: new Set(), anchor: null,
  sort: JSON.parse(localStorage.getItem('juiceweb.sort') || '{"key":"name","dir":1}'), info: null, loadToken: 0,
};
const VIEWS = {
  drive: { title: 'Drive', columns: ['Modified', 'Size'], keys: ['modified', 'size'] },
  backups: { title: 'Backups', columns: ['Modified', 'Size'], keys: ['modified', 'size'] },
  recents: { title: 'Recents', columns: ['Folder', 'Modified'], keys: ['folder', 'modified'] },
  shared: { title: 'Shared', columns: ['Shared', 'Size'], keys: ['created', 'size'] },
  trash: { title: 'Trash', columns: ['Deleted', 'Original location'], keys: ['deletedAt', 'originalPath'] },
  search: { title: 'Search results', columns: ['Folder', 'Modified'], keys: ['folder', 'modified'] },
};
const browsable = () => state.view === 'drive' || state.view === 'backups';

// ---------- routing ----------
function parseHash() {
  const h = decodeURIComponent(location.hash.replace(/^#\/?/, ''));
  const [view, ...rest] = h.split('/');
  if (view === 'search') return { view: 'search', query: rest.join('/') };
  if (VIEWS[view]) return { view, path: '/' + rest.filter(Boolean).join('/') };
  return { view: 'drive', path: '/' };
}
function hashFor(view, p = '/') {
  return '#/' + view + (p && p !== '/' ? p.split('/').map(encodeURIComponent).join('/') : '');
}
function go(view, p) { location.hash = hashFor(view, p); }
window.addEventListener('hashchange', route);

function route() {
  const r = parseHash();
  state.view = r.view;
  state.path = r.view === 'backups' ? (r.path === '/' ? state.info?.backups || '/Backups' : r.path) : (r.path || '/');
  if (r.view === 'search') { state.query = r.query; if ($('#search').value !== r.query) $('#search').value = r.query; }
  else if (document.activeElement !== $('#search')) $('#search').value = '';
  $$('.sidebar nav a').forEach(a => a.classList.toggle('active', a.dataset.view === (r.view === 'search' ? '' : r.view)));
  $('#app').classList.remove('nav-open');
  load();
}

// ---------- loading & rendering ----------
async function load() {
  const token = ++state.loadToken;
  state.selected.clear();
  renderCrumbs();
  $('#actions').hidden = !browsable();
  $('#list').innerHTML = renderHead() + Array.from({ length: 6 }, () => '<div class="loading-row"><i></i><i style="width:30%"></i></div>').join('');
  try {
    let entries;
    if (state.view === 'drive' || state.view === 'backups') entries = (await api('GET', `/api/list?path=${encodeURIComponent(state.path)}`)).entries;
    else if (state.view === 'recents') entries = (await api('GET', '/api/recents?limit=100')).entries;
    else if (state.view === 'trash') entries = (await api('GET', '/api/trash')).entries;
    else if (state.view === 'shared') entries = (await api('GET', '/api/shares')).entries;
    else if (state.view === 'search') entries = state.query.trim() ? (await api('GET', `/api/search?q=${encodeURIComponent(state.query)}&limit=100`)).entries : [];
    if (token !== state.loadToken) return;
    state.entries = entries.map(e => ({ ...e, folder: parentOf(e.path) }));
    render();
  } catch (err) {
    if (token !== state.loadToken) return;
    state.entries = [];
    const missing = /not found/i.test(err.message);
    if (state.view === 'backups' && missing) return renderEmpty('backups', 'No backups folder yet', `Put backups in ${esc(state.path)} on the drive and they show up here.`);
    renderEmpty('folder', missing ? 'This folder does not exist' : 'Could not load this view', esc(err.message));
  }
}

function sorted() {
  const { key, dir } = state.sort;
  const list = [...state.entries];
  if (['recents', 'trash', 'shared', 'search'].includes(state.view) && !state.sortTouched) return list;
  const val = e => key === 'name' ? e.name : key === 'size' ? (e.isDir && e.items == null ? -1 : e.size) : (e[key] || '');
  list.sort((a, b) => {
    if (state.view !== 'search' && a.isDir !== b.isDir) return a.isDir ? -1 : 1;
    const x = val(a), y = val(b);
    const c = typeof x === 'number' ? x - y : String(x).localeCompare(String(y), undefined, { numeric: true, sensitivity: 'base' });
    return c * dir;
  });
  return list;
}

function renderHead() {
  const v = VIEWS[state.view];
  const sortBtn = (label, key) => {
    const active = state.sort.key === key && (browsable() || state.sortTouched);
    return `<button class="sort ${active ? '' : 'inactive'}" data-sort="${key}">${esc(label)}${active ? icon(state.sort.dir > 0 ? 'arrowUp' : 'arrowDown') : ''}</button>`;
  };
  const all = state.entries.length && state.selected.size === state.entries.length;
  return `<div class="row head">
    <div class="check"><input type="checkbox" id="select-all" aria-label="Select all" ${all ? 'checked' : ''}></div>
    <div>${sortBtn('Name', 'name')}</div>
    <div class="cell">${sortBtn(v.columns[0], v.keys[0])}</div>
    <div class="cell">${sortBtn(v.columns[1], v.keys[1])}</div><div></div></div>`;
}

function cellFor(e, key) {
  switch (key) {
    case 'modified': return e.isDir ? when(e.modified) : when(e.modified);
    case 'size': if (e.ignored) return '<span class="muted-note" title="JuiceBar keeps this folder on the Mac only, so it is not on the drive">Ignored</span>';
      return e.isDir ? (e.items == null ? '—' : `<span title="${e.items.toLocaleString()} item${e.items === 1 ? '' : 's'}">${bytes(e.size)}</span>`) : bytes(e.size);
    case 'folder': return `<a href="${esc(hashFor('drive', e.folder))}">${esc(e.folder === '/' ? 'Drive' : e.folder.slice(e.folder.lastIndexOf('/') + 1))}</a>`;
    case 'created': return when(e.created);
    case 'deletedAt': return when(e.deletedAt);
    case 'originalPath': return e.originalPath ? esc(parentOf(e.originalPath) === '/' ? 'Drive' : parentOf(e.originalPath)) : '<span title="Restores to the top of the drive">Unknown</span>';
  }
  return '';
}
function subFor(e) {
  if (e.ignored) return 'Ignored by JuiceBar · kept on the Mac only';
  if (state.view === 'trash') return `Deleted ${when(e.deletedAt)}`;
  if (state.view === 'shared') return e.missing ? 'File no longer exists' : `Shared ${when(e.created)}`;
  const bits = [];
  if (state.view === 'recents' || state.view === 'search') bits.push(e.folder === '/' ? 'Drive' : e.folder);
  bits.push(when(e.modified));
  if (!e.isDir) bits.push(bytes(e.size));
  else if (e.items != null) bits.push(`${bytes(e.size)} · ${e.items.toLocaleString()} item${e.items === 1 ? '' : 's'}`);
  return bits.join(' · ');
}

function render() {
  const list = sorted();
  state.visible = list;
  if (!list.length) {
    const empty = {
      drive: ['folder', 'This folder is empty', 'Drop files here or use Upload to add some.'],
      backups: ['backups', 'No backups yet', `Files in ${esc(state.path)} show up here.`],
      recents: ['recents', 'Nothing recent', 'Files you change on the drive show up here.'],
      shared: ['shared', 'Nothing shared yet', 'Use “Copy link” on a file to share it with anyone who has the link.'],
      trash: ['trash', 'Trash is empty', 'Deleted files stay in the JuiceFS trash for as long as the volume’s trash-days setting allows.'],
      search: ['search', state.query.trim() ? 'No matches' : 'Search your drive', state.query.trim() ? `Nothing on the drive matches “${esc(state.query)}”.` : 'Type part of a file name.'],
    }[state.view];
    return renderEmpty(...empty);
  }
  const v = VIEWS[state.view];
  const shareMap = state.shareMap || new Map();
  $('#list').innerHTML = renderHead() + list.map((e, i) => {
    const badge = shareMap.has(e.path) ? `<span class="badge">${icon('users')}</span>` : '';
    const trailing = state.view === 'trash' ? `<button class="inline-action" data-restore="${i}">Restore</button>` : `<button class="icon-btn more" data-more="${i}" aria-label="More">${icon('more')}</button>`;
    return `<div class="row item ${state.selected.has(e.path) ? 'selected' : ''} ${e.ignored ? 'ignored' : ''}" data-i="${i}" ${e.isDir && browsable() && !e.ignored ? 'data-drop="1"' : ''} draggable="${browsable() && !e.ignored}">
      <div class="check"><input type="checkbox" aria-label="Select" ${state.selected.has(e.path) ? 'checked' : ''}></div>
      <div class="name">${fileIcon(e, { badge })}<div class="label"><div class="title"><a href="${esc(e.isDir ? hashFor(state.view === 'backups' ? 'backups' : 'drive', e.path) : fileUrl(e.path))}" data-open="${i}" draggable="false">${esc(e.name)}</a></div><div class="sub">${esc(subFor(e))}</div></div></div>
      <div class="cell">${cellFor(e, v.keys[0])}</div><div class="cell">${cellFor(e, v.keys[1])}</div>
      <div>${trailing}</div></div>`;
  }).join('');
  $('#list').style.setProperty('--c2', state.view === 'trash' ? '180px' : '');
  updateSelection();
}

function renderEmpty(ic, title, text) {
  $('#list').innerHTML = `<div class="empty"><span class="big">${ICONS[ic] || ''}</span><h3>${esc(title)}</h3><p>${text}</p></div>`;
  updateSelection();
}

function renderCrumbs() {
  const c = $('#crumbs');
  if (state.view === 'drive' || state.view === 'backups') {
    const parts = state.path.split('/').filter(Boolean);
    const base = state.view === 'backups' ? (state.info?.backups || '/Backups').split('/').filter(Boolean).length : 0;
    const root = state.view === 'backups' ? 'Backups' : 'Drive';
    let html = parts.length <= base ? `<span class="crumb current">${root}</span>` : `<a href="${hashFor(state.view === 'backups' ? 'backups' : 'drive', '/')}">${root}</a>`;
    for (let i = base; i < parts.length; i++) {
      const p = '/' + parts.slice(0, i + 1).join('/');
      html += `<span data-icon="chevronRight" class="sep">${ICONS.chevronRight}</span>`;
      html += i === parts.length - 1 ? `<span class="crumb current">${esc(parts[i])}</span>` : `<a href="${esc(hashFor(state.view, p))}">${esc(parts[i])}</a>`;
    }
    c.innerHTML = html;
  } else c.innerHTML = `<span class="crumb current">${esc(VIEWS[state.view].title)}</span>`;
}

function updateSelection() {
  const n = state.selected.size;
  $('#selection-bar').hidden = n === 0 || state.view === 'shared';
  $('#selection-count').textContent = `${n} selected`;
  $('#list').classList.toggle('selecting', n > 0);
  $$('#selection-bar [data-bulk="delete"]').forEach(b => b.hidden = state.view === 'trash');
  const all = $('#select-all'); if (all) all.checked = n > 0 && n === state.entries.length;
}

// ---------- list interaction ----------
const entryAt = el => state.visible?.[Number(el.closest('[data-i]')?.dataset.i)];

$('#list').addEventListener('click', ev => {
  const t = ev.target;
  const sortBtn = t.closest('[data-sort]');
  if (sortBtn) {
    const key = sortBtn.dataset.sort;
    state.sort = { key, dir: state.sort.key === key ? -state.sort.dir : (key === 'name' ? 1 : -1) };
    state.sortTouched = true;
    localStorage.setItem('juiceweb.sort', JSON.stringify(state.sort));
    return render();
  }
  if (t.id === 'select-all') {
    if (t.checked) state.entries.forEach(e => state.selected.add(e.path)); else state.selected.clear();
    return render();
  }
  const restore = t.closest('[data-restore]');
  if (restore) return restoreItems([entryAt(restore)]);
  const more = t.closest('[data-more]');
  if (more) { ev.stopPropagation(); const r = more.getBoundingClientRect(); return openContext(entryAt(more), r.right - 210, r.bottom + 4); }
  const row = t.closest('.row.item'); if (!row) return;
  const e = entryAt(row);
  const open = t.closest('[data-open]');
  if (open) { ev.preventDefault(); return openEntry(e); }
  if (t.closest('.check')) { toggle(e); return render(); }
  if (ev.shiftKey && state.anchor) {
    const a = state.visible.findIndex(x => x.path === state.anchor), b = state.visible.indexOf(e);
    for (let i = Math.min(a, b); i <= Math.max(a, b); i++) state.selected.add(state.visible[i].path);
  } else if (ev.metaKey || ev.ctrlKey) toggle(e);
  else if (matchMedia('(max-width: 820px)').matches) return openEntry(e);
  else { state.selected.clear(); state.selected.add(e.path); state.anchor = e.path; }
  render();
});
$('#list').addEventListener('dblclick', ev => { const row = ev.target.closest('.row.item'); if (row && !ev.target.closest('.check, button')) openEntry(entryAt(row)); });
$('#list').addEventListener('contextmenu', ev => {
  const row = ev.target.closest('.row.item'); if (!row) return;
  ev.preventDefault();
  const e = entryAt(row);
  if (!state.selected.has(e.path)) { state.selected.clear(); state.selected.add(e.path); render(); }
  openContext(e, ev.clientX, ev.clientY);
});
function toggle(e) { state.selected.has(e.path) ? state.selected.delete(e.path) : state.selected.add(e.path); state.anchor = e.path; }

function openEntry(e) {
  if (!e) return;
  if (state.view === 'trash') return restoreItems([e]);
  if (e.missing) return toast('That file no longer exists.', true);
  if (e.ignored) return toast(`JuiceBar ignores “${e.name}”, so it stays on the Mac and isn’t on the drive.`);
  if (e.isDir) return go(state.view === 'backups' ? 'backups' : 'drive', e.path);
  openPreview(e);
}

// ---------- context menu ----------
function openContext(e, x, y) {
  const m = $('#context-menu');
  const items = [];
  if (e.ignored) items.push(['folder', 'Why can’t I open this?', () => openEntry(e)]);
  else if (state.view === 'trash') items.push(['restore', 'Restore', () => restoreItems(selectedOr(e))]);
  else if (state.view === 'shared') {
    items.push(['link', 'Copy link', () => copy(e.url, 'Link copied')]);
    if (!e.missing) items.push(['open', 'Show in folder', () => go('drive', parentOf(e.path))]);
    items.push(['x', 'Stop sharing', () => unshare(e)]);
  } else {
    if (!e.isDir) items.push(['open', 'Open', () => openEntry(e)]);
    if (state.view === 'recents' || state.view === 'search') items.push(['folder', 'Show in folder', () => go('drive', parentOf(e.path))]);
    items.push(['download', e.isDir ? 'Download as zip' : 'Download', () => downloadItems(selectedOr(e))]);
    if (!e.isDir) items.push(['link', 'Copy link', () => share(e)]);
    items.push('-', ['pencil', 'Rename', () => renameItem(e)]);
    items.push(['trash', 'Delete', () => deleteItems(selectedOr(e)), 'danger']);
  }
  m.innerHTML = items.map((it, i) => it === '-' ? '<hr>' : `<button data-ci="${i}" class="${it[3] || ''}">${icon(it[0])}${esc(it[1])}</button>`).join('');
  m.hidden = false;
  const w = m.offsetWidth, h = m.offsetHeight;
  m.style.left = Math.max(8, Math.min(x, innerWidth - w - 8)) + 'px';
  m.style.top = Math.max(8, Math.min(y, innerHeight - h - 8)) + 'px';
  m.onclick = ev => { const b = ev.target.closest('[data-ci]'); if (!b) return; closeMenus(); items[Number(b.dataset.ci)][2](); };
}
function selectedOr(e) { return state.selected.has(e.path) && state.selected.size > 1 ? state.entries.filter(x => state.selected.has(x.path)) : [e]; }
function closeMenus() { $('#context-menu').hidden = true; $('#upload-menu').hidden = true; }
document.addEventListener('click', ev => { if (!ev.target.closest('#context-menu, #upload-btn, #upload-menu')) closeMenus(); });
document.addEventListener('scroll', closeMenus, true);

// ---------- actions ----------
async function renameItem(e) {
  const name = await ask({ title: e.isDir ? 'Rename folder' : 'Rename file', value: e.name, ok: 'Rename', select: !e.isDir && e.name.lastIndexOf('.') > 0 ? e.name.lastIndexOf('.') : undefined });
  if (!name || name === e.name) return;
  try { await api('POST', '/api/move', { from: e.path, to: join(parentOf(e.path), name) }); toast(`Renamed to ${name}`); load(); }
  catch (err) { toast(err.message, true); }
}
async function newFolder() {
  const name = await ask({ title: 'New folder', value: 'Untitled folder', ok: 'Create' });
  if (!name) return;
  try { await api('POST', `/api/mkdir?path=${encodeURIComponent(join(state.path, name))}`); load(); }
  catch (err) { toast(err.message, true); }
}
async function deleteItems(items) {
  items = items.filter(e => !e.ignored); // removing JuiceBar's link would undo the ignore on the Mac
  if (!items.length) return;
  const label = items.length === 1 ? `“${items[0].name}”` : `${items.length} items`;
  const ok = await ask({ title: `Delete ${label}?`, text: 'Deleted files move to the JuiceFS trash, where you can restore them until the volume’s trash period ends.', ok: 'Delete', danger: true, input: false });
  if (!ok) return;
  let failed = 0;
  for (const e of items) { try { await api('DELETE', `/api/file?path=${encodeURIComponent(e.path)}`); } catch { failed++; } }
  toast(failed ? `${failed} could not be deleted` : `Deleted ${label}`, failed > 0);
  load(); refreshUsage();
}
async function restoreItems(items) {
  let last = null, failed = 0;
  for (const e of items) { try { last = await api('POST', '/api/trash/restore', { path: e.path }); } catch (err) { failed++; toast(err.message, true); } }
  if (last && !failed) toast(items.length === 1 ? `Restored to ${parentOf(last.path) === '/' ? 'Drive' : parentOf(last.path)}` : `Restored ${items.length} items`);
  load();
}
function clickDownload(href, name) {
  const a = document.createElement('a'); a.href = href; a.download = name; document.body.append(a); a.click(); a.remove();
}
function downloadItems(items) {
  items = items.filter(e => !e.ignored);
  if (!items.length) return toast('Ignored folders stay on the Mac and can’t be downloaded.', true);
  // Files alone keep their direct download; anything with a folder comes down as one streamed zip.
  if (items.some(e => e.isDir)) {
    const qs = items.map(e => 'path=' + encodeURIComponent(e.path)).join('&');
    clickDownload(`/api/zip?${qs}`, items.length === 1 ? `${items[0].name}.zip` : `JuiceDrive ${items.length} items.zip`);
    toast(items.length === 1 ? `Zipping ${items[0].name}…` : `Zipping ${items.length} items…`);
    return;
  }
  items.forEach((e, i) => setTimeout(() => clickDownload(fileUrl(e.path, '&download=1'), e.name), i * 350));
}
async function share(e) {
  try { const r = await api('POST', '/api/share', { path: e.path }); await copy(r.url, 'Link copied. Anyone with the link can download this file.'); loadShareMap(); }
  catch (err) { toast(err.message, true); }
}
async function unshare(e) {
  try { await api('DELETE', `/api/share?id=${encodeURIComponent(e.id)}`); toast('Link removed'); loadShareMap(); load(); }
  catch (err) { toast(err.message, true); }
}
async function copy(text, message) {
  try { await navigator.clipboard.writeText(text); toast(message); }
  catch { await ask({ title: 'Copy this link', value: text, ok: 'Done', select: text.length }); }
}
async function loadShareMap() {
  try { state.shareMap = new Map((await api('GET', '/api/shares')).entries.map(s => [s.path, s])); if (browsable()) render(); } catch {}
}

$('#selection-bar').addEventListener('click', ev => {
  const b = ev.target.closest('[data-bulk]'); if (!b) return;
  const items = state.entries.filter(e => state.selected.has(e.path));
  if (b.dataset.bulk === 'clear') { state.selected.clear(); render(); }
  if (b.dataset.bulk === 'download') downloadItems(items);
  if (b.dataset.bulk === 'delete') deleteItems(items);
});
$('#new-folder').addEventListener('click', newFolder);
$('#upload-btn').addEventListener('click', () => { $('#upload-menu').hidden = !$('#upload-menu').hidden; });
$('#upload-menu').addEventListener('click', ev => {
  const b = ev.target.closest('[data-upload]'); if (!b) return;
  closeMenus(); (b.dataset.upload === 'folder' ? $('#folder-input') : $('#file-input')).click();
});
$('#file-input').addEventListener('change', ev => { enqueue([...ev.target.files].map(f => ({ file: f, rel: f.name })), state.path); ev.target.value = ''; });
$('#folder-input').addEventListener('change', ev => { enqueue([...ev.target.files].map(f => ({ file: f, rel: f.webkitRelativePath || f.name })), state.path); ev.target.value = ''; });

// ---------- modal ----------
function ask({ title, text = '', value = '', ok = 'OK', danger = false, input = true, select }) {
  return new Promise(resolve => {
    const m = $('#modal'), inp = $('#modal-input');
    $('#modal-title').textContent = title; $('#modal-text').textContent = text; $('#modal-ok').textContent = ok;
    m.classList.toggle('danger', danger); inp.hidden = !input; inp.value = value; m.hidden = false;
    if (input) { inp.focus(); inp.setSelectionRange(0, select ?? value.length); } else $('#modal-ok').focus();
    const done = v => { m.hidden = true; $('#modal-form').onsubmit = null; $('#modal-cancel').onclick = null; m.onkeydown = null; resolve(v); };
    $('#modal-form').onsubmit = ev => { ev.preventDefault(); done(input ? inp.value.trim() : true); };
    $('#modal-cancel').onclick = () => done(null);
    m.onkeydown = ev => { if (ev.key === 'Escape') { ev.stopPropagation(); done(null); } };
  });
}
let toastTimer;
function toast(message, error = false) {
  const t = $('#toast'); t.textContent = message; t.classList.toggle('error', error); t.hidden = false;
  clearTimeout(toastTimer); toastTimer = setTimeout(() => { t.hidden = true; }, error ? 5000 : 2800);
}

// ---------- preview ----------
let previewIndex = -1;
function previewables() { return (state.visible || []).filter(e => !e.isDir && !e.missing); }
async function openPreview(e) {
  const list = previewables(); previewIndex = list.findIndex(x => x.path === e.path);
  const body = $('#preview-body');
  $('#preview-name').textContent = e.name;
  $('#preview-download').href = fileUrl(e.path, '&download=1');
  $('#preview-download').setAttribute('download', e.name);
  $('#preview-prev').hidden = previewIndex <= 0; $('#preview-next').hidden = previewIndex >= list.length - 1;
  $('#preview').hidden = false;
  const src = fileUrl(e.path);
  if (IMAGE_EXT.test(e.ext) || /^(heic|heif)$/.test(e.ext) && /Safari/.test(navigator.userAgent) && !/Chrome/.test(navigator.userAgent)) body.innerHTML = `<img alt="" src="${esc(src)}">`;
  else if (VIDEO_EXT.test(e.ext)) body.innerHTML = `<video controls autoplay playsinline src="${esc(src)}"></video>`;
  else if (AUDIO_EXT.test(e.ext)) body.innerHTML = `<audio controls autoplay src="${esc(src)}"></audio>`;
  else if (e.ext === 'pdf') body.innerHTML = `<iframe title="${esc(e.name)}" src="${esc(src)}"></iframe>`;
  else if (TEXT_EXT.test(e.ext) && e.size < 2e6) {
    body.innerHTML = '<pre></pre>';
    try { const r = await fetch(src, { credentials: 'same-origin' }); body.querySelector('pre').textContent = await r.text(); }
    catch { body.querySelector('pre').textContent = 'Could not load this file.'; }
  } else body.innerHTML = `<div class="nopreview">${docSvg(e.ext).replace('<svg', '<svg width="96" height="96"')}<div>No preview for this kind of file.</div><a class="btn primary" href="${esc(fileUrl(e.path, '&download=1'))}" download="${esc(e.name)}">${icon('download')}Download ${esc(bytes(e.size))}</a></div>`;
}
function closePreview() { $('#preview').hidden = true; $('#preview-body').innerHTML = ''; }
function stepPreview(d) { const list = previewables(); const e = list[previewIndex + d]; if (e) openPreview(e); }
$('#preview-close').addEventListener('click', closePreview);
$('#preview-prev').addEventListener('click', () => stepPreview(-1));
$('#preview-next').addEventListener('click', () => stepPreview(1));
$('#preview').addEventListener('click', ev => { if (ev.target === $('#preview-body')) closePreview(); });

// ---------- uploads ----------
const uploads = { items: [], active: 0, max: 3, samples: [], collapsed: false, nextId: 1 };
function enqueue(files, dir) {
  if (!files.length) return;
  for (const { file, rel } of files) {
    const dest = join(dir, rel.split('/').filter(Boolean).join('/'));
    uploads.items.push({ id: uploads.nextId++, file, dest, dir, name: file.name, ext: (file.name.split('.').length > 1 ? file.name.split('.').pop() : '').toLowerCase(), status: 'waiting', loaded: 0 });
  }
  $('#uploads').hidden = false; pump(); renderUploads();
}
function pump() {
  while (uploads.active < uploads.max) {
    const it = uploads.items.find(x => x.status === 'waiting'); if (!it) break;
    start(it);
  }
  renderUploads();
}
const CHUNK = 4 * 1024 * 1024;   // small requests pass through proxies with body-size and time limits
function putChunk(it, offset, blob) {
  return new Promise((resolve, reject) => {
    const xhr = new XMLHttpRequest(); it.xhr = xhr;
    const q = `path=${encodeURIComponent(it.dest)}&mkdirs=1&upload=${it.uploadId}&offset=${offset}&total=${it.file.size}`;
    xhr.open('PUT', `/api/file?${q}`);
    xhr.setRequestHeader('X-JuiceWeb', '1');
    xhr.setRequestHeader('Content-Type', 'application/octet-stream');
    if (it.file.lastModified) xhr.setRequestHeader('X-Mtime', String(it.file.lastModified));
    xhr.upload.onprogress = ev => { it.loaded = offset + ev.loaded; sample(); renderUploadsSoon(); };
    xhr.onload = () => {
      let data = {}; try { data = JSON.parse(xhr.responseText); } catch {}
      if (xhr.status === 401) { showLogin(); return reject(Object.assign(new Error('Sign in again'), { fatal: true })); }
      if (xhr.status >= 200 && xhr.status < 300) return resolve(data);
      if (xhr.status === 409 && typeof data.received === 'number') return resolve({ ...data, resync: true });
      reject(Object.assign(new Error(data.error || `Upload failed (${xhr.status})`), { fatal: xhr.status < 500 && xhr.status !== 429 }));
    };
    xhr.onerror = () => reject(new Error('Connection lost'));
    xhr.onabort = () => reject(Object.assign(new Error('Canceled'), { canceled: true }));
    xhr.send(blob);
  });
}
async function start(it) {
  uploads.active++; it.status = 'uploading';
  it.uploadId = it.uploadId || (crypto.randomUUID?.() || String(Math.random()).slice(2) + Date.now()).replace(/[^A-Za-z0-9]/g, '').slice(0, 32);
  let offset = 0, failures = 0, status = 'done', error;
  try {
    do {
      const end = Math.min(it.file.size, offset + CHUNK);
      try {
        const r = await putChunk(it, offset, it.file.slice(offset, end));
        failures = 0;
        offset = r.resync ? r.received : end;
        if (r.done) break;
      } catch (e) {
        if (e.canceled || e.fatal || ++failures > 4) throw e;
        await new Promise(r => setTimeout(r, 1000 * 2 ** failures));   // network hiccup: retry this chunk
      }
    } while (offset < it.file.size);
  } catch (e) { status = e.canceled ? 'canceled' : 'error'; error = e.message; }
  uploads.active--; it.status = status; it.error = error; it.xhr = null;
  if (status === 'done') { it.loaded = it.file.size; if (browsable() && it.dest.startsWith(join(state.path, ''))) reloadSoon(); }
  pump(); if (!uploads.items.some(x => x.status === 'waiting' || x.status === 'uploading')) refreshUsage();
}
function sample() {
  const now = performance.now();
  const loaded = uploads.items.reduce((s, x) => s + (x.status === 'done' ? x.file.size : x.loaded), 0);
  uploads.samples.push([now, loaded]);
  while (uploads.samples.length > 2 && now - uploads.samples[0][0] > 6000) uploads.samples.shift();
}
function eta() {
  const s = uploads.samples; if (s.length < 2) return null;
  const [t0, b0] = s[0], [t1, b1] = s[s.length - 1];
  const rate = (b1 - b0) / ((t1 - t0) / 1000); if (!(rate > 0)) return null;
  const remaining = uploads.items.filter(x => x.status === 'waiting' || x.status === 'uploading').reduce((r, x) => r + x.file.size - x.loaded, 0);
  return remaining / rate;
}
function etaText(sec) {
  if (sec == null) return 'Preparing upload…';
  if (sec < 10) return 'A few seconds left';
  if (sec < 60) return `Around ${Math.round(sec / 5) * 5} seconds left`;
  if (sec < 3600) { const m = Math.round(sec / 60); return `Around ${m} minute${m === 1 ? '' : 's'} left`; }
  const h = Math.round(sec / 360) / 10; return `Around ${h} hours left`;
}
let uploadRaf = 0;
function renderUploadsSoon() { if (!uploadRaf) uploadRaf = requestAnimationFrame(() => { uploadRaf = 0; renderUploads(); }); }
function renderUploads() {
  const items = uploads.items;
  const busy = items.some(x => x.status === 'waiting' || x.status === 'uploading');
  const done = items.filter(x => x.status === 'done').length, errors = items.filter(x => x.status === 'error').length;
  const st = $('#uploads-status');
  st.className = 'uploads-status ' + (busy ? 'spin' : errors ? '' : 'done');
  st.innerHTML = busy ? ICONS.spinner : errors ? '' : ICONS.check;
  $('#uploads-title').textContent = busy ? etaText(eta()) : errors ? `${errors} upload${errors > 1 ? 's' : ''} failed` : `${done} upload${done === 1 ? '' : 's'} complete`;
  $('#uploads').classList.toggle('collapsed', uploads.collapsed);
  const order = { uploading: 0, waiting: 1, error: 2, done: 3, canceled: 4 };
  const shown = [...items].filter(x => x.status !== 'canceled').sort((a, b) => order[a.status] - order[b.status] || a.id - b.id).slice(0, 200);
  $('#uploads-list').innerHTML = shown.map(it => {
    const pct = it.file.size ? Math.floor(it.loaded / it.file.size * 100) : 0;
    const stateBadge = it.status === 'done' ? `<span class="state done">${icon('check')}</span>` : it.status === 'uploading' ? `<span class="state active">${icon('arrowUp')}</span>` : it.status === 'error' ? `<span class="state error">${icon('x')}</span>` : '';
    const status = it.status === 'done' ? '<div class="status done">Uploaded</div>'
      : it.status === 'uploading' ? `<div class="status active">${pct}%<span class="bar"><i style="width:${pct}%"></i></span></div>`
      : it.status === 'error' ? `<div class="status error">${esc(it.error || 'Failed')}</div>` : '<div class="status">Waiting to upload</div>';
    const trailing = it.status === 'uploading' ? `<button class="icon-btn" data-cancel="${it.id}" aria-label="Cancel">${icon('x')}</button>`
      : it.status === 'waiting' ? `<span class="wait">${icon('clock')}</span>`
      : it.status === 'error' ? `<button class="icon-btn" data-retry="${it.id}" aria-label="Retry">${icon('restore')}</button>` : '';
    return `<div class="up"><span class="ficon">${docSvg(it.ext)}${stateBadge}</span><div><div class="title">${esc(it.name)}</div>${status}</div>${trailing}</div>`;
  }).join('');
}
$('#uploads-list').addEventListener('click', ev => {
  const c = ev.target.closest('[data-cancel]'), r = ev.target.closest('[data-retry]');
  if (c) uploads.items.find(x => x.id === Number(c.dataset.cancel))?.xhr?.abort();
  if (r) { const it = uploads.items.find(x => x.id === Number(r.dataset.retry)); it.status = 'waiting'; it.loaded = 0; it.uploadId = null; pump(); }
});
$('#uploads-toggle').addEventListener('click', () => { uploads.collapsed = !uploads.collapsed; renderUploads(); });
$('#uploads-close').addEventListener('click', () => {
  for (const it of uploads.items) { if (it.status === 'waiting') it.status = 'canceled'; it.xhr?.abort(); }
  uploads.items = []; uploads.samples = []; $('#uploads').hidden = true;
});
window.addEventListener('beforeunload', ev => { if (uploads.items.some(x => x.status === 'uploading' || x.status === 'waiting')) { ev.preventDefault(); ev.returnValue = ''; } });
let reloadTimer;
function reloadSoon() { clearTimeout(reloadTimer); reloadTimer = setTimeout(() => { const keep = new Set(state.selected); load().then(() => { keep.forEach(p => state.selected.add(p)); }); }, 600); }

// ---------- drag and drop ----------
let dragDepth = 0, dragPaths = null;
const main = $('#main');
main.addEventListener('dragstart', ev => {
  const row = ev.target.closest?.('.row.item'); if (!row || !browsable()) return;
  const e = entryAt(row);
  if (!state.selected.has(e.path)) { state.selected.clear(); state.selected.add(e.path); }
  dragPaths = [...state.selected];
  ev.dataTransfer.effectAllowed = 'move';
  ev.dataTransfer.setData('text/x-juiceweb', JSON.stringify(dragPaths));
});
main.addEventListener('dragend', () => { dragPaths = null; $$('.drop-target').forEach(x => x.classList.remove('drop-target')); });
const hasFiles = ev => [...(ev.dataTransfer?.types || [])].includes('Files');
main.addEventListener('dragenter', ev => { if (!hasFiles(ev) || !browsable()) return; dragDepth++; $('#drop-text').textContent = `Drop to upload to ${state.path === '/' ? 'Drive' : state.path.split('/').pop()}`; $('#drop-overlay').hidden = false; });
main.addEventListener('dragleave', ev => { if (!hasFiles(ev)) { ev.target.closest?.('.row.item')?.classList.remove('drop-target'); return; } if (--dragDepth <= 0) { dragDepth = 0; $('#drop-overlay').hidden = true; } });
main.addEventListener('dragover', ev => {
  if (dragPaths) {
    const row = ev.target.closest('.row.item[data-drop]');
    $$('.drop-target').forEach(x => x !== row && x.classList.remove('drop-target'));
    if (row && !dragPaths.includes(entryAt(row).path)) { ev.preventDefault(); row.classList.add('drop-target'); ev.dataTransfer.dropEffect = 'move'; }
    return;
  }
  if (hasFiles(ev) && browsable()) { ev.preventDefault(); ev.dataTransfer.dropEffect = 'copy'; }
});
main.addEventListener('drop', async ev => {
  ev.preventDefault();
  if (dragPaths) {
    const row = ev.target.closest('.row.item[data-drop]'); const paths = dragPaths; dragPaths = null;
    if (!row) return;
    const target = entryAt(row).path; let moved = 0;
    for (const p of paths) { if (p === target) continue; try { await api('POST', '/api/move', { from: p, to: join(target, p.split('/').pop()) }); moved++; } catch (err) { toast(err.message, true); } }
    if (moved) toast(`Moved ${moved} item${moved > 1 ? 's' : ''} to ${target.split('/').pop()}`);
    return load();
  }
  dragDepth = 0; $('#drop-overlay').hidden = true;
  if (!browsable()) return;
  const dir = state.path; const out = [];
  const entries = [...ev.dataTransfer.items].map(i => i.webkitGetAsEntry?.()).filter(Boolean);
  if (!entries.length) { enqueue([...ev.dataTransfer.files].map(f => ({ file: f, rel: f.name })), dir); return; }
  const walkEntry = async (en, prefix) => {
    if (en.isFile) { const f = await new Promise((res, rej) => en.file(res, rej)); out.push({ file: f, rel: prefix + f.name }); }
    else if (en.isDirectory) {
      const reader = en.createReader(); let batch;
      do { batch = await new Promise((res, rej) => reader.readEntries(res, rej)); for (const c of batch) await walkEntry(c, prefix + en.name + '/'); } while (batch.length);
    }
  };
  for (const en of entries) await walkEntry(en, '');
  enqueue(out, dir);
});

// ---------- search ----------
let searchTimer;
$('#search').addEventListener('input', ev => {
  clearTimeout(searchTimer);
  const q = ev.target.value;
  searchTimer = setTimeout(() => {
    if (q.trim()) location.replace(hashFor('search') + '/' + encodeURIComponent(q));
    else if (state.view === 'search') location.replace(hashFor('drive'));
  }, 220);
});
$('#search').addEventListener('keydown', ev => {
  if (ev.key === 'Escape') { ev.target.value = ''; ev.target.blur(); if (state.view === 'search') go('drive'); }
  if (ev.key === 'Enter' || ev.key === 'ArrowDown') { const first = $('#list .row.item'); if (first && ev.key === 'ArrowDown') { ev.preventDefault(); ev.target.blur(); state.selected.clear(); state.selected.add(entryAt(first).path); render(); } }
});
$('#search-kbd').textContent = isMac ? '⌘F' : 'Ctrl F';

// ---------- keyboard ----------
document.addEventListener('keydown', ev => {
  const mod = ev.metaKey || ev.ctrlKey;
  if (mod && ev.key.toLowerCase() === 'f') { ev.preventDefault(); $('#search').focus(); $('#search').select(); return; }
  if (!$('#preview').hidden) {
    if (ev.key === 'Escape') closePreview();
    if (ev.key === 'ArrowLeft') stepPreview(-1);
    if (ev.key === 'ArrowRight') stepPreview(1);
    return;
  }
  if (!$('#modal').hidden || ev.target.matches('input, textarea')) return;
  if (ev.key === 'Escape') { closeMenus(); state.selected.clear(); render(); }
  if (mod && ev.key.toLowerCase() === 'a' && state.entries.length) { ev.preventDefault(); state.entries.forEach(e => state.selected.add(e.path)); render(); }
  const sel = state.visible?.filter(e => state.selected.has(e.path)) || [];
  if ((ev.key === 'Delete' || (ev.key === 'Backspace' && mod)) && sel.length && browsable()) deleteItems(sel);
  if (ev.key === 'Enter' && sel.length === 1) openEntry(sel[0]);
  if (ev.key === ' ' && sel.length === 1 && !sel[0].isDir) { ev.preventDefault(); openPreview(sel[0]); }
  if ((ev.key === 'ArrowDown' || ev.key === 'ArrowUp') && state.visible?.length) {
    ev.preventDefault();
    const i = state.visible.findIndex(e => e.path === [...state.selected].pop());
    const n = Math.max(0, Math.min(state.visible.length - 1, i + (ev.key === 'ArrowDown' ? 1 : -1)));
    state.selected.clear(); state.selected.add(state.visible[n].path); state.anchor = state.visible[n].path; render();
    $(`#list [data-i="${n}"]`)?.scrollIntoView({ block: 'nearest' });
  }
  if (ev.key === 'Backspace' && !mod && browsable() && state.path !== '/' && !(state.view === 'backups' && state.path === state.info?.backups)) go(state.view, parentOf(state.path));
});

// ---------- storage meter ----------
async function refreshUsage() {
  try {
    const u = await api('GET', '/api/usage');
    if (u.totalBytes) {
      $('#storage-text').textContent = `${bytes(u.usedBytes)} of ${bytes(u.totalBytes)}`;
      $('#storage-fill').style.width = Math.min(100, Math.max(1, u.usedBytes / u.totalBytes * 100)) + '%';
      $('.meter').hidden = false;
    } else {
      $('#storage-text').textContent = `${bytes(u.usedBytes)} used${u.files ? ` · ${u.files.toLocaleString()} files` : ''}`;
      $('.meter').hidden = true;
    }
  } catch { $('#storage-text').textContent = 'Storage unavailable'; }
}

// ---------- sidebar & auth ----------
$('#menu-btn').innerHTML = ICONS.menu;
$('#menu-btn').addEventListener('click', () => $('#app').classList.toggle('nav-open'));
$('#scrim').addEventListener('click', () => $('#app').classList.remove('nav-open'));
$('#logout').addEventListener('click', async () => { await fetch('/api/logout', { method: 'POST', headers: { 'X-JuiceWeb': '1' } }); showLogin(); });

function showLogin() { $('#app').hidden = true; $('#login').hidden = false; $('#login-token').focus(); }
$('#login-form').addEventListener('submit', async ev => {
  ev.preventDefault();
  $('#login-error').textContent = '';
  const res = await fetch('/api/login', { method: 'POST', headers: { 'Content-Type': 'application/json', 'X-JuiceWeb': '1' }, body: JSON.stringify({ token: $('#login-token').value }) });
  if (res.ok) { $('#login-token').value = ''; boot(); }
  else $('#login-error').textContent = (await res.json().catch(() => ({}))).error || 'Could not sign in.';
});

async function boot() {
  paintIcons();
  try { state.info = await api('GET', '/api/info'); } catch { return; }
  $('#login').hidden = true; $('#app').hidden = false;
  $('#logout').hidden = Boolean(state.info?.managedLogin);
  if (state.info && !state.info.mounted) toast('JuiceFS does not look mounted on the Mac. Files may be missing.', true);
  route(); refreshUsage(); loadShareMap();
}
boot();
