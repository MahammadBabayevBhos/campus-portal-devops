(() => {
  const $ = (id) => document.getElementById(id);
  const live = new URLSearchParams(location.search).has('live');
  const VERSION_COLORS = [[/^1\.0\./, '#4338CA'], [/^1\.1\./, '#0891B2'], [/^1\.2\./, '#C026D3']];
  const COLOR = { failed: '#DC2626', maintenance: '#D97706', timeout: '#94A3B8' };
  let state = 'unknown';
  let features = '';

  const versionColor = (v) => (VERSION_COLORS.find(([re]) => re.test(v || '')) || [null, '#94A3B8'])[1];
  const short = (name) => (name || '?').replace(/^(\w+)-[a-z0-9]+-([a-z0-9]{5})$/, '$1-…$2');
  const esc = (s) => String(s).replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));

  async function getJSON(url, opts = {}) {
    const resp = await fetch(url, { cache: 'no-store', signal: AbortSignal.timeout(opts.timeout || 4000), ...opts });
    let body = null;
    try { body = await resp.json(); } catch (_) { /* non-JSON error page */ }
    return { status: resp.status, body, servedBy: resp.headers.get('X-Served-By') };
  }

  function setBanner(kind, text) {
    $('banner').className = 'banner banner-' + kind;
    $('banner-text').textContent = text;
  }

  function setState(next) {
    if (next === state) return;
    state = next;
    const maintenance = next === 'maintenance';
    $('maintenance-card').hidden = !maintenance;
    $('announcements').hidden = maintenance;
    $('announce-form').hidden = maintenance;
    $('announcements').classList.toggle('greyed', next === 'degraded');
    $('announce-form').querySelector('button').disabled = next !== 'ok';
    if (next === 'ok') setBanner('ok', 'All services operational');
    if (next === 'degraded') setBanner('warn', 'Data service is reconnecting. Your data is safe.');
    if (next === 'maintenance') setBanner('warn', 'Scheduled maintenance on the back-end server');
    if (next === 'error') setBanner('bad', 'The portal is having problems. IT has been notified.');
    if (next === 'ok') { loadAnnouncements(); countVisit(); loadExams(); }
  }

  async function refreshStatus() {
    try {
      const [api, web] = await Promise.all([getJSON('/api/info'), getJSON('/frontend-info')]);
      // new back-end features show up without a page reload (e.g. during a rolling update)
      const f = ((api.status === 200 && api.body.features) || []).join(',');
      if (f !== features) { features = f; loadExams(); }
      if (api.status === 200) setState(api.body.database === 'up' ? 'ok' : 'degraded');
      else if (api.status === 503 && api.body && api.body.status === 'maintenance') setState('maintenance');
      else setState('error');
      const w = web.body || {};
      $('version-pill').textContent = 'v' + (w.version || '?');
      $('version-pill').style.background = versionColor(w.version);
      const a = api.status === 200 ? api.body : null;
      $('served-by').textContent = 'Served by  ' + short(w.pod) + ' · ' + (w.node || '?') + '  →  ' +
        (a ? short(a.pod) + ' · ' + a.node + '  →  database ' + (a.database === 'up' ? '✓' : '✗')
           : 'back-end unavailable');
    } catch (_) {
      setState('error');
    }
  }

  async function loadAnnouncements() {
    const r = await getJSON('/api/announcements').catch(() => null);
    if (!r || r.status !== 200) return;
    $('announcements').innerHTML = r.body.items.length
      ? r.body.items.map((i) => `<li><span>${esc(i.title)}</span><span class="when">${new Date(i.created_at).toLocaleString([], { day: '2-digit', month: 'short', hour: '2-digit', minute: '2-digit' })}</span></li>`).join('')
      : '<li class="muted">No announcements yet.</li>';
  }

  let visitCounted = false;
  async function countVisit() {
    if (visitCounted) return;
    const r = await getJSON('/api/visits', { method: 'POST' }).catch(() => null);
    if (r && r.status === 200) { visitCounted = true; $('visits').textContent = r.body.visits.toLocaleString('en'); }
  }

  async function loadExams() {
    if (!features.split(',').includes('exams')) { $('exams-card').hidden = true; return; }
    const r = await getJSON('/api/exams').catch(() => null);
    if (!r || r.status !== 200) { $('exams-card').hidden = true; return; }
    $('exams').innerHTML = r.body.items.map((e) => `<li><span>${esc(e.date)} · ${esc(e.course)}</span><span class="when">${esc(e.room)}</span></li>`).join('');
    $('exams-card').hidden = false;
  }

  async function loadCourses() {
    const r = await getJSON('/courses.json').catch(() => null);
    if (!r || r.status !== 200) return;
    $('courses').innerHTML = r.body.map((c) => `<li><span>${esc(c.title)}</span><span class="when">${c.ects} ECTS</span></li>`).join('');
  }

  $('announce-form').addEventListener('submit', async (ev) => {
    ev.preventDefault();
    const title = $('announce-title').value.trim();
    if (!title) return;
    const r = await getJSON('/api/announcements', {
      method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ title }),
    }).catch(() => null);
    if (r && r.status === 201) { $('announce-title').value = ''; loadAnnouncements(); }
  });

  // ?live: two lanes of squares, one request every 500 ms per lane (zero-downtime proof)
  if (live) {
    $('live').hidden = false;
    const started = new Date().toLocaleTimeString();
    let total = 0, failed = 0;
    $('legend').innerHTML = '<i style="background:#4338CA"></i>v1.0 <i style="background:#0891B2"></i>v1.1 ' +
      '<i style="background:#DC2626"></i>failed <i style="background:#D97706"></i>maintenance';
    const push = (lane, color) => {
      const el = document.createElement('span');
      el.style.background = color;
      lane.appendChild(el);
      while (lane.children.length > 90) lane.removeChild(lane.firstChild);
    };
    const probe = async (lane, url) => {
      total++;
      try {
        const r = await getJSON(url, { timeout: 1000 });
        if (r.status === 200) push(lane, versionColor(r.body.version));
        else if (r.status === 503 && r.body && r.body.status === 'maintenance') push(lane, COLOR.maintenance);
        else { failed++; push(lane, COLOR.failed); }
      } catch (_) { failed++; push(lane, COLOR.timeout); }
      $('counters').textContent = `Requests ${total} · Failed ${failed} · since ${started}`;
    };
    setInterval(() => { probe($('lane-web'), '/frontend-info'); probe($('lane-api'), '/api/info'); }, 500);
  }

  loadCourses();
  refreshStatus();
  setInterval(refreshStatus, 5000);
})();
