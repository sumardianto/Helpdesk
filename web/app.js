// =====================================================================
//  Helpdesk Web — aplikasi satu halaman (tanpa build), untuk GitHub Pages.
//  Semua data lewat fungsi RPC Supabase (lihat supabase/01-setup.sql).
// =====================================================================
const CFG = window.HELPDESK_CONFIG || {};
// Pustaka Supabase dicoba dari beberapa CDN: bila satu diblokir jaringan/antivirus, pakai yang lain
const SUPABASE_SOURCES = [
  'https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2.45.4/dist/umd/supabase.js',
  'https://unpkg.com/@supabase/supabase-js@2.45.4/dist/umd/supabase.js',
];
function loadScript(src) {
  return new Promise((ok, fail) => {
    const s = document.createElement('script');
    s.src = src; s.async = true;
    s.onload = () => (window.supabase?.createClient ? ok() : fail(new Error('isi tidak sesuai')));
    s.onerror = () => { s.remove(); fail(new Error('gagal dimuat')); };
    document.head.appendChild(s);
  });
}
async function loadSupabase() {
  const errs = [];
  for (const src of SUPABASE_SOURCES) {
    try { await loadScript(src); return window.supabase.createClient; } catch (e) { errs.push(new URL(src).host + ': ' + e.message); }
  }
  throw new Error('Pustaka Supabase tidak bisa diunduh (' + errs.join('; ') + '). Coba muat ulang, matikan pemblokir iklan, atau gunakan jaringan lain.');
}

const STATUS = { open: 'Baru', assigned: 'Ditugaskan', in_progress: 'Dikerjakan', pending_user: 'Menunggu pelapor', resolved: 'Selesai', closed: 'Ditutup', cancelled: 'Dibatalkan' };
const STATUS_LONG = { ...STATUS, in_progress: 'Sedang dikerjakan', pending_user: 'Menunggu respon Anda', resolved: 'Selesai, menunggu konfirmasi Anda' };
const PRIO = { critical: 'Kritis', high: 'Tinggi', medium: 'Sedang', low: 'Rendah' };
const ROLE = { requester: 'Pelapor', agent: 'Petugas', supervisor: 'Supervisor', manager: 'Manager', admin: 'Admin' };
const CHANNEL = { web: 'web', email: 'email', phone: 'telepon', walkin: 'datang langsung' };
const ACTIVE = ['open', 'assigned', 'in_progress', 'pending_user'];
const STAFF = ['agent', 'supervisor', 'manager', 'admin'];
const LEADS = ['supervisor', 'manager', 'admin'];
const HARI = ['Min', 'Sen', 'Sel', 'Rab', 'Kam', 'Jum', 'Sab'];
const MAX_FILE = 10 * 1024 * 1024;

let sb = null;                       // klien Supabase
const S = { boot: null, me: null, uid: null, view: '', timer: null };

// ------------------------------------------------------------------ util
const $ = (s, el = document) => el.querySelector(s);
const $$ = (s, el = document) => [...el.querySelectorAll(s)];
const esc = (s) => String(s ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
const isStaff = () => STAFF.includes(S.me?.role);
const isLead = () => LEADS.includes(S.me?.role);
const isAdmin = () => S.me?.role === 'admin';
const tz = () => S.boot?.settings?.timezone || 'Asia/Jakarta';
const debounce = (fn, ms) => { let t; return (...a) => { clearTimeout(t); t = setTimeout(() => fn(...a), ms); }; };
const initials = (n) => String(n || '?').split(/\s+/).map((w) => w[0]).slice(0, 2).join('').toUpperCase();

function dt(v, withYear = false) {
  if (!v) return '-';
  const d = new Date(v);
  const p = new Intl.DateTimeFormat('id-ID', { timeZone: tz(), day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit', ...(withYear ? { year: 'numeric' } : {}) }).formatToParts(d);
  const g = (t) => p.find((x) => x.type === t)?.value || '';
  const wd = HARI[new Date(d.toLocaleString('en-US', { timeZone: tz() })).getDay()];
  return `${wd} ${g('day')} ${g('month')}${withYear ? ' ' + g('year') : ''}, ${g('hour')}.${g('minute')}`;
}
function dur(h) {
  if (h === null || h === undefined) return '–';
  const a = Math.abs(Number(h));
  if (a < 1) return `${Math.max(1, Math.round(a * 60))} mnt`;
  if (a < 24) { const m = Math.round((a % 1) * 60); return `${Math.floor(a)}j${m ? ` ${m}m` : ''}`; }
  return `${Math.floor(a / 24)} hr ${Math.round(a % 24)}j`;
}
const pillP = (p) => `<span class="pill p-${p}">${PRIO[p] || p}</span>`;
const pillS = (s, long) => `<span class="pill s-${s}">${(long ? STATUS_LONG : STATUS)[s] || s}</span>`;
const escB = (t) => t.escalation_level ? `<span class="esc ${t.escalation_level === 1 ? 'l1' : ''}" title="Eskalasi level ${t.escalation_level}">L${t.escalation_level}</span>` : '';
const sev = (t) => (t.escalation_level === 2 || (t.sla_left_hours !== null && t.sla_left_hours < 0 && ACTIVE.includes(t.status))) ? 2 : t.escalation_level === 1 ? 1 : 0;
function slaText(t) {
  if (t.sla_left_hours === null || t.sla_left_hours === undefined) return '';
  return t.sla_left_hours < 0 ? `<b style="color:var(--crit)">lewat ${dur(t.sla_left_hours)}</b>` : `sisa ${dur(t.sla_left_hours)}`;
}
function waitMeter(t) {
  if (t.waiting_hours === null || t.waiting_hours === undefined) return '<span class="muted">—</span>';
  const w = Number(t.waiting_hours), l1 = Number(t.l1_hours), l2 = Number(t.l2_hours);
  return `<div class="stack" style="gap:3px"><span class="mono sub">${dur(w)} / L2 ${dur(l2)}</span>
    <div class="meter ${w >= l2 ? 'w2' : w >= l1 ? 'w1' : ''}" title="Garis = batas eskalasi ke supervisor"><i style="width:${Math.min(100, (w / l2) * 100)}%"></i><u style="left:${(l1 / l2) * 100}%"></u></div></div>`;
}

let toastT;
function toast(msg, err = false) {
  $('#toast').innerHTML = `<div class="toast ${err ? 'err' : ''}" role="status">${esc(msg)}</div>`;
  clearTimeout(toastT);
  toastT = setTimeout(() => ($('#toast').innerHTML = ''), err ? 6000 : 3500);
}

async function rpc(name, args = {}) {
  const { data, error } = await sb.rpc(name, args);
  if (error) {
    if (/JWT|session|login terlebih dahulu/i.test(error.message)) { await sb.auth.signOut(); location.reload(); }
    throw new Error(error.message.replace(/^.*?ERROR:\s*/, ''));
  }
  return data;
}
const run = (fn) => async (...a) => { try { return await fn(...a); } catch (e) { console.error(e); toast(e.message, true); } };

/** Dialog sederhana. fields: [{name,label,type,value,options,required,placeholder}] -> objek nilai atau null bila batal */
function dialog({ title, text = '', fields = [], ok = 'Simpan', danger = false }) {
  return new Promise((resolve) => {
    const field = (f) => {
      const id = `dlg-${f.name}`;
      const req = f.required ? 'required' : '';
      if (f.type === 'textarea') return `<label class="f" for="${id}">${esc(f.label)}<textarea class="inp" id="${id}" name="${f.name}" rows="${f.rows || 4}" ${req} placeholder="${esc(f.placeholder || '')}">${esc(f.value || '')}</textarea></label>`;
      if (f.type === 'select') return `<label class="f" for="${id}">${esc(f.label)}<select class="inp" id="${id}" name="${f.name}" ${req}>${f.options.map(([v, l]) => `<option value="${esc(v)}" ${String(v) === String(f.value ?? '') ? 'selected' : ''}>${esc(l)}</option>`).join('')}</select></label>`;
      if (f.type === 'checkbox') return `<label class="row" style="font-size:13px"><input type="checkbox" id="${id}" name="${f.name}" ${f.value ? 'checked' : ''}> ${esc(f.label)}</label>`;
      return `<label class="f" for="${id}">${esc(f.label)}<input class="inp" id="${id}" name="${f.name}" type="${f.type || 'text'}" value="${esc(f.value ?? '')}" ${req} placeholder="${esc(f.placeholder || '')}" ${f.step ? `step="${f.step}"` : ''} ${f.min !== undefined ? `min="${f.min}"` : ''}></label>`;
    };
    $('#modal').innerHTML = `<div class="modal-bg"><form class="modal" role="dialog" aria-modal="true" aria-label="${esc(title)}">
      <h2>${esc(title)}</h2>${text ? `<p class="muted" style="margin:0">${text}</p>` : ''}
      ${fields.map(field).join('')}
      <div class="row" style="justify-content:flex-end"><button type="button" class="btn" data-cancel>Batal</button><button class="btn ${danger ? 'danger' : 'pri'}">${esc(ok)}</button></div>
    </form></div>`;
    const form = $('#modal form');
    const close = (v) => { $('#modal').innerHTML = ''; document.removeEventListener('keydown', onKey); resolve(v); };
    const onKey = (e) => { if (e.key === 'Escape') close(null); };
    document.addEventListener('keydown', onKey);
    $('[data-cancel]', form).onclick = () => close(null);
    $('.modal-bg').onclick = (e) => { if (e.target.classList.contains('modal-bg')) close(null); };
    form.onsubmit = (e) => {
      e.preventDefault();
      const out = {};
      for (const f of fields) { const el = form.elements[f.name]; out[f.name] = f.type === 'checkbox' ? el.checked : el.value; }
      close(out);
    };
    (form.querySelector('input,textarea,select') || form.querySelector('button.pri'))?.focus();
  });
}

const safeName = (n) => (n || 'lampiran').normalize('NFKD').replace(/[^\w.\- ]+/g, '').replace(/\s+/g, '_').slice(-80) || 'lampiran';
async function uploadFiles(fileList) {
  const files = [...(fileList || [])];
  if (files.length > 5) throw new Error('Maksimal 5 lampiran.');
  const out = [];
  for (const f of files) {
    if (f.size > MAX_FILE) throw new Error(`${f.name} lebih dari 10 MB.`);
    const path = `u/${S.uid}/${crypto.randomUUID()}/${safeName(f.name)}`;
    const { error } = await sb.storage.from('attachments').upload(path, f, { contentType: f.type || 'application/octet-stream' });
    if (error) throw new Error(`Gagal mengunggah ${f.name}: ${error.message}`);
    out.push({ path, name: f.name, size: f.size, type: f.type });
  }
  return out;
}
async function signFiles(messages) {
  const paths = messages.flatMap((m) => (m.attachments || []).map((a) => a.path));
  if (!paths.length) return {};
  const { data } = await sb.storage.from('attachments').createSignedUrls(paths, 3600);
  return Object.fromEntries((data || []).filter((x) => x.signedUrl).map((x) => [x.path, x.signedUrl]));
}
function download(name, text, type = 'text/csv;charset=utf-8') {
  const url = URL.createObjectURL(new Blob([text], { type }));
  const a = Object.assign(document.createElement('a'), { href: url, download: name });
  document.body.append(a); a.click(); a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}

// ------------------------------------------------------------------ login
function viewLogin(err = '') {
  const prov = CFG.loginProviders || ['google', 'azure'];
  const ms = '<svg viewBox="0 0 20 20" aria-hidden="true"><rect x="1" y="1" width="8.5" height="8.5" fill="#f25022"/><rect x="10.5" y="1" width="8.5" height="8.5" fill="#7fba00"/><rect x="1" y="10.5" width="8.5" height="8.5" fill="#00a4ef"/><rect x="10.5" y="10.5" width="8.5" height="8.5" fill="#ffb900"/></svg>';
  $('#app').innerHTML = `<div class="login"><div class="login-card">
    <div class="logo">HD</div>
    <h1>${esc(CFG.appName || 'Helpdesk')}</h1>
    <p class="muted" style="margin:0">Laporkan masalah, pantau tiket, dan dapatkan bantuan dari tim kami.</p>
    ${err ? `<p style="color:var(--crit);margin:0">${esc(err)}</p>` : ''}
    ${prov.includes('google') ? '<button class="oauth" data-p="google">Masuk dengan Google</button>' : ''}
    ${prov.includes('azure') ? `<button class="oauth" data-p="azure">${ms} Masuk dengan Microsoft / Outlook</button>` : ''}
    ${CFG.helpdeskEmail ? `<p class="sub" style="margin:0">Tidak ingin login? Kirim email ke <b>${esc(CFG.helpdeskEmail)}</b>. Email Anda otomatis menjadi tiket dan semua balasan dikirim ke email Anda.</p>` : ''}
  </div></div>`;
  $$('.oauth').forEach((b) => (b.onclick = run(async () => {
    const { error } = await sb.auth.signInWithOAuth({
      provider: b.dataset.p,
      options: { redirectTo: location.origin + location.pathname, ...(b.dataset.p === 'azure' ? { scopes: 'email openid profile' } : {}) },
    });
    if (error) throw error;
  })));
}

// ------------------------------------------------------------------ kerangka
async function boot() {
  try {
    if (CFG.mock) sb = (await import('./mock-client.js')).createMockClient(CFG);
    else {
      if (!CFG.supabaseUrl || CFG.supabaseUrl.includes('GANTI')) {
        $('#app').innerHTML = '<div class="login"><div class="login-card"><h1>Belum dikonfigurasi</h1><p>Isi <b>supabaseUrl</b> dan <b>supabaseAnonKey</b> di file <code>web/config.js</code>, lalu muat ulang halaman ini.</p></div></div>';
        return;
      }
      const createClient = await loadSupabase();
      sb = createClient(CFG.supabaseUrl, CFG.supabaseAnonKey, { auth: { flowType: 'pkce', persistSession: true, detectSessionInUrl: true } });
    }
  } catch (e) {
    $('#app').innerHTML = `<div class="login"><div class="login-card"><h1>Tidak bisa memuat</h1><p>${esc(e.message)}</p></div></div>`;
    return;
  }
  const params = new URLSearchParams(location.search);
  if (params.get('error_description')) { viewLogin(`Login gagal: ${params.get('error_description')}`); history.replaceState(null, '', location.pathname + location.hash); return; }
  const { data } = await sb.auth.getSession();
  if (!data.session) return viewLogin();
  S.uid = data.session.user.id;
  try {
    S.boot = await rpc('app_bootstrap');
  } catch (e) {
    return viewLogin(e.message);
  }
  S.me = S.boot.me;
  document.title = S.boot.settings.app_name || 'Helpdesk';
  shell();
  window.addEventListener('hashchange', route);
  route();
  clearInterval(S.timer);
  S.timer = setInterval(autoRefresh, 30000);
}

async function reloadBoot() { S.boot = await rpc('app_bootstrap'); S.me = S.boot.me; }

function navLinks() {
  const r = S.me.role;
  if (r === 'requester') return [['#/', 'Tiket saya'], ['#/faq', 'Panduan']];
  return [['#/dashboard', 'Dashboard'], ['#/kanban', 'Kanban'], ['#/tiket', 'Tiket'],
    ...(LEADS.includes(r) ? [['#/eskalasi', 'Eskalasi'], ['#/pengguna', 'Pengguna']] : []),
    ['#/faq', 'Panduan'], ['#/pengaturan', 'Pengaturan']];
}

function shell() {
  const me = S.me;
  $('#app').innerHTML = `<header class="app"><div class="bar">
      <a class="brand" href="#/"><div class="logo">HD</div><b>${esc(S.boot.settings.app_name || 'Helpdesk')}</b></a>
      <nav class="tabs" aria-label="Menu utama">${navLinks().map(([h, l]) => `<a href="${h}" data-nav="${h}">${l}<span data-count="${h}"></span></a>`).join('')}</nav>
      <div class="who">
        ${isStaff() ? `<a class="btn sm pri" href="#/lapor" style="text-decoration:none">+ Tiket</a>
          <button class="btn sm" id="availBtn" title="Saat tidak tersedia, Anda tidak menerima tiket baru otomatis">${me.is_available ? '<span class="dot on"></span>Tersedia' : '<span class="dot"></span>Cuti'}</button>` : ''}
        <a href="#/profil" class="row" style="gap:6px;text-decoration:none;color:inherit"><span class="av">${esc(initials(me.name))}</span><span>${esc(me.name)} <span class="muted">· ${ROLE[me.role]}</span></span></a>
        <button class="btn sm" id="logoutBtn">Keluar</button>
      </div></div></header>
    <main id="view"></main>`;
  $('#logoutBtn').onclick = run(async () => { await sb.auth.signOut(); location.hash = ''; location.reload(); });
  if ($('#availBtn')) $('#availBtn').onclick = run(async () => {
    const r = await rpc('set_my_availability', { p_available: !S.me.is_available });
    S.me.is_available = r.is_available;
    toast(r.is_available ? 'Anda tersedia untuk tiket baru.' : 'Anda ditandai cuti. Tiket baru tidak ditugaskan ke Anda.');
    shell(); route();
  });
}

const ROUTES = [
  [/^#?\/?$/, () => (isStaff() ? (location.hash = '#/dashboard') : viewPortal())],
  [/^#\/tiket\/(\d+)$/, (m) => viewTicket(Number(m[1]))],
  [/^#\/tiket$/, () => viewTickets()],
  [/^#\/kanban$/, () => viewKanban()],
  [/^#\/dashboard$/, () => viewDashboard()],
  [/^#\/eskalasi$/, () => viewEscalations()],
  [/^#\/pengguna$/, () => viewUsers()],
  [/^#\/pengaturan$/, () => viewSettings()],
  [/^#\/faq$/, () => viewFaq()],
  [/^#\/lapor$/, () => viewStaffReport()],
  [/^#\/profil$/, () => viewProfile()],
];

async function route(silent = false) {
  const h = location.hash || '#/';
  $$('[data-nav]').forEach((a) => {
    const n = a.dataset.nav;
    const on = h === n || (n === '#/tiket' && h.startsWith('#/tiket/') && isStaff()) || (n === '#/' && h.startsWith('#/tiket/') && !isStaff());
    if (on) a.setAttribute('aria-current', 'page'); else a.removeAttribute('aria-current');
  });
  const r = ROUTES.find(([re]) => re.test(h));
  if (!r) { location.hash = '#/'; return; }
  S.view = h;
  const main = $('#view');
  if (!main) return;
  if (!silent) main.innerHTML = '<div class="loading">Memuat…</div>';
  const scroll = window.scrollY;
  try {
    await r[1](h.match(r[0]));
    if (silent) window.scrollTo(0, scroll); else window.scrollTo(0, 0);
  } catch (e) {
    console.error(e);
    main.innerHTML = `<div class="panel"><h2>Tidak bisa memuat halaman</h2><p>${esc(e.message)}</p><div><a class="btn" href="#/">Kembali</a></div></div>`;
  }
}

function autoRefresh() {
  if (document.hidden || $('#modal').innerHTML || document.activeElement?.matches('input,textarea,select')) return;
  if ($$('textarea').some((t) => t.value.trim())) return;
  if (/^#\/(dashboard|kanban|tiket|eskalasi)/.test(location.hash) || (location.hash || '#/') === '#/') route(true);
}

// ------------------------------------------------------------------ portal pelapor
async function viewPortal() {
  const [tickets] = await Promise.all([rpc('list_tickets', { p_filter: 'all', p_limit: 100 })]);
  const cats = S.boot.categories.filter((c) => c.is_active);
  const depts = [...new Set(cats.map((c) => c.department_name))];
  const anns = S.boot.announcements;
  $('#view').innerHTML = `
    ${anns.map((a) => `<div class="banner"><b>${esc(a.title)}</b> — ${esc(a.body)}</div>`).join('')}
    <div class="page-head"><h1>Halo, ${esc(S.me.name.split(' ')[0])}</h1><span class="muted">Ada yang bisa kami bantu?</span></div>
    <div class="split">
      <div class="panel">
        <h2>Buat tiket baru</h2>
        <form class="stack" id="newForm">
          <label class="f" for="nfCat">Kategori masalah
            <select class="inp" id="nfCat" required><option value="">Pilih kategori…</option>
              ${depts.map((d) => `<optgroup label="${esc(d)}">${cats.filter((c) => c.department_name === d).map((c) => `<option value="${c.id}">${esc(c.name)}</option>`).join('')}</optgroup>`).join('')}
            </select></label>
          <label class="f" for="nfDesc">Jelaskan masalahnya
            <textarea class="inp" id="nfDesc" rows="6" required minlength="10" placeholder="Apa yang terjadi, sejak kapan, di mana (lantai/ruang), nama perangkat atau aplikasinya"></textarea></label>
          <div id="kbSuggest"></div>
          <label class="f" for="nfFiles">Lampiran (opsional, maks. 5 file @10 MB)
            <input class="inp" id="nfFiles" type="file" multiple accept="image/*,.pdf,.doc,.docx,.xls,.xlsx,.txt,.zip"></label>
          <div class="row spread"><span class="sub">${CFG.helpdeskEmail || S.boot.settings.helpdesk_email ? `Bisa juga lewat email ke ${esc(S.boot.settings.helpdesk_email || CFG.helpdeskEmail)}` : ''}</span>
            <button class="btn pri" id="nfSubmit">Kirim tiket</button></div>
        </form>
      </div>
      <div class="panel">
        <h2>Tiket saya</h2>
        ${tickets.length ? `<div class="stack">${tickets.map((t) => `<a href="#/tiket/${t.id}" class="panel" style="padding:10px 12px;gap:4px;text-decoration:none;color:inherit">
            <div class="row spread"><span class="code">${t.code}</span>${pillS(t.status)}</div>
            <div style="font-weight:600">${esc(t.subject)}</div>
            <div class="sub">${esc(t.category_name || '-')} · ${dt(t.created_at)}${t.status === 'resolved' ? ' · <b style="color:var(--ok)">mohon konfirmasi</b>' : ''}</div></a>`).join('')}</div>`
          : '<div class="empty">Belum ada tiket. Laporan yang Anda kirim akan muncul di sini.</div>'}
      </div>
    </div>`;
  const desc = $('#nfDesc');
  const suggest = debounce(run(async () => {
    const text = desc.value.trim();
    if (text.length < 12) { $('#kbSuggest').innerHTML = ''; return; }
    const list = await rpc('suggest_kb', { p_text: text });
    $('#kbSuggest').innerHTML = list.length ? `<div class="suggest"><b>Mungkin panduan ini bisa membantu</b>
      ${list.map((a) => `<details class="kb"><summary>${esc(a.title)}</summary><p>${esc(a.body)}</p>
        <div class="row" style="margin-top:8px"><button type="button" class="btn sm ok" data-solved="${a.id}">Masalah saya teratasi</button></div></details>`).join('')}</div>` : '';
    $$('[data-solved]').forEach((b) => (b.onclick = run(async () => {
      await rpc('kb_feedback', { p_id: Number(b.dataset.solved), p_helpful: true });
      $('#newForm').reset(); $('#kbSuggest').innerHTML = '';
      toast('Senang bisa membantu! Tiket tidak perlu dibuat.');
    })));
  }), 600);
  desc.addEventListener('input', suggest);
  $('#newForm').onsubmit = run(async (e) => {
    e.preventDefault();
    const btn = $('#nfSubmit'); btn.disabled = true; btn.textContent = 'Mengirim…';
    try {
      const files = await uploadFiles($('#nfFiles').files);
      const t = await rpc('create_ticket', { p_category_id: Number($('#nfCat').value), p_description: desc.value, p_attachments: files });
      toast(`Tiket ${t.code} berhasil dibuat.`);
      location.hash = `#/tiket/${t.id}`;
    } finally { btn.disabled = false; btn.textContent = 'Kirim tiket'; }
  });
}

// ------------------------------------------------------------------ detail tiket
async function viewTicket(id) {
  const t = await rpc('get_ticket', { p_id: id });
  const urls = await signFiles(t.messages);
  const manage = t.can_manage && !t.is_requester;
  const closed = ['closed', 'cancelled'].includes(t.status);
  const fileLinks = (m) => (m.attachments || []).length ? `<div class="files">${m.attachments.map((a) => urls[a.path]
      ? `<a class="file" href="${esc(urls[a.path])}" target="_blank" rel="noopener">📎 ${esc(a.name)}</a>` : `<span class="file">📎 ${esc(a.name)}</span>`).join('')}</div>` : '';
  const msgs = t.messages.map((m) => `<div class="m ${m.is_internal ? 'internal' : m.author_type}">
      <header><b>${m.is_internal ? '🔒 Catatan internal · ' : ''}${esc(m.author_name || 'Sistem')}</b><span>${dt(m.created_at)}${m.source === 'email' ? ' · via email' : ''}</span></header>
      <div class="body">${esc(m.body)}</div>${fileLinks(m)}</div>`).join('');

  const requesterActions = t.is_requester ? `
    ${t.status === 'resolved' ? `<div class="panel" style="border-color:var(--ok)"><h3>Apakah masalah Anda sudah teratasi?</h3>
      <div class="row"><button class="btn ok" id="okBtn">Sudah selesai</button><button class="btn" id="noBtn">Belum selesai</button></div></div>` : ''}
    ${['resolved', 'closed'].includes(t.status) && !t.csat_score ? `<div class="panel"><h3>Beri penilaian layanan</h3>
      <div class="stars" role="group" aria-label="Nilai">${[1, 2, 3, 4, 5].map((n) => `<button type="button" data-star="${n}" aria-pressed="false">${'★'.repeat(n)}</button>`).join('')}</div>
      <textarea class="inp" id="csatTxt" rows="2" placeholder="Saran atau komentar (opsional)"></textarea>
      <div><button class="btn pri" id="csatBtn" disabled>Kirim penilaian</button></div></div>` : ''}
    ${t.csat_score ? `<div class="sub">Penilaian Anda: <b>${'★'.repeat(t.csat_score)}</b>${t.csat_comment ? ` · “${esc(t.csat_comment)}”` : ''}</div>` : ''}` : '';

  const composer = closed ? `<div class="sub">Tiket sudah ${STATUS[t.status].toLowerCase()}. ${t.is_requester ? '<a href="#/">Buat tiket baru</a> bila masih ada kendala.' : ''}</div>` : `
    <form class="panel" id="replyForm" style="gap:8px">
      <textarea class="inp" id="replyTxt" rows="4" placeholder="${manage ? `Balas ${esc(t.requester_name)} (dikirim ke emailnya)` : 'Tambahkan informasi atau balas petugas'}"></textarea>
      <div class="row spread"><div class="row">
        ${manage ? `<select class="inp" id="cannedSel" style="width:auto"><option value="">Template balasan…</option>${S.boot.canned.map((c) => `<option value="${c.id}">${esc(c.title)}</option>`).join('')}</select>
          <label class="row sub"><input type="checkbox" id="internalChk"> Catatan internal</label>` : ''}
        <input type="file" id="replyFiles" multiple class="sub" style="max-width:220px" aria-label="Lampiran">
      </div>
      <div class="row">${manage && !t.assignee_id ? '<button type="button" class="btn" id="claimBtn">Ambil tiket</button>' : ''}
        ${manage && ACTIVE.includes(t.status) && t.status !== 'pending_user' ? '<button type="button" class="btn" id="waitBtn">Tunggu pelapor</button>' : ''}
        ${manage && t.status !== 'resolved' ? '<button type="button" class="btn ok" id="resolveBtn">Tandai selesai</button>' : ''}
        ${t.is_requester && ACTIVE.includes(t.status) ? '<button type="button" class="btn danger" id="cancelBtn">Batalkan tiket</button>' : ''}
        <button class="btn pri" id="sendBtn">Kirim</button></div></div>
    </form>`;

  const side = manage || isStaff() ? `
    <div class="panel">
      <label class="f" for="dStatus">Status<select class="inp" id="dStatus" ${manage ? '' : 'disabled'}>${Object.entries(STATUS).map(([k, v]) => `<option value="${k}" ${t.status === k ? 'selected' : ''}>${v}</option>`).join('')}</select></label>
      <label class="f" for="dPrio">Prioritas<select class="inp" id="dPrio" ${manage ? '' : 'disabled'}>${Object.entries(PRIO).map(([k, v]) => `<option value="${k}" ${t.priority === k ? 'selected' : ''}>${v}</option>`).join('')}</select></label>
      <label class="f" for="dCat">Kategori<select class="inp" id="dCat" ${manage ? '' : 'disabled'}><option value="">— Belum dipilih —</option>${S.boot.categories.map((c) => `<option value="${c.id}" ${t.category_id === c.id ? 'selected' : ''}>${esc(c.name)} · ${esc(c.department_name)}</option>`).join('')}</select></label>
      <label class="f" for="dAsg">Petugas<select class="inp" id="dAsg" ${manage && isLead() ? '' : 'disabled'}><option value="">— Belum ada —</option>${S.boot.staff.filter((s) => s.department_id === t.department_id || s.id === t.assignee_id || ['manager', 'admin'].includes(s.role)).map((s) => `<option value="${s.id}" ${t.assignee_id === s.id ? 'selected' : ''}>${esc(s.name)}${s.is_available ? '' : ' (cuti)'}</option>`).join('')}</select></label>
      ${!isLead() && manage ? '<p class="sub" style="margin:0">Pengalihan ke petugas lain dilakukan oleh atasan.</p>' : ''}
    </div>
    <div class="panel slabox">
      <div><span class="sub">Respon pertama · target ${dt(t.due_response_at)}</span>${t.first_response_at ? `<b style="color:${new Date(t.first_response_at) <= new Date(t.due_response_at) ? 'var(--ok)' : 'var(--crit)'}">${new Date(t.first_response_at) <= new Date(t.due_response_at) ? 'Tepat waktu' : 'Terlambat'} · ${dt(t.first_response_at)}</b>` : '<b>Belum ada</b>'}</div>
      <div><span class="sub">Penyelesaian · target ${dt(t.due_resolution_at)}</span>${t.resolved_at ? `<b style="color:${new Date(t.resolved_at) <= new Date(t.due_resolution_at) ? 'var(--ok)' : 'var(--crit)'}">Selesai ${dt(t.resolved_at)}</b>` : `<b>${slaText(t) || '—'}</b>`}</div>
      <div><span class="sub">Menunggu respon petugas</span>${waitMeter(t)}</div>
    </div>
    ${t.escalations.filter((e) => !e.resolved_at).map((e) => `<div class="esc-card" style="grid-template-columns:auto 1fr"><div class="lv ${e.level === 2 ? 'l2' : ''}">L${e.level}</div>
      <div><b>${esc(e.reason)}</b><div class="sub">ke ${esc(e.escalated_to_name || '-')} · ${dt(e.created_at)}</div>
      ${e.acknowledged_at ? '<span class="pill s-resolved">Ditanggapi</span>' : isLead() ? `<button class="btn sm" data-ack="${e.id}">Tandai ditanggapi</button>` : ''}</div></div>`).join('')}
    <div class="panel"><h3>Riwayat</h3><div class="timeline">${t.events.map((e) => `<div class="${e.event_type === 'escalated' ? 'e' : ''}"><span class="sub mono">${dt(e.created_at)}</span><br>${esc(e.actor_name ? e.actor_name + ': ' : '')}${esc(e.note || e.event_type)}</div>`).join('')}</div></div>` : `
    <div class="panel"><dl class="facts">
      <dt>Status</dt><dd>${pillS(t.status, true)}</dd><dt>Kategori</dt><dd>${esc(t.category_name || '-')}</dd>
      <dt>Prioritas</dt><dd>${PRIO[t.priority]}</dd><dt>Petugas</dt><dd>${esc(t.assignee_name || 'sedang dicarikan')}</dd>
      <dt>Dibuat</dt><dd>${dt(t.created_at)}</dd><dt>Target selesai</dt><dd>${dt(t.due_resolution_at)}</dd>
      ${t.escalation_level ? `<dt>Eskalasi</dt><dd>diteruskan ke ${t.escalation_level === 1 ? 'supervisor' : 'manager'}</dd>` : ''}</dl></div>`;

  $('#view').innerHTML = `
    <div class="page-head"><div class="stack" style="gap:4px">
        <div class="row"><a href="${isStaff() ? '#/tiket' : '#/'}" class="sub">← Kembali</a><span class="code">${t.code}</span>${escB(t)}${pillS(t.status, t.is_requester)}${pillP(t.priority)}</div>
        <h1>${esc(t.subject)}</h1>
        <div class="sub">${esc(t.requester_name)}${t.requester_email ? ' · ' + esc(t.requester_email) : ''}${t.requester_phone ? ' · ' + esc(t.requester_phone) : ''} · via ${CHANNEL[t.channel] || t.channel} · ${dt(t.created_at)}${!t.requester_linked && manage ? ' · <span title="Pelapor belum pernah login; semua balasan dikirim ke emailnya">hanya email</span>' : ''}</div>
      </div></div>
    <div class="split">
      <div class="stack" style="gap:16px">${requesterActions}<div class="conv">${msgs}</div>${composer}</div>
      <div class="stack" style="gap:12px">${side}</div>
    </div>`;
  bindTicket(t);
}

function bindTicket(t) {
  const id = t.id;
  const refresh = () => viewTicket(id);
  const upd = run(async (args, msg) => { await rpc('update_ticket', { p_ticket_id: id, ...args }); toast(msg); await refresh(); });
  if ($('#dStatus')) $('#dStatus').onchange = async (e) => {
    const v = e.target.value;
    if (v === 'resolved') return resolveFlow();
    upd({ p_status: v }, 'Status diperbarui.');
  };
  if ($('#dPrio')) $('#dPrio').onchange = (e) => upd({ p_priority: e.target.value }, 'Prioritas dan target SLA diperbarui.');
  if ($('#dCat')) $('#dCat').onchange = (e) => e.target.value && upd({ p_category_id: Number(e.target.value) }, 'Kategori diperbarui. Tiket dipindah ke departemen terkait bila perlu.');
  if ($('#dAsg')) $('#dAsg').onchange = (e) => upd(e.target.value ? { p_assignee_id: e.target.value } : { p_clear_assignee: true }, 'Petugas diperbarui.');
  $$('[data-ack]').forEach((b) => (b.onclick = run(async () => { await rpc('ack_escalation', { p_escalation_id: Number(b.dataset.ack) }); toast('Eskalasi ditandai ditanggapi.'); refresh(); })));
  const resolveFlow = async () => {
    const v = await dialog({ title: `Tandai ${t.code} selesai`, text: 'Catatan ini dikirim ke pelapor bersama permintaan konfirmasi.', ok: 'Tandai selesai',
      fields: [{ name: 'note', label: 'Catatan penyelesaian', type: 'textarea', value: $('#replyTxt')?.value || '', placeholder: 'Mis. Switch sudah diganti, koneksi normal kembali.' }] });
    if (!v) { refresh(); return; }
    upd({ p_status: 'resolved', p_note: v.note }, 'Ditandai selesai. Pelapor diminta konfirmasi.');
  };
  if ($('#resolveBtn')) $('#resolveBtn').onclick = resolveFlow;
  if ($('#claimBtn')) $('#claimBtn').onclick = () => upd({ p_assignee_id: S.me.id }, 'Tiket kini ditangani oleh Anda.');
  if ($('#waitBtn')) $('#waitBtn').onclick = () => upd({ p_status: 'pending_user', p_note: $('#replyTxt').value.trim() || null }, 'Menunggu pelapor. Timer eskalasi berhenti sampai pelapor membalas.');
  if ($('#cannedSel')) $('#cannedSel').onchange = (e) => { const c = S.boot.canned.find((x) => String(x.id) === e.target.value); if (c) $('#replyTxt').value = c.body; e.target.value = ''; };
  if ($('#cancelBtn')) $('#cancelBtn').onclick = run(async () => {
    const v = await dialog({ title: 'Batalkan tiket?', text: 'Petugas akan diberi tahu bahwa tiket ini tidak perlu ditindaklanjuti.', ok: 'Batalkan tiket', danger: true });
    if (!v) return;
    await rpc('cancel_ticket', { p_ticket_id: id }); toast('Tiket dibatalkan.'); refresh();
  });
  if ($('#replyForm')) $('#replyForm').onsubmit = run(async (e) => {
    e.preventDefault();
    const body = $('#replyTxt').value.trim();
    const filesEl = $('#replyFiles');
    if (!body && !filesEl.files.length) return toast('Tulis pesan terlebih dahulu.', true);
    const btn = $('#sendBtn'); btn.disabled = true;
    try {
      const files = await uploadFiles(filesEl.files);
      const internal = $('#internalChk')?.checked || false;
      await rpc('reply_ticket', { p_ticket_id: id, p_body: body, p_internal: internal, p_attachments: files });
      toast(internal ? 'Catatan internal disimpan.' : 'Pesan terkirim.');
      $('#replyTxt').value = '';
      await refresh();
    } finally { btn.disabled = false; }
  });
  if ($('#okBtn')) $('#okBtn').onclick = run(async () => { await rpc('confirm_resolution', { p_ticket_id: id, p_solved: true }); toast('Terima kasih! Tiket ditutup.'); refresh(); });
  if ($('#noBtn')) $('#noBtn').onclick = run(async () => {
    await rpc('confirm_resolution', { p_ticket_id: id, p_solved: false });
    toast('Tiket dibuka kembali. Jelaskan apa yang masih bermasalah.'); await refresh(); $('#replyTxt')?.focus();
  });
  let star = 0;
  $$('[data-star]').forEach((b) => (b.onclick = () => {
    star = Number(b.dataset.star);
    $$('[data-star]').forEach((x) => x.setAttribute('aria-pressed', Number(x.dataset.star) === star));
    $('#csatBtn').disabled = false;
  }));
  if ($('#csatBtn')) $('#csatBtn').onclick = run(async () => { await rpc('rate_ticket', { p_ticket_id: id, p_score: star, p_comment: $('#csatTxt').value }); toast('Terima kasih atas penilaian Anda!'); refresh(); });
}

// ------------------------------------------------------------------ dashboard
async function viewDashboard() {
  const d = await rpc('dashboard');
  const k = d.kpi;
  const colors = { open: 'var(--col-open)', assigned: 'var(--col-assigned)', in_progress: 'var(--col-progress)', pending_user: 'var(--col-pending)', resolved: 'var(--col-resolved)' };
  const st = Object.keys(colors).map((s) => [s, d.status[s] || 0]);
  const tot = st.reduce((a, [, n]) => a + n, 0);
  const max = Math.max(4, ...d.trend.map((x) => Math.max(x.created, x.resolved)));
  const W = 560, H = 170, pl = 28, pb = 22, bw = (W - pl) / d.trend.length, y = (v) => H - pb - (v / max) * (H - pb - 10);
  const ticks = [0, Math.round(max / 2), max];
  const chart = `<svg viewBox="0 0 ${W} ${H}" role="img" aria-label="Tiket masuk dan selesai 14 hari terakhir">
    ${ticks.map((v) => `<line x1="${pl}" x2="${W}" y1="${y(v)}" y2="${y(v)}" stroke="var(--line)"/><text x="${pl - 6}" y="${y(v) + 3}" text-anchor="end">${v}</text>`).join('')}
    ${d.trend.map((t, i) => { const x = pl + i * bw; const [, mo, da] = t.day.split('-');
      return `<rect x="${x + bw * 0.14}" y="${y(t.created)}" width="${bw * 0.34}" height="${y(0) - y(t.created)}" rx="2" fill="var(--col-open)"><title>${t.created} masuk</title></rect>
        <rect x="${x + bw * 0.52}" y="${y(t.resolved)}" width="${bw * 0.34}" height="${y(0) - y(t.resolved)}" rx="2" fill="var(--col-resolved)"><title>${t.resolved} selesai</title></rect>
        ${i % 2 || i === d.trend.length - 1 ? `<text x="${x + bw / 2}" y="${H - 6}" text-anchor="middle">${+da}/${+mo}</text>` : ''}`; }).join('')}</svg>`;
  $('#view').innerHTML = `
    <div class="page-head"><h1>Dashboard</h1><span class="sub">${S.me.role === 'agent' ? 'Tiket departemen Anda' : S.me.role === 'supervisor' ? 'Departemen ' + esc(S.me.department_name || '') : 'Semua departemen'} · diperbarui otomatis tiap 30 detik</span></div>
    <div class="kpis">
      <div class="kpi"><span>Tiket aktif</span><b>${k.active}</b><small>${k.unassigned} belum ada petugas</small></div>
      <div class="kpi ${k.overdue ? 'crit' : ''}"><span>Lewat SLA</span><b>${k.overdue}</b><small>target penyelesaian</small></div>
      <div class="kpi ${k.escalated ? 'warn' : ''}"><span>Dieskalasi</span><b>${k.escalated}</b><small>${k.escalated_l2} di level manager</small></div>
      <div class="kpi"><span>Respon pertama</span><b>${dur(k.avg_first_response_hours)}</b><small>rata-rata 30 hari</small></div>
      <div class="kpi"><span>Kepatuhan SLA</span><b>${k.sla_pct === null ? '–' : Math.round(k.sla_pct) + '%'}</b><small>${k.resolved_30d} selesai 30 hari</small></div>
      <div class="kpi"><span>Kepuasan</span><b>${k.csat ? Number(k.csat).toFixed(1) : '–'}<small style="font-size:13px"> / 5</small></b><small>${k.csat_n} penilaian</small></div>
    </div>
    <div class="grid2">
      <div class="panel"><h2>Perlu perhatian <span class="sub">eskalasi, lewat SLA, tanpa petugas</span></h2>
        ${d.attention.length ? `<div class="tbl"><table><tbody>${d.attention.map((t) => `<tr class="click sev-${sev(t) || 1}" data-open="${t.id}">
          <td><span class="code">${t.code}</span> ${escB(t)}<div class="sub">${esc(t.subject)}</div></td>
          <td>${pillP(t.priority)}<div class="sub">${t.assignee_name ? esc(t.assignee_name) : '<b style="color:var(--crit)">Tanpa petugas</b>'}</div></td>
          <td class="num sub">${slaText(t)}</td></tr>`).join('')}</tbody></table></div>` : '<div class="empty">Tidak ada yang perlu perhatian.</div>'}
      </div>
      <div class="panel"><h2>Status tiket <span class="sub">${tot} tiket</span></h2>
        <div class="stackbar">${st.map(([s, n]) => (n ? `<i style="flex:${n};background:${colors[s]}" title="${STATUS[s]}: ${n}"></i>` : '')).join('')}</div>
        <div class="legend">${st.map(([s, n]) => `<span><i style="background:${colors[s]}"></i>${STATUS[s]} <b class="mono">${n}</b></span>`).join('')}</div>
        <div class="row spread"><h3>Tren 14 hari</h3><span class="legend"><span><i style="background:var(--col-open)"></i>Masuk</span><span><i style="background:var(--col-resolved)"></i>Selesai</span></span></div>
        <div class="chart">${chart}</div>
      </div>
    </div>
    <div class="grid2">
      ${d.departments.length ? `<div class="panel"><h2>Per departemen</h2><div class="tbl"><table><thead><tr><th>Departemen</th><th class="num">Aktif</th><th class="num">Lewat SLA</th><th class="num">Eskalasi</th><th class="num">Kepuasan</th></tr></thead><tbody>
        ${d.departments.map((r) => `<tr><td>${esc(r.name)}</td><td class="num">${r.active}</td><td class="num" ${r.overdue ? 'style="color:var(--crit);font-weight:600"' : ''}>${r.overdue}</td><td class="num">${r.escalated}</td><td class="num">${r.csat ? Number(r.csat).toFixed(1) : '–'}</td></tr>`).join('')}</tbody></table></div></div>` : ''}
      <div class="panel"><h2>Petugas <span class="sub">30 hari</span></h2><div class="tbl"><table><thead><tr><th>Nama</th><th class="num">Aktif</th><th class="num">Selesai</th><th class="num">Eskalasi</th><th class="num">Respon</th><th class="num">Nilai</th></tr></thead><tbody>
        ${d.agents.map((a) => `<tr><td>${esc(a.name)}${a.is_available ? '' : ' <span class="pill p-low">cuti</span>'}<div class="sub">${esc(a.department || '')}</div></td><td class="num">${a.active}</td><td class="num">${a.resolved_30d}</td><td class="num" ${a.escalated ? 'style="color:var(--crit);font-weight:600"' : ''}>${a.escalated}</td><td class="num">${dur(a.avg_first_response_hours)}</td><td class="num">${a.csat ? Number(a.csat).toFixed(1) : '–'}</td></tr>`).join('') || '<tr><td colspan="6" class="empty">Belum ada petugas. Tambahkan di menu Pengguna.</td></tr>'}</tbody></table></div></div>
      ${d.categories.length ? `<div class="panel"><h2>Kategori terbanyak <span class="sub">30 hari</span></h2>${d.categories.map((c) => `<div><div class="row spread"><span>${esc(c.name)}</span><b class="mono">${c.n}</b></div><div class="meter" style="border:0"><i style="width:${(c.n / d.categories[0].n) * 100}%"></i></div></div>`).join('')}</div>` : ''}
    </div>`;
  $$('[data-open]').forEach((el) => (el.onclick = () => (location.hash = `#/tiket/${el.dataset.open}`)));
}

// ------------------------------------------------------------------ daftar tiket
const LIST = { filter: 'active', q: '', prio: '' };
async function viewTickets() {
  const list = await rpc('list_tickets', { p_filter: LIST.filter, p_q: LIST.q || null, p_priority: LIST.prio || null });
  const f = [['active', 'Aktif'], ['mine', 'Tugas saya'], ['unassigned', 'Tanpa petugas'], ['escalated', 'Dieskalasi'], ['overdue', 'Lewat SLA'], ['done', 'Selesai'], ['requested', 'Laporan saya'], ['all', 'Semua']];
  $('#view').innerHTML = `
    <div class="page-head"><h1>Tiket</h1>${isLead() ? '<button class="btn" id="csvBtn">Ekspor CSV (90 hari)</button>' : ''}</div>
    <div class="row">
      <div class="seg" role="group" aria-label="Filter">${f.map(([k, l]) => `<button data-filter="${k}" aria-pressed="${LIST.filter === k}">${l}</button>`).join('')}</div>
      <select class="inp" id="prioSel" style="width:auto" aria-label="Prioritas"><option value="">Semua prioritas</option>${Object.entries(PRIO).map(([k, v]) => `<option value="${k}" ${LIST.prio === k ? 'selected' : ''}>${v}</option>`).join('')}</select>
      <input class="inp" id="qInp" placeholder="Cari kode, perihal, nama atau email pelapor" value="${esc(LIST.q)}" style="flex:1 1 220px;width:auto">
    </div>
    <div class="tbl"><table><thead><tr><th>Tiket</th><th>Pelapor</th><th>Prioritas</th><th>Status</th><th>Petugas</th><th>Menunggu respon</th><th class="num">SLA selesai</th></tr></thead><tbody>
      ${list.map((t) => `<tr class="click ${sev(t) ? 'sev-' + sev(t) : ''}" data-open="${t.id}">
        <td><span class="code">${t.code}</span> ${escB(t)}<div style="font-weight:500">${esc(t.subject)}</div><div class="sub">${esc(t.category_name || 'tanpa kategori')} · ${CHANNEL[t.channel]}</div></td>
        <td>${esc(t.requester_name)}<div class="sub">${dt(t.created_at)}</div></td><td>${pillP(t.priority)}</td><td>${pillS(t.status)}</td>
        <td>${t.assignee_name ? esc(t.assignee_name) : '<b style="color:var(--crit)">Belum ada</b>'}</td>
        <td>${waitMeter(t)}</td><td class="num sub">${slaText(t) || (t.csat_score ? '★ ' + t.csat_score : '')}</td></tr>`).join('') || '<tr><td colspan="7" class="empty">Tidak ada tiket yang cocok.</td></tr>'}
    </tbody></table></div>
    <p class="sub" style="margin:0">"Menunggu respon" dihitung dalam jam kerja sejak tiket dibuat atau pelapor terakhir membalas. Garis tipis = batas eskalasi ke supervisor, ujung bar = ke manager.</p>`;
  $$('[data-open]').forEach((el) => (el.onclick = () => (location.hash = `#/tiket/${el.dataset.open}`)));
  $$('[data-filter]').forEach((b) => (b.onclick = () => { LIST.filter = b.dataset.filter; viewTickets(); }));
  $('#prioSel').onchange = (e) => { LIST.prio = e.target.value; viewTickets(); };
  $('#qInp').oninput = debounce(async (e) => { LIST.q = e.target.value; await viewTickets(); const q = $('#qInp'); q.focus(); q.setSelectionRange(q.value.length, q.value.length); }, 400);
  if ($('#csvBtn')) $('#csvBtn').onclick = run(async () => {
    const rows = await rpc('export_tickets', { p_days: 90 });
    const cols = [['Kode', (r) => r.code], ['Dibuat', (r) => dt(r.created_at, true)], ['Pelapor', (r) => r.requester_name], ['Email pelapor', (r) => r.requester_email],
      ['Departemen', (r) => r.department_name], ['Kategori', (r) => r.category_name], ['Perihal', (r) => r.subject], ['Saluran', (r) => CHANNEL[r.channel]],
      ['Prioritas', (r) => PRIO[r.priority]], ['Status', (r) => STATUS[r.status]], ['Petugas', (r) => r.assignee_name],
      ['Respon pertama', (r) => dt(r.first_response_at, true)], ['Selesai', (r) => dt(r.resolved_at, true)], ['Target selesai', (r) => dt(r.due_resolution_at, true)],
      ['Tepat SLA', (r) => (r.resolved_at ? (new Date(r.resolved_at) <= new Date(r.due_resolution_at) ? 'Ya' : 'Tidak') : '')],
      ['Eskalasi', (r) => r.escalation_level], ['Dibuka ulang', (r) => r.reopen_count], ['Nilai', (r) => r.csat_score ?? '']];
    const q = (v) => { const s = String(v ?? '').replace(/^-$/, ''); return /[",;\n]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s; };
    download('tiket-90-hari.csv', '﻿' + [cols.map((c) => c[0]).join(','), ...rows.map((r) => cols.map((c) => q(c[1](r))).join(','))].join('\n'));
  });
}

// ------------------------------------------------------------------ kanban
const KB_COLS = [['open', 'Baru', '--col-open'], ['assigned', 'Ditugaskan', '--col-assigned'], ['in_progress', 'Dikerjakan', '--col-progress'],
  ['pending_user', 'Menunggu pelapor', '--col-pending'], ['resolved', 'Selesai', '--col-resolved'], ['closed', 'Ditutup (7 hari)', '--col-closed']];
const BOARD = { who: 'all', prio: '' };
async function viewKanban() {
  let list = await rpc('list_tickets', { p_filter: 'kanban', p_priority: BOARD.prio || null, p_limit: 500 });
  if (BOARD.who === 'mine') list = list.filter((t) => t.assignee_id === S.me.id);
  if (BOARD.who === 'unassigned') list = list.filter((t) => !t.assignee_id);
  const card = (t) => `<article class="card ${sev(t) ? 'sev-' + sev(t) : ''}" draggable="true" data-id="${t.id}" data-status="${t.status}" tabindex="0" aria-label="${t.code} ${esc(t.subject)}">
      <div class="row spread"><span class="code">${t.code}</span><span class="row" style="gap:4px">${escB(t)}${pillP(t.priority)}</span></div>
      <div class="t">${esc(t.subject)}</div>
      <div class="sub">${esc(t.requester_name)} · ${esc(t.category_name || 'tanpa kategori')}</div>
      <div class="meta"><span class="row" style="gap:6px">${t.assignee_name ? `<span class="av" title="${esc(t.assignee_name)}">${esc(initials(t.assignee_name))}</span>${esc(t.assignee_name.split(' ')[0])}` : '<b style="color:var(--crit)">Tanpa petugas</b>'}</span>
        <span>${t.waiting_hours !== null && t.waiting_hours !== undefined ? `<span title="Menunggu respon petugas">⏱ ${dur(t.waiting_hours)}</span>` : t.csat_score ? '★ ' + t.csat_score : ''}</span></div>
      <div class="row spread"><span class="sub">${slaText(t)}</span><button class="btn sm" data-move="${t.id}" aria-label="Pindahkan ${t.code}">Pindah ▾</button></div>
    </article>`;
  $('#view').innerHTML = `
    <div class="page-head"><h1>Kanban</h1><span class="sub">Geser kartu ke kolom lain untuk mengubah status, atau tekan “Pindah”.</span></div>
    <div class="row">
      <div class="seg" role="group" aria-label="Tampilkan">${[['all', 'Semua'], ['mine', 'Tugas saya'], ['unassigned', 'Tanpa petugas']].map(([k, l]) => `<button data-who="${k}" aria-pressed="${BOARD.who === k}">${l}</button>`).join('')}</div>
      <select class="inp" id="bPrio" style="width:auto" aria-label="Prioritas"><option value="">Semua prioritas</option>${Object.entries(PRIO).map(([k, v]) => `<option value="${k}" ${BOARD.prio === k ? 'selected' : ''}>${v}</option>`).join('')}</select>
    </div>
    <div class="board">${KB_COLS.map(([s, label, c]) => { const items = list.filter((t) => t.status === s);
      return `<section class="col" data-col="${s}" style="--c:var(${c})"><div class="col-head"><b>${label}</b><span class="mono sub">${items.length}</span></div>
        <div class="col-body">${items.map(card).join('') || '<div class="empty sub" style="padding:16px">Kosong</div>'}</div></section>`; }).join('')}</div>`;
  $$('[data-who]').forEach((b) => (b.onclick = () => { BOARD.who = b.dataset.who; viewKanban(); }));
  $('#bPrio').onchange = (e) => { BOARD.prio = e.target.value; viewKanban(); };
  const byId = Object.fromEntries(list.map((t) => [t.id, t]));
  $$('.card').forEach((c) => {
    c.addEventListener('click', (e) => { if (!e.target.closest('[data-move]')) location.hash = `#/tiket/${c.dataset.id}`; });
    c.addEventListener('keydown', (e) => { if (e.key === 'Enter') location.hash = `#/tiket/${c.dataset.id}`; });
    c.addEventListener('dragstart', (e) => { e.dataTransfer.setData('text/plain', c.dataset.id); c.classList.add('dragging'); });
    c.addEventListener('dragend', () => c.classList.remove('dragging'));
  });
  $$('.col').forEach((col) => {
    col.addEventListener('dragover', (e) => { e.preventDefault(); col.classList.add('drop'); });
    col.addEventListener('dragleave', () => col.classList.remove('drop'));
    col.addEventListener('drop', (e) => { e.preventDefault(); col.classList.remove('drop'); moveCard(byId[e.dataTransfer.getData('text/plain')], col.dataset.col); });
  });
  $$('[data-move]').forEach((b) => (b.onclick = async () => {
    const t = byId[b.dataset.move];
    const v = await dialog({ title: `Pindahkan ${t.code}`, ok: 'Pindahkan', fields: [{ name: 'status', label: 'Status baru', type: 'select', value: t.status, options: KB_COLS.map(([s, l]) => [s, l.replace(' (7 hari)', '')]) }] });
    if (v && v.status !== t.status) moveCard(t, v.status);
  }));
}

const moveCard = run(async (t, status) => {
  if (!t || t.status === status) return;
  let note = null;
  if (status === 'resolved') {
    const v = await dialog({ title: `Tandai ${t.code} selesai`, text: 'Catatan ini dikirim ke pelapor bersama permintaan konfirmasi.', ok: 'Tandai selesai',
      fields: [{ name: 'note', label: 'Catatan penyelesaian', type: 'textarea', placeholder: 'Apa yang sudah dilakukan?' }] });
    if (!v) return;
    note = v.note;
  }
  if (status === 'closed') {
    const v = await dialog({ title: `Tutup ${t.code}?`, text: 'Tiket ditutup tanpa menunggu konfirmasi pelapor.', ok: 'Tutup tiket', fields: [{ name: 'note', label: 'Alasan (opsional, dikirim ke pelapor)', type: 'textarea' }] });
    if (!v) return;
    note = v.note || null;
  }
  await rpc('update_ticket', { p_ticket_id: t.id, p_status: status, p_note: note });
  toast(`${t.code} → ${STATUS[status]}`);
  viewKanban();
});

// ------------------------------------------------------------------ eskalasi
async function viewEscalations() {
  const rows = await rpc('list_escalations');
  $('#view').innerHTML = `
    <div class="page-head"><h1>Eskalasi</h1><span class="sub">Dibuat otomatis saat tiket terlalu lama belum direspon; selesai sendiri saat petugas membalas pelapor.</span></div>
    ${rows.length ? rows.map((e) => `<div class="esc-card"><div class="lv ${e.level === 2 ? 'l2' : ''}">L${e.level}</div>
      <div><span class="code">${e.code}</span> ${pillP(e.priority)} ${pillS(e.status)}<div style="font-weight:600">${esc(e.subject)}</div></div>
      <div class="acts">${e.acknowledged_at ? `<span class="pill s-resolved">Ditanggapi ${dt(e.acknowledged_at)}</span>` : `<button class="btn" data-ack="${e.id}">Tandai ditanggapi</button>`}<a class="btn pri" href="#/tiket/${e.ticket_id}" style="text-decoration:none">Buka tiket</a></div>
      <div class="sub">${esc(e.reason)} · ke ${esc(e.escalated_to_name || '-')} · ${dt(e.created_at)} · ${esc(e.department_name || '')} · petugas ${esc(e.assignee_name || '—')}</div></div>`).join('')
      : '<div class="panel empty">Tidak ada eskalasi terbuka.</div>'}`;
  $$('[data-ack]').forEach((b) => (b.onclick = run(async () => { await rpc('ack_escalation', { p_escalation_id: Number(b.dataset.ack) }); toast('Ditandai ditanggapi.'); viewEscalations(); })));
}

// ------------------------------------------------------------------ pengguna
const USERS = { q: '', role: '' };
async function viewUsers() {
  const users = await rpc('admin_list_users', { p_q: USERS.q || null, p_role: USERS.role || null });
  const admin = isAdmin();
  $('#view').innerHTML = `
    <div class="page-head"><h1>Pengguna</h1>${admin ? '<button class="btn pri" id="addUser">+ Tambah staf / pengguna</button>' : ''}</div>
    <p class="sub" style="margin:0">Siapa pun bisa login dengan Google/Microsoft dan otomatis menjadi pelapor. Untuk staf, tambahkan email Google/Outlook-nya di sini dengan peran yang sesuai. Akun langsung terhubung saat ia login pertama kali (titik hijau).</p>
    <div class="row">
      <select class="inp" id="uRole" style="width:auto" aria-label="Peran"><option value="">Semua peran</option>${Object.entries(ROLE).map(([k, v]) => `<option value="${k}" ${USERS.role === k ? 'selected' : ''}>${v}</option>`).join('')}</select>
      <input class="inp" id="uQ" placeholder="Cari nama, email, nomor" value="${esc(USERS.q)}" style="flex:1 1 220px;width:auto">
    </div>
    <div class="tbl"><table><thead><tr><th>Nama</th><th>Peran</th><th>Departemen</th><th class="num">Tiket</th><th>Status</th><th></th></tr></thead><tbody>
      ${users.map((u) => `<tr><td><span class="dot ${u.linked ? 'on' : ''}" title="${u.linked ? 'Sudah pernah login' : 'Belum pernah login'}"></span>${esc(u.name)}<div class="sub">${esc(u.email || '-')}${u.phone ? ' · ' + esc(u.phone) : ''}</div></td>
        <td>${ROLE[u.role]}</td><td>${esc(u.department_name || '-')}</td><td class="num">${u.tickets}</td>
        <td>${!u.is_active ? '<span class="pill p-critical">Nonaktif</span>' : u.is_blocked ? '<span class="pill p-critical">Diblokir</span>' : u.role !== 'requester' ? (u.is_available ? '<span class="pill s-resolved">Tersedia</span>' : '<span class="pill p-low">Cuti</span>') : '<span class="pill s-assigned">Aktif</span>'}</td>
        <td class="num"><div class="row" style="justify-content:flex-end">
          ${u.role !== 'requester' ? `<button class="btn sm" data-avail="${u.id}">${u.is_available ? 'Set cuti' : 'Set tersedia'}</button>` : `<button class="btn sm ${u.is_blocked ? '' : 'danger'}" data-block="${u.id}">${u.is_blocked ? 'Buka blokir' : 'Blokir'}</button>`}
          ${admin ? `<button class="btn sm" data-edit="${u.id}">Ubah</button>` : ''}</div></td></tr>`).join('') || '<tr><td colspan="6" class="empty">Tidak ada pengguna.</td></tr>'}
    </tbody></table></div>`;
  const byId = Object.fromEntries(users.map((u) => [u.id, u]));
  $('#uRole').onchange = (e) => { USERS.role = e.target.value; viewUsers(); };
  $('#uQ').oninput = debounce(async (e) => { USERS.q = e.target.value; await viewUsers(); const q = $('#uQ'); q.focus(); q.setSelectionRange(q.value.length, q.value.length); }, 400);
  const save = (u, patch) => rpc('admin_save_user', {
    p_id: u.id, p_email: u.email, p_name: u.name, p_phone: u.phone, p_role: u.role, p_department_id: u.department_id,
    p_is_active: u.is_active, p_is_available: u.is_available, p_is_blocked: u.is_blocked, p_max_open_tickets: u.max_open_tickets, ...patch });
  $$('[data-avail]').forEach((b) => (b.onclick = run(async () => { const u = byId[b.dataset.avail]; await save(u, { p_is_available: !u.is_available }); toast('Ketersediaan diperbarui.'); viewUsers(); })));
  $$('[data-block]').forEach((b) => (b.onclick = run(async () => { const u = byId[b.dataset.block]; await save(u, { p_is_blocked: !u.is_blocked }); toast(u.is_blocked ? 'Blokir dibuka.' : 'Pengguna diblokir: tidak bisa membuat tiket atau mengirim email.'); viewUsers(); })));
  const edit = run(async (u) => {
    const v = await dialog({ title: u ? `Ubah ${u.name}` : 'Tambah pengguna', ok: 'Simpan', fields: [
      { name: 'name', label: 'Nama', required: true, value: u?.name },
      { name: 'email', label: 'Email Google / Outlook (dipakai untuk login & notifikasi)', type: 'email', value: u?.email, required: true },
      { name: 'phone', label: 'No. HP (opsional)', value: u?.phone },
      { name: 'role', label: 'Peran', type: 'select', value: u?.role || 'agent', options: Object.entries(ROLE) },
      { name: 'department_id', label: 'Departemen', type: 'select', value: u?.department_id || '', options: [['', '—'], ...S.boot.departments.map((d) => [d.id, d.name])] },
      { name: 'max', label: 'Batas tiket aktif per petugas', type: 'number', min: 1, value: u?.max_open_tickets || 25 },
      { name: 'active', label: 'Akun aktif', type: 'checkbox', value: u ? u.is_active : true },
    ] });
    if (!v) return;
    await rpc('admin_save_user', { p_id: u?.id || null, p_email: v.email, p_name: v.name, p_phone: v.phone || null, p_role: v.role,
      p_department_id: v.department_id ? Number(v.department_id) : null, p_is_active: v.active, p_is_available: u ? u.is_available : true,
      p_is_blocked: u ? u.is_blocked : false, p_max_open_tickets: Number(v.max) || 25 });
    toast('Pengguna disimpan.'); await reloadBoot(); viewUsers();
  });
  if ($('#addUser')) $('#addUser').onclick = () => edit(null);
  $$('[data-edit]').forEach((b) => (b.onclick = () => edit(byId[b.dataset.edit])));
}

// ------------------------------------------------------------------ pengaturan
async function viewSettings() {
  await reloadBoot();
  const B = S.boot, st = B.settings, admin = isAdmin(), lead = isLead();
  const [kb, anns] = await Promise.all([rpc('list_kb'), Promise.resolve(B.announcements)]);
  const wd = Number(st.work_end) - Number(st.work_start);
  const leadOpts = (sel) => `<option value="">— Belum diatur (eskalasi ke admin) —</option>${B.staff.filter((s) => s.role !== 'agent').map((s) => `<option value="${s.id}" ${sel === s.id ? 'selected' : ''}>${esc(s.name)} · ${ROLE[s.role]}</option>`).join('')}`;
  const days = String(st.work_days).split(',');
  $('#view').innerHTML = `
    <div class="page-head"><h1>Pengaturan</h1></div>
    ${admin ? `<div class="panel"><h2>Aplikasi</h2>
      <form class="form" id="appForm">
        <label class="f">Nama aplikasi<input class="inp" name="app_name" value="${esc(st.app_name)}" required></label>
        <label class="f">Alamat web (untuk tautan di email)<input class="inp" name="app_url" value="${esc(st.app_url)}" placeholder="https://helpdesk.perusahaan.co.id"></label>
        <label class="f">Email helpdesk<input class="inp" name="helpdesk_email" type="email" value="${esc(st.helpdesk_email)}"></label>
        <label class="f">Jam mulai kerja<input class="inp" name="work_start" type="number" min="0" max="23" value="${esc(st.work_start)}"></label>
        <label class="f">Jam selesai kerja<input class="inp" name="work_end" type="number" min="1" max="24" value="${esc(st.work_end)}"></label>
        <label class="f">Tutup otomatis tiket selesai (jam)<input class="inp" name="auto_close_hours" type="number" min="1" value="${esc(st.auto_close_hours)}"></label>
        <fieldset class="f" style="border:0;padding:0;margin:0"><legend style="font-size:12.5px;font-weight:600;color:var(--muted)">Hari kerja</legend><div class="row">${HARI.map((h, i) => `<label class="row sub" style="gap:3px"><input type="checkbox" name="wd" value="${i}" ${days.includes(String(i)) ? 'checked' : ''}>${h}</label>`).join('')}</div></fieldset>
        <div><button class="btn pri">Simpan</button></div>
      </form></div>` : ''}
    <div class="panel"><h2>SLA & batas eskalasi <span class="sub">dalam jam · 1 hari kerja = ${wd} jam</span></h2>
      <div class="tbl"><table><thead><tr><th>Prioritas</th><th class="num">Respon pertama</th><th class="num">Penyelesaian</th><th class="num">Eskalasi L1 (supervisor)</th><th class="num">Eskalasi L2 (manager)</th><th>Hitungan</th><th></th></tr></thead><tbody>
      ${B.sla.map((s) => `<tr data-sla="${s.priority}"><td>${pillP(s.priority)}</td>${['response_hours', 'resolution_hours', 'escalate_l1_hours', 'escalate_l2_hours'].map((k) => `<td class="num"><input class="inp mono" style="width:80px;text-align:right" type="number" min="0.5" step="0.5" data-k="${k}" value="${Number(s[k])}" ${admin ? '' : 'disabled'} aria-label="${k}"><div class="sub">${s.use_business_hours ? `≈ ${+(s[k] / wd).toFixed(1)} hari kerja` : '24/7'}</div></td>`).join('')}
        <td><label class="row sub"><input type="checkbox" data-k="use_business_hours" ${s.use_business_hours ? 'checked' : ''} ${admin ? '' : 'disabled'}> Jam kerja</label></td><td>${admin ? `<button class="btn sm" data-savesla="${s.priority}">Simpan</button>` : ''}</td></tr>`).join('')}
      </tbody></table></div>
      <p class="sub" style="margin:0">Batas eskalasi dihitung sejak tiket dibuat atau pelapor terakhir membalas, dan berhenti saat petugas membalas. Prioritas tanpa "Jam kerja" dihitung 24 jam.</p>
    </div>
    <div class="grid2">
      <div class="panel"><h2>Departemen & atasan <span class="sub">penerima eskalasi</span></h2>
        <div class="tbl"><table><thead><tr><th>Departemen</th><th>Supervisor (L1)</th><th>Manager (L2)</th></tr></thead><tbody>
        ${B.departments.map((d) => `<tr data-dept="${d.id}"><td>${esc(d.name)}</td><td><select class="inp" data-k="sup" ${admin ? '' : 'disabled'}>${leadOpts(d.supervisor_id)}</select></td><td><select class="inp" data-k="mgr" ${admin ? '' : 'disabled'}>${leadOpts(d.manager_id)}</select></td></tr>`).join('')}
        </tbody></table></div>
        ${admin ? '<div><button class="btn" id="addDept">+ Departemen</button></div>' : ''}
      </div>
      <div class="panel"><h2>Kategori <span class="sub">menentukan departemen & prioritas awal</span></h2>
        <div class="tbl"><table><thead><tr><th>Kategori</th><th>Departemen</th><th>Prioritas awal</th><th></th></tr></thead><tbody>
        ${B.categories.map((c) => `<tr><td>${esc(c.name)}${String(c.id) === String(st.email_category_id) ? ' <span class="pill s-assigned" title="Email baru masuk ke kategori ini">email</span>' : ''}</td><td>${esc(c.department_name)}</td><td>${pillP(c.default_priority)}</td>
          <td class="num">${admin ? `<div class="row" style="justify-content:flex-end"><button class="btn sm" data-cat="${c.id}">Ubah</button></div>` : c.is_active ? '' : 'disembunyikan'}</td></tr>`).join('')}
        </tbody></table></div>
        ${admin ? '<div><button class="btn" id="addCat">+ Kategori</button></div>' : ''}
      </div>
      <div class="panel"><h2>Pengumuman <span class="sub">tampil di halaman pelapor</span></h2>
        ${anns.map((a) => `<div class="row spread"><div><b>${esc(a.title)}</b> — ${esc(a.body)}<div class="sub">${a.ends_at ? 'sampai ' + dt(a.ends_at) : 'tanpa batas'}</div></div>${lead ? `<button class="btn sm" data-delann="${a.id}">Hapus</button>` : ''}</div>`).join('') || '<div class="sub">Tidak ada pengumuman aktif.</div>'}
        ${lead ? '<div><button class="btn" id="addAnn">+ Pengumuman</button></div>' : ''}
      </div>
      <div class="panel"><h2>Template balasan</h2>
        ${B.canned.map((c) => `<div class="row spread"><div><b>${esc(c.title)}</b><div class="sub">${esc(c.body)}</div></div>${lead ? `<button class="btn sm" data-delcan="${c.id}">Hapus</button>` : ''}</div>`).join('')}
        <div><button class="btn" id="addCan">+ Template</button></div>
      </div>
      <div class="panel"><h2>Panduan / FAQ <span class="sub">disarankan otomatis saat pelapor menulis masalah</span></h2>
        ${kb.map((a) => `<div class="row spread"><div><b>${esc(a.title)}</b>${a.is_published ? '' : ' <span class="pill p-low">draf</span>'}<div class="sub">kata kunci: ${esc(a.keywords)} · dibaca ${a.views}× · menyelesaikan ${a.helpful} masalah</div></div>${lead ? `<div class="row"><button class="btn sm" data-editkb="${a.id}">Ubah</button><button class="btn sm danger" data-delkb="${a.id}">Hapus</button></div>` : ''}</div>`).join('')}
        ${lead ? '<div><button class="btn" id="addKb">+ Panduan</button></div>' : ''}
      </div>
      <div class="panel"><h2>Hari libur <span class="sub">tidak dihitung dalam SLA</span></h2>
        ${B.holidays.map((x) => `<div class="row spread"><span><span class="mono">${x.holiday_date}</span> · ${esc(x.name)}</span>${admin ? `<button class="btn sm" data-delhol="${x.holiday_date}">Hapus</button>` : ''}</div>`).join('') || '<div class="sub">Belum ada.</div>'}
        ${admin ? '<div><button class="btn" id="addHol">+ Hari libur</button></div>' : ''}
      </div>
      ${admin ? `<div class="panel"><h2>Pemeriksaan otomatis</h2><p class="sub" style="margin:0">Eskalasi, peringatan SLA, tutup otomatis dan ringkasan pagi berjalan sendiri setiap 5 menit. Tombol ini menjalankannya sekarang.</p><div><button class="btn" id="runJobs">Jalankan sekarang</button></div></div>` : ''}
    </div>`;
  const re = () => viewSettings();
  if ($('#appForm')) $('#appForm').onsubmit = run(async (e) => {
    e.preventDefault();
    const f = e.target.elements, wdays = $$('input[name="wd"]:checked').map((x) => x.value).join(',');
    if (!wdays) throw new Error('Pilih minimal satu hari kerja.');
    await rpc('admin_save_settings', { p_values: { app_name: f.app_name.value, app_url: f.app_url.value.trim(), helpdesk_email: f.helpdesk_email.value.trim().toLowerCase(),
      work_start: f.work_start.value, work_end: f.work_end.value, auto_close_hours: f.auto_close_hours.value, work_days: wdays } });
    toast('Pengaturan disimpan.'); await reloadBoot(); shell(); route();
  });
  $$('[data-savesla]').forEach((b) => (b.onclick = run(async () => {
    const tr = b.closest('tr'), v = (k) => tr.querySelector(`[data-k="${k}"]`);
    await rpc('admin_save_sla', { p_priority: b.dataset.savesla, p_response_hours: Number(v('response_hours').value), p_resolution_hours: Number(v('resolution_hours').value),
      p_escalate_l1_hours: Number(v('escalate_l1_hours').value), p_escalate_l2_hours: Number(v('escalate_l2_hours').value), p_use_business_hours: v('use_business_hours').checked });
    toast('SLA disimpan. Berlaku untuk tiket baru; batas eskalasi langsung berlaku.'); re();
  })));
  $$('[data-dept] select').forEach((s) => (s.onchange = run(async () => {
    const tr = s.closest('tr'), d = B.departments.find((x) => String(x.id) === tr.dataset.dept);
    await rpc('admin_save_department', { p_id: d.id, p_name: d.name, p_supervisor_id: tr.querySelector('[data-k="sup"]').value || null, p_manager_id: tr.querySelector('[data-k="mgr"]').value || null });
    toast('Atasan departemen disimpan.');
  })));
  if ($('#addDept')) $('#addDept').onclick = run(async () => {
    const v = await dialog({ title: 'Departemen baru', fields: [{ name: 'name', label: 'Nama departemen', required: true }] });
    if (v) { await rpc('admin_save_department', { p_id: null, p_name: v.name }); toast('Departemen ditambahkan.'); re(); }
  });
  const catDialog = run(async (c) => {
    const v = await dialog({ title: c ? `Ubah kategori ${c.name}` : 'Kategori baru', fields: [
      { name: 'name', label: 'Nama', required: true, value: c?.name },
      { name: 'dept', label: 'Departemen', type: 'select', value: c?.department_id, options: B.departments.map((d) => [d.id, d.name]) },
      { name: 'prio', label: 'Prioritas awal', type: 'select', value: c?.default_priority || 'medium', options: Object.entries(PRIO) },
      { name: 'active', label: 'Tampil di formulir pelapor', type: 'checkbox', value: c ? c.is_active : true },
      { name: 'email', label: 'Jadikan kategori untuk email masuk', type: 'checkbox', value: c && String(c.id) === String(st.email_category_id) },
    ] });
    if (!v) return;
    const saved = await rpc('admin_save_category', { p_id: c?.id || null, p_name: v.name, p_department_id: Number(v.dept), p_default_priority: v.prio, p_sort_order: c?.sort_order ?? 99, p_is_active: v.active });
    if (v.email) await rpc('admin_save_settings', { p_values: { email_category_id: String(saved.id) } });
    toast('Kategori disimpan.'); re();
  });
  if ($('#addCat')) $('#addCat').onclick = () => catDialog(null);
  $$('[data-cat]').forEach((b) => (b.onclick = () => catDialog(B.categories.find((c) => String(c.id) === b.dataset.cat))));
  if ($('#addAnn')) $('#addAnn').onclick = run(async () => {
    const v = await dialog({ title: 'Pengumuman baru', fields: [{ name: 'title', label: 'Judul', required: true, placeholder: 'Gangguan email' },
      { name: 'body', label: 'Isi', type: 'textarea', required: true, rows: 3 }, { name: 'days', label: 'Tampil selama (hari, 0 = tanpa batas)', type: 'number', min: 0, value: 1 },
      { name: 'cast', label: 'Kirim juga lewat email ke semua pengguna', type: 'checkbox' }] });
    if (!v) return;
    const r = await rpc('save_announcement', { p_title: v.title, p_body: v.body, p_days: Number(v.days), p_broadcast: v.cast });
    toast(r.broadcast_to ? `Diterbitkan dan dikirim ke ${r.broadcast_to} pengguna.` : 'Pengumuman diterbitkan.'); re();
  });
  $$('[data-delann]').forEach((b) => (b.onclick = run(async () => { await rpc('delete_announcement', { p_id: Number(b.dataset.delann) }); re(); })));
  $('#addCan').onclick = run(async () => {
    const v = await dialog({ title: 'Template balasan', fields: [{ name: 'title', label: 'Judul', required: true }, { name: 'body', label: 'Isi balasan', type: 'textarea', required: true }] });
    if (v) { await rpc('save_canned', { p_id: null, p_title: v.title, p_body: v.body }); toast('Template disimpan.'); re(); }
  });
  $$('[data-delcan]').forEach((b) => (b.onclick = run(async () => { await rpc('delete_canned', { p_id: Number(b.dataset.delcan) }); re(); })));
  const kbDialog = run(async (a) => {
    const v = await dialog({ title: a ? 'Ubah panduan' : 'Panduan baru', fields: [{ name: 'title', label: 'Judul', required: true, value: a?.title, placeholder: 'VPN tidak bisa terhubung' },
      { name: 'body', label: 'Langkah penyelesaian', type: 'textarea', rows: 6, required: true, value: a?.body },
      { name: 'kw', label: 'Kata kunci (pisahkan dengan koma)', required: true, value: a?.keywords, placeholder: 'vpn, remote, connect' },
      { name: 'pub', label: 'Terbitkan', type: 'checkbox', value: a ? a.is_published : true }] });
    if (v) { await rpc('save_kb', { p_id: a?.id || null, p_title: v.title, p_body: v.body, p_keywords: v.kw, p_is_published: v.pub }); toast('Panduan disimpan.'); re(); }
  });
  if ($('#addKb')) $('#addKb').onclick = () => kbDialog(null);
  $$('[data-editkb]').forEach((b) => (b.onclick = () => kbDialog(kb.find((a) => String(a.id) === b.dataset.editkb))));
  $$('[data-delkb]').forEach((b) => (b.onclick = run(async () => {
    if (!(await dialog({ title: 'Hapus panduan?', ok: 'Hapus', danger: true }))) return;
    await rpc('delete_kb', { p_id: Number(b.dataset.delkb) }); re();
  })));
  if ($('#addHol')) $('#addHol').onclick = run(async () => {
    const v = await dialog({ title: 'Hari libur', fields: [{ name: 'date', label: 'Tanggal', type: 'date', required: true }, { name: 'name', label: 'Keterangan', required: true }] });
    if (v) { await rpc('admin_save_holiday', { p_date: v.date, p_name: v.name }); toast('Hari libur ditambahkan.'); re(); }
  });
  $$('[data-delhol]').forEach((b) => (b.onclick = run(async () => { await rpc('admin_delete_holiday', { p_date: b.dataset.delhol }); re(); })));
  if ($('#runJobs')) $('#runJobs').onclick = run(async () => {
    const r = await rpc('admin_run_jobs');
    toast(`Selesai: ${r.escalations} eskalasi, ${r.sla_warnings} peringatan SLA, ${r.auto_closed} ditutup otomatis.`);
  });
}

// ------------------------------------------------------------------ FAQ, lapor (staf), profil
async function viewFaq() {
  const kb = await rpc('list_kb');
  $('#view').innerHTML = `<div class="page-head"><h1>Panduan</h1><input class="inp" id="faqQ" placeholder="Cari panduan…" style="max-width:360px"></div>
    <div class="stack" id="faqList">${kb.filter((a) => a.is_published).map((a) => `<details class="kb" data-text="${esc((a.title + ' ' + a.body + ' ' + a.keywords).toLowerCase())}"><summary>${esc(a.title)}</summary><p>${esc(a.body)}</p></details>`).join('') || '<div class="panel empty">Belum ada panduan.</div>'}</div>
    ${!isStaff() ? '<div class="panel"><b>Masalah belum teratasi?</b><div><a class="btn pri" href="#/" style="text-decoration:none">Buat tiket</a></div></div>' : ''}`;
  $('#faqQ').oninput = (e) => { const q = e.target.value.toLowerCase(); $$('#faqList details').forEach((d) => (d.hidden = !d.dataset.text.includes(q))); };
  $$('#faqList details').forEach((d) => d.addEventListener('toggle', () => { if (d.open && !d.dataset.seen) { d.dataset.seen = 1; } }));
}

async function viewStaffReport() {
  if (!isStaff()) { location.hash = '#/'; return; }
  const cats = S.boot.categories.filter((c) => c.is_active);
  $('#view').innerHTML = `<div class="page-head"><h1>Buat tiket</h1></div>
    <form class="panel" id="srForm" style="max-width:820px">
      <p class="sub" style="margin:0">Untuk laporan lewat telepon atau datang langsung. Kosongkan data pelapor untuk melapor atas nama Anda sendiri. Bila email diisi, pelapor menerima semua pembaruan lewat email.</p>
      <div class="form">
        <label class="f">Nama pelapor<input class="inp" id="srName" placeholder="Kosongkan = Anda sendiri"></label>
        <label class="f">Email pelapor<input class="inp" id="srEmail" type="email"></label>
        <label class="f">No. HP pelapor<input class="inp" id="srPhone"></label>
        <label class="f">Saluran<select class="inp" id="srCh"><option value="phone">Telepon</option><option value="walkin">Datang langsung</option><option value="email">Email</option><option value="web">Web</option></select></label>
        <label class="f">Kategori<select class="inp" id="srCat" required>${cats.map((c) => `<option value="${c.id}">${esc(c.name)} · ${esc(c.department_name)}</option>`).join('')}</select></label>
        <label class="f">Prioritas<select class="inp" id="srPrio"><option value="">Sesuai kategori</option>${Object.entries(PRIO).map(([k, v]) => `<option value="${k}">${v}</option>`).join('')}</select></label>
      </div>
      <label class="f">Deskripsi masalah<textarea class="inp" id="srDesc" rows="5" required></textarea></label>
      <label class="f">Lampiran<input class="inp" id="srFiles" type="file" multiple></label>
      <div><button class="btn pri">Buat tiket</button></div>
    </form>`;
  $('#srForm').onsubmit = run(async (e) => {
    e.preventDefault();
    const name = $('#srName').value.trim();
    if (!name && ($('#srEmail').value || $('#srPhone').value)) throw new Error('Isi nama pelapor.');
    const files = await uploadFiles($('#srFiles').files);
    const t = await rpc('create_ticket', { p_category_id: Number($('#srCat').value), p_description: $('#srDesc').value, p_priority: $('#srPrio').value || null,
      p_attachments: files, p_requester_email: name ? $('#srEmail').value || null : null, p_requester_name: name || null,
      p_requester_phone: name ? $('#srPhone').value || null : null, p_channel: $('#srCh').value });
    toast(`Tiket ${t.code} dibuat.`); location.hash = `#/tiket/${t.id}`;
  });
}

async function viewProfile() {
  const me = S.me;
  $('#view').innerHTML = `<div class="page-head"><h1>Profil saya</h1></div>
    <form class="panel" id="pfForm" style="max-width:560px">
      <dl class="facts"><dt>Email</dt><dd>${esc(me.email || '-')}</dd><dt>Peran</dt><dd>${ROLE[me.role]}</dd><dt>Departemen</dt><dd>${esc(me.department_name || '-')}</dd></dl>
      <label class="f">Nama<input class="inp" id="pfName" value="${esc(me.name)}" required></label>
      <label class="f">No. HP<input class="inp" id="pfPhone" value="${esc(me.phone || '')}"></label>
      <div><button class="btn pri">Simpan</button></div>
    </form>`;
  $('#pfForm').onsubmit = run(async (e) => {
    e.preventDefault();
    await rpc('update_my_profile', { p_name: $('#pfName').value, p_phone: $('#pfPhone').value || null });
    await reloadBoot(); shell(); toast('Profil disimpan.'); route();
  });
}

boot();
