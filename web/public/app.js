'use strict';

// ---------------------------------------------------------------------------------------------
// Session token: arrives in the URL fragment (never sent to the server in the URL, never logged),
// is kept in sessionStorage for this tab and sent as a header on every API call.
// ---------------------------------------------------------------------------------------------
const TOKEN_KEY = 'acs-tpe-session-token';
// Runs on load and on every fragment change, so pasting a new session link into an open tab
// (for example after the server restarts) replaces the old token.
function captureToken() {
  const m = location.hash.match(/token=([0-9a-f]+)/i);
  if (m) {
    try { sessionStorage.setItem(TOKEN_KEY, m[1]); } catch (_) { /* storage blocked */ }
    window.__token = m[1];
    history.replaceState(null, '', location.pathname + '#/runs');
    return true;
  }
  return false;
}
captureToken();
function token() {
  if (window.__token) return window.__token;
  try { return sessionStorage.getItem(TOKEN_KEY) || ''; } catch (_) { return ''; }
}

async function api(path, opts = {}) {
  const res = await fetch('/api' + path, {
    method: opts.method || 'GET',
    headers: { 'X-Session-Token': token(), ...(opts.body ? { 'Content-Type': 'application/json' } : {}) },
    body: opts.body ? JSON.stringify(opts.body) : undefined,
  });
  if (opts.raw) { if (!res.ok) throw new Error(`HTTP ${res.status}`); return res; }
  let data = null;
  try { data = await res.json(); } catch (_) { /* empty body */ }
  if (!res.ok) throw new Error((data && data.error) || `HTTP ${res.status}`);
  return data;
}

// ---------------------------------------------------------------------------------------------
// Tiny DOM helper. Text is always set with textContent, so data from files is never parsed as HTML.
// ---------------------------------------------------------------------------------------------
function el(tag, attrs, ...children) {
  const n = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs || {})) {
    if (v === null || v === undefined || v === false) continue;
    if (k === 'class') n.className = v;
    else if (k.startsWith('on')) n.addEventListener(k.slice(2), v);
    else if (k === 'value') n.value = v;
    else if (k === 'checked') n.checked = !!v;
    else n.setAttribute(k, v === true ? '' : v);
  }
  for (const c of children.flat(Infinity)) {
    if (c === null || c === undefined || c === false) continue;
    n.append(c instanceof Node ? c : document.createTextNode(String(c)));
  }
  return n;
}
const $app = () => document.getElementById('app');
function render(...nodes) { const a = $app(); a.replaceChildren(...nodes); }

let toastTimer;
function toast(msg, isError) {
  const t = document.getElementById('toast');
  t.textContent = msg;
  t.className = 'toast show' + (isError ? ' error' : '');
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => { t.className = 'toast'; }, isError ? 6000 : 3000);
}

const isTrue = v => v === true || v === 'True' || v === 'true';
const fmtDate = s => { if (!s) return ''; const d = new Date(s); return isNaN(d) ? s : d.toLocaleString(); };
const fmtSize = n => n < 1024 ? `${n} B` : n < 1048576 ? `${(n / 1024).toFixed(1)} KB` : `${(n / 1048576).toFixed(1)} MB`;

function statusBadge(status) {
  const cls = { Succeeded: 'ok', Running: 'info', Failed: 'bad', Interrupted: 'bad', Incomplete: 'warn', NeedsAttention: 'warn',
    Ready: 'info', Restored: 'ok', AlreadyRestored: 'ok', Conflict: 'bad', Unavailable: 'bad', Manual: 'warn', Blocked: 'warn' }[status] || '';
  return el('span', { class: `badge ${cls}` }, status === 'Running' ? [el('span', { class: 'spinner' }), ' Running'] : status);
}
function okBadge(ok, yes = 'OK', no = 'Check') {
  if (ok === null || ok === undefined) return el('span', { class: 'badge' }, 'n/a');
  return el('span', { class: `badge ${ok ? 'ok' : 'bad'}` }, ok ? yes : no);
}

// rowHref: optional function returning a link for the row. The first cell becomes a real link (reachable
// with Tab, opened with Enter), and clicking anywhere else on the row follows the same link.
// Readiness verdicts from Readiness-Report.json and License-Readiness-Summary.json.
function verdictBadge(v) {
  if (!v) return el('span', { class: 'badge' }, 'n/a');
  const cls = { 'Ready': 'ok', 'Manual validation required': 'warn', 'Action required': 'bad', 'Additional licenses required': 'bad', 'Not assessed': '' }[v] ?? '';
  return el('span', { class: `badge ${cls}` }, v);
}

// Phone System (MCOEV) seats from license readiness. Resource accounts don't need Phone System, so having
// none is only a problem when the configuration says new Phone System users are expected.
function phoneSystemBadge(lic) {
  if (!lic) return el('span', { class: 'badge' }, 'Not assessed');
  if (lic.SkuScan !== 'Complete') return el('span', { class: 'badge warn', title: lic.SkuScan }, 'Not verified');
  if (lic.PhoneSkuPurchasedSeats > 0) {
    const short = lic.IndicativeAdditionalPhoneSeats > 0;
    return el('span', { class: `badge ${short ? 'bad' : 'ok'}`, title: `${lic.PhoneSkuUnassignedSeats} of ${lic.PhoneSkuPurchasedSeats} seats free; ${lic.AdditionalPhoneUsers} new Phone System users planned` },
      short ? `${lic.IndicativeAdditionalPhoneSeats} more needed` : `${lic.PhoneSkuUnassignedSeats} available`);
  }
  return lic.AdditionalPhoneUsers > 0
    ? el('span', { class: 'badge bad' }, 'Missing')
    : el('span', { class: 'badge', title: 'No Phone System seats, and no new Phone System users planned' }, 'None');
}

function table(columns, rows, { rowHref, empty = 'No rows.' } = {}) {
  if (!rows || !rows.length) return el('div', { class: 'empty card' }, empty);
  return el('div', { class: 'table-wrap' },
    el('table', {},
      el('thead', {}, el('tr', {}, columns.map(c => el('th', {}, c.label)))),
      el('tbody', {}, rows.map(r => el('tr', {
        class: rowHref ? 'clickable' : null,
        onclick: rowHref ? ev => { if (!ev.target.closest('a, button')) location.hash = rowHref(r); } : null
      },
        columns.map((c, i) => {
          let v = c.render ? c.render(r) : r[c.key];
          if (rowHref && i === 0) v = el('a', { href: rowHref(r), class: 'row-link' }, v ?? '');
          return el('td', { class: c.cls ? (typeof c.cls === 'function' ? c.cls(r) : c.cls) : null }, v ?? '');
        }))))));
}

async function download(runId, name) {
  try {
    const res = await api(`/runs/${encodeURIComponent(runId)}/files/${encodeURIComponent(name)}`, { raw: true });
    const url = URL.createObjectURL(await res.blob());
    const a = el('a', { href: url, download: name });
    document.body.append(a); a.click(); a.remove();
    setTimeout(() => URL.revokeObjectURL(url), 2000);
  } catch (e) { toast(`Download failed: ${e.message}`, true); }
}

// Minimal Markdown for the toolkit's own Customer-Domain-Steps.md (headings, numbered lists, paragraphs).
function markdown(text) {
  const out = el('div', { class: 'md' });
  let list = null;
  for (const line of (text || '').split(/\r?\n/)) {
    let m;
    if ((m = line.match(/^(#{1,3})\s+(.*)/))) { list = null; out.append(el(`h${m[1].length}`, {}, m[2])); }
    else if ((m = line.match(/^\d+\.\s+(.*)/))) { if (!list || list.tagName !== 'OL') { list = el('ol'); out.append(list); } list.append(el('li', {}, m[1])); }
    else if ((m = line.match(/^[-*]\s+(.*)/))) { if (!list || list.tagName !== 'UL') { list = el('ul'); out.append(list); } list.append(el('li', {}, m[1])); }
    else if (line.trim()) { list = null; out.append(el('p', {}, line)); }
    else list = null;
  }
  return out;
}

// ---------------------------------------------------------------------------------------------
// Router
// ---------------------------------------------------------------------------------------------
let pollTimer = null;
function stopPolling() { if (pollTimer) { clearTimeout(pollTimer); pollTimer = null; } }

async function route() {
  stopPolling();
  if (!token()) {
    render(el('div', { class: 'card empty' },
      el('h2', {}, 'Session link required'),
      el('p', {}, 'Open the link printed in the terminal by web/Start-WebUI.ps1. It contains this session\'s access token.')));
    return;
  }
  const parts = (location.hash.replace(/^#\/?/, '') || 'runs').split('/').map(decodeURIComponent);
  document.querySelectorAll('[data-nav]').forEach(a => a.classList.toggle('active', a.dataset.nav === parts[0]));
  try {
    if (parts[0] === 'runs' && parts[1]) await viewRun(parts[1]);
    else if (parts[0] === 'configs' && parts[1]) await viewConfig(parts[1]);
    else if (parts[0] === 'configs') await viewConfigs();
    else if (parts[0] === 'migrations' && parts[1] === 'from-assessment' && parts[2]) await viewMigrations(parts[2]);
    else if (parts[0] === 'migrations' && parts[1]) await viewMigration(parts[1]);
    else if (parts[0] === 'migrations') await viewMigrations();
    else await viewRuns();
  } catch (e) {
    render(el('div', { class: 'callout bad' }, e.message));
  }
}
window.addEventListener('hashchange', () => { const fresh = captureToken(); window.scrollTo(0, 0); route(); if (fresh) loadEnv(); });
window.addEventListener('DOMContentLoaded', () => { route(); loadEnv(); });

async function loadEnv() {
  try {
    const info = await api('/info');
    const env = document.getElementById('env');
    env.replaceChildren(
      el('span', { class: 'badge', title: info.toolkitRoot }, `pwsh ${info.pwsh}`),
      ...info.modules.map(m => el('span', { class: `badge ${m.version ? 'ok' : 'warn'}`, title: m.version ? `${m.name} ${m.version}` : `${m.name} is not installed` }, m.name.replace('Microsoft.Graph.Authentication', 'Graph'))));
  } catch (_) { /* header chips are optional */ }
}

// ---------------------------------------------------------------------------------------------
// Assessments list
// ---------------------------------------------------------------------------------------------
async function viewRuns() {
  const [{ runs }, cfg] = await Promise.all([api('/runs'), api('/configs')]);
  const startBtn = el('button', { class: 'primary', onclick: () => startDialog(cfg.configs) }, 'New assessment');
  const demoBtn = el('button', {
    onclick: async () => {
      demoBtn.disabled = true;
      try { const { id } = await api('/demo', { method: 'POST' }); location.hash = `#/runs/${id}`; }
      catch (e) { toast(e.message, true); demoBtn.disabled = false; }
    }
  }, 'Generate demo run');

  render(
    el('div', { class: 'page-head' },
      el('div', {}, el('h1', {}, 'Assessments'),
        el('div', { class: 'sub' }, 'Each run is a read-only snapshot of ACS, Teams, Microsoft 365 and D365, saved under output/.')),
      el('div', { class: 'actions' }, demoBtn, startBtn)),
    table([
      { label: 'Run', render: r => el('span', { class: 'mono' }, r.id) },
      { label: 'Status', render: r => [statusBadge(r.status), r.demo ? [' ', el('span', { class: 'badge info' }, 'Demo')] : null] },
      { label: 'Started', render: r => fmtDate(r.started) },
      { label: 'Scenario', key: 'scenario' },
      { label: 'Config', key: 'config' },
      { label: 'Numbers', key: 'numbers' },
      { label: 'Readiness', render: r => r.verdict ? verdictBadge(r.verdict) : '' },
      { label: 'Blockers', render: r => r.blockers === null || r.blockers === undefined ? '' : el('span', { class: `badge ${r.blockers ? 'bad' : 'ok'}` }, r.blockers) },
    ], runs, {
      rowHref: r => `#/runs/${encodeURIComponent(r.id)}`,
      empty: 'No assessments yet. Create a configuration and start one, or generate a demo run to explore the dashboard.'
    }));
}

function startDialog(configs) {
  if (!configs.length) { toast('Create a configuration first.', true); location.hash = '#/configs'; return; }
  const problemsFor = (c, m) => m === 'Licensing' ? c.licensingProblems : c.problems;
  const sel = el('select', { id: 'cfg' });
  const mode = el('select', { id: 'mode' },
    el('option', { value: 'Plan' }, 'Plan — assessment, licensing and migration plan'),
    el('option', { value: 'Assess' }, 'Assess — assessment and licensing, no plan'),
    el('option', { value: 'Licensing' }, 'Licensing only — no ACS details needed'));
  const go = el('button', { class: 'primary', type: 'submit' }, 'Start');
  // Which configs can run depends on the mode: licensing-only runs do not need ACS details.
  function refresh() {
    const keep = sel.value;
    sel.replaceChildren(...configs.map(c => {
      const bad = problemsFor(c, mode.value).length;
      return el('option', { value: c.name, disabled: bad ? true : null }, `${c.name} — ${c.customer || c.tenantId || ''}${bad ? ' (incomplete for this mode)' : ''}`);
    }));
    const ok = configs.filter(c => !problemsFor(c, mode.value).length);
    sel.value = ok.find(c => c.name === keep) ? keep : (ok[0] ? ok[0].name : '');
    go.disabled = !ok.length;
  }
  mode.addEventListener('change', refresh);
  const dlg = el('dialog', {},
    el('form', { method: 'dialog', onsubmit: async ev => {
      ev.preventDefault(); go.disabled = true;
      try {
        const { id } = await api('/runs', { method: 'POST', body: { config: sel.value, mode: mode.value } });
        dlg.close(); dlg.remove(); location.hash = `#/runs/${id}`;
      } catch (e) { toast(e.message, true); go.disabled = false; }
    } },
      el('h2', {}, 'Start assessment'),
      el('div', { class: 'field' }, el('label', { for: 'mode' }, 'Mode'), mode),
      el('div', { class: 'field' }, el('label', { for: 'cfg' }, 'Configuration'), sel),
      el('p', { class: 'muted' }, 'Sign-in uses the method set in the configuration. With Interactive, a browser window opens for each service; with Device code, the code appears in the run log.'),
      el('div', { class: 'actions' }, el('button', { type: 'button', onclick: () => { dlg.close(); dlg.remove(); } }, 'Cancel'), go)));
  refresh();
  document.body.append(dlg); dlg.showModal();
}

// ---------------------------------------------------------------------------------------------
// Assessment detail
// ---------------------------------------------------------------------------------------------
let currentTab = 'report';

async function viewRun(id) {
  const d = await api(`/runs/${encodeURIComponent(id)}`);
  const status = d.run.Status;
  const s = d.summary || {};
  const plan = d.plan || {};
  const waves = plan.Waves || [];
  const ready = waves.filter(w => isTrue(w.Ready)).length;
  const failedDatasets = [...(d.teamsStatus || []), ...(d.d365Status || [])].filter(x => x.Succeeded === 'False' || x.Status === 'Failed');
  // Both status files must exist before collection can be called complete; a missing file is missing evidence.
  const missingEvidence = [
    !d.teamsStatus ? 'Teams-Readiness-Status.csv' : null,
    !d.d365Status ? 'D365-Topology-Status.csv' : null,
  ].filter(Boolean);
  // Plan mode records the gates in Migration-Plan.json. Assess mode has no plan, so derive them from the evidence.
  const gates = d.plan ? (plan.GlobalGates || {}) : {
    TeamsReadinessComplete: d.teamsStatus ? !(d.teamsStatus.some(x => x.Succeeded === 'False' || x.Status === 'Failed')) : null,
    D365TopologyStatus: !d.d365Status ? null
      : d.d365Status.some(x => x.Status === 'NotApplicable') ? 'NotApplicable'
        : d.d365Status.some(x => x.Succeeded === 'False' || x.Status === 'Failed') ? 'Incomplete' : 'Complete',
    DomainReadiness: d.domains ? d.domains.every(x => x.DomainStatus === 'VerifiedExactDomain') : null,
  };

  const head = el('div', { class: 'page-head' },
    el('div', {},
      el('div', { class: 'actions' }, el('a', { href: '#/runs' }, '← Assessments')),
      el('h1', { class: 'mono' }, id),
      el('div', { class: 'sub actions' }, statusBadge(status),
        d.report ? verdictBadge(d.report.OverallVerdict) : null,
        d.run.Demo ? el('span', { class: 'badge info' }, 'Demo data') : null,
        s.AssessmentScenario ? el('span', { class: 'badge' }, s.AssessmentScenario) : null,
        d.run.ConfigName ? el('span', { class: 'muted' }, `config: ${d.run.ConfigName}`) : null,
        s.GeneratedAtUtc ? el('span', { class: 'muted' }, `generated ${fmtDate(s.GeneratedAtUtc)}`) : null)),
    el('div', { class: 'actions' },
      d.summary && status === 'Succeeded' && !d.run.Demo ? el('a', { href: `#/migrations/from-assessment/${encodeURIComponent(id)}`, class: 'btn' }, 'Prepare migration') : null,
      el('button', { onclick: () => route() }, 'Refresh')));

  // Safety markers — the runbook says stop if either is missing or unexpected.
  const safetyIssues = [];
  if (d.summary && d.safety.readOnlyMarker !== true) safetyIssues.push('Assessment-Summary.json is missing ReadOnly = true.');
  if (d.plan && d.safety.executionAllowedMarker !== true) safetyIssues.push('Migration-Plan.json is missing ExecutionAllowed = false.');

  const nodes = [head];
  if (status === 'Failed' || status === 'Interrupted') {
    nodes.push(el('div', { class: 'callout bad' }, el('strong', {}, `Run ${status.toLowerCase()}. `), d.run.Error || 'See the log for details. Do not treat missing evidence as success.'));
  }
  if (safetyIssues.length) {
    nodes.push(el('div', { class: 'callout bad' }, el('strong', {}, 'Stop: safety marker problem.'), el('ul', {}, safetyIssues.map(t => el('li', {}, t)))));
  }

  const lic = d.licensing;
  const kpi = (label, value, cls) => el('div', { class: `kpi ${cls || ''}` }, el('div', { class: 'label' }, label), el('div', { class: 'value' }, value ?? '–'));
  if (d.report) {
    nodes.push(el('div', { class: 'card readiness' },
      el('div', { class: 'readiness-head' }, el('h2', {}, 'Readiness'), verdictBadge(d.report.OverallVerdict)),
      el('ul', { class: 'gates' }, (d.report.Sections || []).map(x =>
        el('li', {}, el('div', {}, el('strong', {}, x.Area), el('div', { class: 'muted' }, x.Detail)), verdictBadge(x.Status))))));
  }
  if (lic && !d.summary) {
    // Licensing-only run: show the licensing figures as the headline tiles.
    nodes.push(el('div', { class: 'kpis' },
      kpi('Phone System seats free', lic.PhoneSkuUnassignedSeats),
      kpi('Resource account seats free', lic.ResourceSkuUnassignedSeats),
      kpi('New resource accounts', lic.AdditionalResourceAccounts),
      kpi('Resource seats to acquire', lic.AdditionalResourceSeats, lic.AdditionalResourceSeats == null ? '' : lic.AdditionalResourceSeats ? 'bad' : 'ok'),
      kpi('Teams resource accounts', lic.TeamsResourceInstances),
      kpi('Missing resource license', lic.MatchedResourceInstancesMissingLicense, lic.MatchedResourceInstancesMissingLicense ? 'bad' : '')));
  }

  if (d.summary) {
    const total = (s.DirectOffer || 0) + (s.DirectRouting || 0) + (s.Unknown || 0);
    nodes.push(el('div', { class: 'kpis' },
      kpi('Numbers', total),
      kpi('ACS Direct Offer', s.DirectOffer),
      kpi('ACS Direct Routing', s.DirectRouting),
      kpi('Unknown source', s.Unknown, s.Unknown ? 'bad' : ''),
      kpi('Assessment blockers', s.Blockers, s.Blockers ? 'bad' : 'ok'),
      kpi('Plan rows ready', waves.length ? `${ready}/${waves.length}` : '–', waves.length && ready === waves.length ? 'ok' : ''),
      kpi('RA licenses free', d.license ? d.license.Available : '–', d.license && !d.license.SkuPresent ? 'bad' : ''),
      kpi('Phone System seats free', lic ? lic.PhoneSkuUnassignedSeats : '–', lic && lic.IndicativeAdditionalPhoneSeats > 0 ? 'bad' : '')));

    nodes.push(el('div', { class: 'grid two' },
      el('div', { class: 'card' }, el('h2', {}, 'Global gates'),
        el('ul', { class: 'gates' },
          el('li', {}, 'Read-only markers present', okBadge(!safetyIssues.length, 'Present', 'Problem')),
          el('li', {}, 'Teams readiness collected', okBadge(gates.TeamsReadinessComplete, 'Complete', 'Incomplete')),
          el('li', {}, 'D365 topology', el('span', { class: `badge ${gates.D365TopologyStatus === 'Complete' ? 'ok' : gates.D365TopologyStatus === 'NotApplicable' ? '' : 'bad'}` }, gates.D365TopologyStatus || 'n/a')),
          el('li', {}, 'Required SBC domains verified', okBadge(gates.DomainReadiness, 'Verified', 'Not verified')),
          el('li', {}, 'Teams Phone Resource Account SKU', d.license ? okBadge(d.license.SkuPresent, `${d.license.Available} available`, 'Missing') : okBadge(null)),
          el('li', {}, 'Teams Phone (Phone System) SKU', phoneSystemBadge(lic)),
          el('li', {}, 'License readiness', lic ? verdictBadge(lic.OverallVerdict) : el('span', { class: 'badge' }, 'Not assessed')))),
      el('div', { class: 'card' }, el('h2', {}, 'Before approval'),
        status === 'Running'
          ? el('div', { class: 'callout warn' }, el('strong', {}, 'Collection in progress. '), 'Results are not final until the run finishes.')
          : missingEvidence.length
            ? el('div', { class: 'callout bad' }, el('strong', {}, 'Collection evidence missing: '), `${missingEvidence.join(', ')}. The run did not finish collecting data; do not treat it as complete.`)
            : failedDatasets.length
              ? el('div', { class: 'callout warn' }, el('strong', {}, `${failedDatasets.length} dataset(s) failed to collect. `), 'Missing evidence is not success; fix access and rerun.')
              : el('div', { class: 'callout ok' }, 'All datasets collected.'),
        !d.plan && status !== 'Running' ? el('p', { class: 'muted' }, 'This run used Assess mode, so it has no migration plan. Run in Plan mode to build one.') : null,
        el('ul', {},
          el('li', {}, 'Resolve every blocker, rerun, and keep the original evidence. Never edit output files to manufacture readiness.'),
          el('li', {}, 'Send the customer actions tab to the domain/DNS owner.'),
          el('li', {}, 'Choose a small pilot and obtain migration-plan approval before creating the provisioning input.')))));
  }

  // Tabs
  const tabs = [
    { id: 'report', label: 'Readiness report', show: !!d.reportMarkdown },
    { id: 'plan', label: 'Migration plan', count: waves.length, show: !!d.plan },
    { id: 'numbers', label: 'Number reconciliation', count: (d.reconciliation || []).length, show: !!d.reconciliation },
    { id: 'domains', label: 'Domains & SBC', count: (d.domains || []).length, show: !!d.domains },
    { id: 'datasets', label: 'Data collection', count: failedDatasets.length ? `${failedDatasets.length} failed` : missingEvidence.length && d.summary ? 'missing' : null, show: !!(d.teamsStatus || d.d365Status || d.summary) },
    { id: 'actions', label: 'Customer actions', show: !!d.domainSteps },
    { id: 'licensing', label: 'Licensing', count: lic && lic.OverallVerdict !== 'Ready' ? (d.licenseFindings || []).filter(f => f.Status !== 'Ready').length : null, show: !!lic },
    { id: 'porting', label: 'Direct Offer prep', count: (d.porting || []).length, show: !!d.porting },
    { id: 'log', label: 'Log', show: true },
    { id: 'files', label: 'Files', count: d.files.length, show: true },
  ].filter(t => t.show);
  if (status === 'Running') currentTab = 'log';
  if (!tabs.find(t => t.id === currentTab)) currentTab = tabs[0].id;
  const body = el('div');
  const tabBar = el('div', { class: 'tabs', role: 'tablist' }, tabs.map(t => el('button', {
    role: 'tab', class: t.id === currentTab ? 'active' : null, 'aria-selected': t.id === currentTab ? 'true' : 'false',
    onclick: () => { currentTab = t.id; tabBar.querySelectorAll('button').forEach(b => b.classList.toggle('active', b.dataset.tab === t.id)); stopPolling(); showTab(); },
    'data-tab': t.id
  }, t.label, t.count !== null && t.count !== undefined ? el('span', { class: 'badge count' }, t.count) : null)));
  nodes.push(tabBar, body);
  render(...nodes);

  function showTab() {
    const views = {
      report: () => el('div', { class: 'card' },
        el('div', { class: 'toolbar' },
          el('button', { onclick: () => download(id, 'Readiness-Report.md') }, 'Download .md'),
          el('button', { onclick: () => download(id, 'Readiness-Report.json') }, 'Download .json'),
          el('span', { class: 'muted' }, 'One consolidated view of every area this run covered.')),
        markdown(d.reportMarkdown)),
      licensing: () => licensingView(id, lic, d.licenseFindings, d.skuInventory),
      plan: () => planView(waves),
      numbers: () => table([
        { label: 'Number', key: 'PhoneNumber', cls: 'mono' },
        { label: 'Source', key: 'SourceModel' },
        { label: 'Target', key: 'TargetModel' },
        { label: 'In ACS inventory', render: r => okBadge(isTrue(r.InACSPurchasedInventory), 'Yes', 'No') },
        { label: 'ACS route matches', key: 'ACSRouteMatches' },
        { label: 'D365', render: r => el('span', { class: `badge ${r.D365Status === 'Present' ? 'ok' : r.D365Status === 'Missing' ? 'bad' : ''}` }, r.D365Status) },
        { label: 'Blocking issue', key: 'BlockingIssue', cls: 'blocker' },
      ], d.reconciliation),
      domains: () => table([
        { label: 'SBC FQDN', key: 'SbcFqdn', cls: 'mono' },
        { label: 'Required domain', key: 'RequiredDomain', cls: 'mono' },
        { label: 'Domain status', render: r => el('span', { class: `badge ${r.DomainStatus === 'VerifiedExactDomain' ? 'ok' : 'bad'}` }, r.DomainStatus) },
        { label: 'Teams gateway', render: r => el('span', { class: `badge ${r.FqdnStatus === 'Available' ? 'ok' : 'warn'}` }, r.FqdnStatus) },
      ], d.domains, { empty: 'No SIP trunks found in ACS, so there are no Direct Routing domains to check.' }),
      datasets: () => el('div', { class: 'grid two' },
        el('div', {}, el('h3', {}, 'Teams'), datasetTable(d.teamsStatus)),
        el('div', {}, el('h3', {}, 'Dynamics 365'), datasetTable(d.d365Status))),
      actions: () => el('div', { class: 'card' },
        el('div', { class: 'toolbar' }, el('button', { onclick: () => download(id, 'Customer-Domain-Steps.md') }, 'Download .md'),
          el('span', { class: 'muted' }, 'Send to the domain / DNS owner.')),
        markdown(d.domainSteps)),
      porting: () => [
        el('div', { class: 'callout warn' }, 'Preparation only. This is not a submitted number-move request. Never release ACS numbers before the move is complete.'),
        table([
          { label: 'Number', key: 'PhoneNumber', cls: 'mono' },
          { label: 'Target PSTN model', key: 'TargetTeamsPSTNModel' },
          { label: 'Destination tenant', key: 'DestinationTeamsTenantId', cls: 'mono' },
          { label: 'Release before move', key: 'ReleaseFromACSBeforeMove' },
        ], d.porting, { empty: 'No ACS Direct Offer numbers.' })],
      log: () => logView(id),
      files: () => table([
        { label: 'File', key: 'name', cls: 'mono' },
        { label: 'Size', render: r => fmtSize(r.size) },
        { label: '', render: r => el('button', { class: 'link', onclick: () => download(id, r.name) }, 'Download') },
      ], d.files, { empty: 'No files yet.' }),
    };
    body.replaceChildren(...[views[currentTab]()].flat());
  }
  showTab();

  if (status === 'Running') {
    // Refresh the whole view once the run finishes.
    const check = async () => {
      try {
        const l = await api(`/runs/${encodeURIComponent(id)}/log?offset=0`);
        if (l.status !== 'Running') { currentTab = 'report'; toast(`Run ${l.status.toLowerCase()}.`, l.status !== 'Succeeded'); route(); return; }
      } catch (_) { /* keep polling */ }
      pollTimer = setTimeout(check, 3000);
    };
    if (currentTab !== 'log') pollTimer = setTimeout(check, 3000);
  }
}

const migrationGates = 'This provisions Resource Accounts, app/ACS associations, number assignments, routing policies and supported Event Grid creation only. Number moves/porting, licensing, Teams Extension access, endpoint handshake, IncomingCall tests, PSTN/emergency validation, rollback approval and D365 binding remain separate gates. Never release ACS numbers before a move completes.';
let migrationDraft = null;
let migrationEditorView = 'Basic';
let migrationAssessment = null;

function migrationBasicView(spec, onChange) {
  if (!spec || typeof spec !== 'object' || Array.isArray(spec)) throw new Error('Provisioning input must be a JSON object.');
  const host = el('div');
  let fieldId = 0;
  const get = path => {
    let value = spec;
    for (const key of path) {
      if (value === undefined || value === null) return undefined;
      if (typeof value !== 'object' || (Array.isArray(value) && typeof key !== 'number')) {
        throw new Error(`${path.join('.')} has an invalid parent. Correct it in JSON view.`);
      }
      value = value[key];
    }
    return value;
  };
  const set = (path, value) => {
    let target = spec;
    for (const key of path.slice(0, -1)) target = target[key] ??= {};
    target[path.at(-1)] = value;
    onChange(spec);
  };
  function field(label, path, opts = {}) {
    const id = `migration-f-${fieldId++}`;
    const value = get(path);
    const input = opts.values
      ? el('select', { id }, el('option', { value: '' }, 'Select...'),
        [...new Set([...opts.values, ...(value ? [value] : [])])].map(v => el('option', { value: v }, opts.names?.[v] || v)))
      : el('input', { id, type: opts.type || 'text', placeholder: opts.placeholder || '' });
    input.value = value ?? '';
    input.addEventListener(opts.values ? 'change' : 'input', () => {
      const v = input.value;
      set(path, opts.type === 'number' ? (v === '' ? null : Number(v)) : v === '' && opts.nullable ? null : v);
    });
    return el('div', { class: `field ${opts.wide ? 'wide' : ''}` },
      el('label', { for: id }, label), input, opts.hint ? el('div', { class: 'hint' }, opts.hint) : null);
  }
  const group = (title, ...fields) => el('fieldset', {}, el('legend', {}, title), el('div', { class: 'form-grid' }, fields));
  function draw() {
    fieldId = 0;
    const accounts = spec.resourceAccounts ?? [];
    if (!Array.isArray(accounts) || accounts.some(a => !a || typeof a !== 'object' || Array.isArray(a))) {
      throw new Error('resourceAccounts must be an array of objects. Correct it in JSON view.');
    }
    host.replaceChildren(
      group('Customer and tenant',
        field('Tenant ID', ['tenantId'], { placeholder: '00000000-0000-0000-0000-000000000000' }),
        field('Scenario', ['workloadMode'], {
          values: ['ACS-Teams-Only', 'ACS-D365-Teams'],
          names: { 'ACS-Teams-Only': 'ACS → Teams only', 'ACS-D365-Teams': 'ACS + D365 Contact Center → Teams' }
        })),
      group('Change approval',
        field('Plan ID', ['changeApproval', 'planId']),
        field('Change reference', ['changeApproval', 'changeReference']),
        field('Approval status', ['changeApproval', 'status'], { values: ['Approved'] }),
        field('Approved by', ['changeApproval', 'approvedBy']),
        field('Approved at (UTC)', ['changeApproval', 'approvedAtUtc'], { placeholder: '2026-12-08T10:00:00Z' }),
        field('Expires at (UTC)', ['changeApproval', 'expiresAtUtc'], {
          nullable: true, hint: 'Optional record only. Past expiry dates do not block Preview, WhatIf or Execute.'
        })),
      group('Application',
        field('Application (client) ID', ['application', 'applicationId']),
        field('Display name', ['application', 'displayName']),
        field('Application type', ['application', 'applicationType'], { values: ['CallAutomation', 'D365ContactCenter', 'ThirdPartyCCaaS'] }),
        field('Owner', ['application', 'owner'], { nullable: true }),
        field('Notes', ['application', 'notes'], { nullable: true, wide: true })),
      group('Azure Communication Services',
        field('Endpoint', ['acs', 'endpoint'], { type: 'url' }),
        field('Immutable resource ID', ['acs', 'immutableResourceId'], { hint: 'GUID used for the Teams Phone Extensibility association.' }),
        field('Azure resource ID (ARM)', ['acs', 'azureResourceId'], { nullable: true, wide: true, hint: 'Full /subscriptions/.../communicationServices/... path. Not the same as the immutable ID.' }),
        field('Subscription ID', ['acs', 'subscriptionId'], { nullable: true }),
        field('Teams Extension access assignment', ['acs', 'teamsExtensionAccessAssignment', 'mode'], { values: ['ValidateOnly', 'CreateIfMissing'] }),
        field('Teams Extension API version', ['acs', 'teamsExtensionAccessAssignment', 'apiVersion'])),
      el('fieldset', {}, el('legend', {}, 'Resource Accounts'),
        el('p', { class: 'muted' }, 'Application and ACS IDs must match the values above. License assignment and D365 binding remain separate validation gates.'),
        accounts.map((account, i) => {
          const path = (...keys) => ['resourceAccounts', i, ...keys];
          const binding = el('div', { hidden: !account.d365Binding }, group('Dynamics 365',
            field('Environment URL', path('d365Binding', 'environmentUrl'), { type: 'url' }),
            field('Phone number record ID', path('d365Binding', 'phoneNumberRecordId')),
            field('Workstream ID', path('d365Binding', 'workstreamId'), { nullable: true }),
            field('Queue ID', path('d365Binding', 'queueId'), { nullable: true }),
            field('Binding mode', path('d365Binding', 'bindingMode'), { values: ['ValidateOnly', 'UpdateAfterTeamsValidation'] })));
          return el('fieldset', {}, el('legend', {}, `Resource Account ${i + 1}`),
            el('div', { class: 'form-grid' },
              field('User principal name', path('userPrincipalName'), { placeholder: 'cc-ra-support@contoso.com' }),
              field('Display name', path('displayName')),
              field('Operation', path('operation'), { values: ['Create', 'Update', 'Reuse'] }),
              field('Object ID', path('objectId'), { nullable: true }),
              field('Application (client) ID', path('applicationId')),
              field('Immutable resource ID', path('acsImmutableResourceId')),
              field('Phone number', path('phoneAssignment', 'phoneNumber'), { placeholder: '+12065550100' }),
              field('Phone number type', path('phoneAssignment', 'phoneNumberType'), { values: ['DirectRouting', 'CallingPlan', 'OperatorConnect'] }),
              field('Phone number assignment', path('phoneAssignment', 'assignmentMode'), { values: ['ValidateOnly', 'Assign'] }),
              field('Voice routing policy', path('phoneAssignment', 'voiceRoutingPolicy'), { nullable: true }),
              field('Emergency location ID', path('phoneAssignment', 'emergencyLocationId'), { nullable: true }),
              field('Resource Account SKU', path('license', 'resourceAccountSku')),
              field('License assignment', path('license', 'assignmentMode'), { values: ['ValidateOnly', 'AssignIfMissing'] }),
              field('Outbound Calling Plan SKU', path('license', 'outboundCallingPlanSku'), { nullable: true })),
            el('label', { class: 'check' }, el('input', { type: 'checkbox', checked: !!account.d365Binding, onchange: e => {
              set(path('d365Binding'), e.target.checked ? { environmentUrl: '', phoneNumberRecordId: '', bindingMode: 'ValidateOnly' } : null);
              draw();
            } }), 'D365 Contact Center is in scope'),
            binding,
            el('button', { type: 'button', onclick: () => {
              if (!confirm(`Remove Resource Account ${i + 1} from this draft?`)) return;
              accounts.splice(i, 1); onChange(spec); draw();
            } }, 'Remove Resource Account'));
        }),
        el('button', { type: 'button', onclick: () => {
          spec.resourceAccounts = accounts;
          accounts.push({
            userPrincipalName: '', displayName: '', objectId: null, operation: 'Create',
            applicationId: spec.application?.applicationId || '', acsImmutableResourceId: spec.acs?.immutableResourceId || '',
            phoneAssignment: { phoneNumber: '', phoneNumberType: 'DirectRouting', assignmentMode: 'ValidateOnly', voiceRoutingPolicy: null, emergencyLocationId: null },
            license: { resourceAccountSku: 'PHONESYSTEM_VIRTUALUSER', assignmentMode: 'ValidateOnly', outboundCallingPlanSku: null },
            d365Binding: null
          });
          onChange(spec); draw();
        } }, 'Add Resource Account')),
      group('Event Grid',
        field('Delivery mode', ['eventGrid', 'deliveryMode'], { values: ['EventGrid', 'DirectWebhook'] }),
        field('Subscription mode', ['eventGrid', 'subscriptionMode'], { values: ['ValidateExisting', 'CreateIfMissing', 'UpdateExisting'] }),
        field('Subscription name', ['eventGrid', 'subscriptionName'], { nullable: true }),
        field('Endpoint', ['eventGrid', 'endpoint', 'url'], { type: 'url' }),
        field('Endpoint type', ['eventGrid', 'endpoint', 'endpointType'], { values: ['WebHook', 'AzureFunction', 'EventHub', 'ServiceBusQueue', 'ServiceBusTopic'] }),
        field('Maximum delivery attempts', ['eventGrid', 'retryPolicy', 'maxDeliveryAttempts'], { type: 'number' }),
        field('Event time to live (minutes)', ['eventGrid', 'retryPolicy', 'eventTimeToLiveMinutes'], { type: 'number' })),
      el('p', { class: 'muted' }, 'Use JSON for advanced Event Grid filters, event types and validation settings. Fields not shown here are preserved unchanged.'));
  }
  draw();
  return host;
}

async function viewMigrations(assessmentId) {
  const data = await api('/migration');
  if (assessmentId && (!migrationAssessment || migrationAssessment.source.id !== assessmentId)) {
    if (migrationDraft === null || confirm('Replace the current migration draft with data from this assessment?')) {
      migrationAssessment = await api(`/migration/assessments/${encodeURIComponent(assessmentId)}`);
      migrationDraft = migrationAssessment.input;
    }
  }
  const input = el('textarea', {
    id: 'migration-input', class: 'mono', rows: 24, spellcheck: 'false',
    value: migrationDraft ?? data.templates[0].input,
    oninput: () => { migrationDraft = input.value; validation.replaceChildren(); }
  });
  const validation = el('div', { 'aria-live': 'polite' });
  const basic = el('div', { id: 'migration-basic' });
  const json = el('div', { class: 'field' }, el('label', { for: 'migration-input' }, 'Authoritative provisioning JSON'), input);
  const viewButtons = ['Basic', 'JSON'].map(view => el('button', { type: 'button', onclick: () => showEditor(view) }, view));
  function showEditor(view) {
    if (view === 'Basic') {
      try {
        const form = migrationBasicView(JSON.parse(input.value), spec => {
          input.value = JSON.stringify(spec, null, 2);
          migrationDraft = input.value;
          validation.replaceChildren();
        });
        basic.replaceChildren(form);
      } catch (e) {
        validation.replaceChildren(el('div', { class: 'callout bad' }, `Cannot open Basic view: ${e.message} Your draft is unchanged; correct it in JSON view.`));
        view = 'JSON';
      }
    }
    migrationEditorView = view;
    basic.hidden = view !== 'Basic';
    json.hidden = view !== 'JSON';
    viewButtons.forEach(b => {
      const active = b.textContent === view;
      b.classList.toggle('active', active);
      b.setAttribute('aria-pressed', String(active));
    });
  }
  const assessmentInfo = el('div', { 'aria-live': 'polite' });
  function showAssessmentInfo() {
    assessmentInfo.replaceChildren();
    if (!migrationAssessment) return;
    const source = migrationAssessment.source;
    assessmentInfo.append(el('div', { class: 'callout warn' },
      el('strong', {}, 'Draft loaded from assessment: '),
      el('a', { href: `#/runs/${encodeURIComponent(source.id)}` }, source.id),
      ` (${fmtDate(source.started) || 'date unavailable'}). Saved assessment settings and evidence were used, not the current configuration.`,
      el('ul', {}, migrationAssessment.warnings.map(w => el('li', {}, w))),
      el('p', {}, 'Missing values at import (complete in Basic or JSON, then Validate input):'),
      el('ul', {}, migrationAssessment.missingFields.map(f => el('li', {}, el('code', {}, f)))),
      el('p', {}, 'This checklist reflects the import, not subsequent edits. Assignment modes default to ValidateOnly. Approval remains blank.')));
  }
  function replaceDraft(value, assessment = null) {
    input.value = value;
    migrationDraft = input.value;
    migrationAssessment = assessment;
    validation.replaceChildren();
    showEditor(migrationEditorView);
    showAssessmentInfo();
  }
  const assessment = el('select', { id: 'migration-assessment' },
    el('option', { value: '' }, 'Select a completed assessment...'),
    (data.assessments || []).map(a => el('option', { value: a.id }, `${a.id} — ${a.scenario || a.mode || 'Assessment'} — ${fmtDate(a.started)}`)));
  assessment.value = migrationAssessment?.source.id || '';
  const loadAssessment = el('button', { type: 'button', onclick: async () => {
    if (!assessment.value) { toast('Select a completed assessment.', true); return; }
    if (migrationDraft !== null && !confirm('Replace the current migration draft with data from this assessment?')) return;
    loadAssessment.disabled = true;
    try {
      const imported = await api(`/migration/assessments/${encodeURIComponent(assessment.value)}`);
      replaceDraft(imported.input, imported);
    } catch (e) { toast(`Assessment import failed: ${e.message}`, true); }
    finally { loadAssessment.disabled = false; }
  } }, 'Load from assessment');
  const template = el('select', { id: 'migration-template' }, data.templates.map(t =>
    el('option', { value: t.name }, t.name.includes('acs-teams-only') ? 'ACS → Teams only' : 'ACS + D365 Contact Center → Teams')));
  const file = el('input', { id: 'migration-file', type: 'file', accept: '.json,application/json', onchange: async () => {
    try {
      if (!file.files[0]) return;
      replaceDraft(await file.files[0].text());
    } catch (e) { toast(`Import failed: ${e.message}`, true); }
  } });
  const buttons = [];
  const action = (label, mode) => {
    const b = el('button', { class: mode === 'Preview' ? 'primary' : null, onclick: async () => {
      buttons.forEach(x => { x.disabled = true; });
      migrationDraft = input.value;
      try {
        if (!mode) {
          const result = await api('/migration/validate', { method: 'POST', body: { input: input.value } });
          validation.replaceChildren(el('div', { class: 'callout ok' },
            'Schema and consistency checks passed (not live readiness or approval). SHA-256: ',
            el('code', { class: 'hash' }, result.sha256)));
        } else {
          const { id } = await api('/migration/runs', { method: 'POST', body: { input: input.value, mode } });
          location.hash = `#/migrations/${id}`;
        }
      } catch (e) { validation.replaceChildren(el('div', { class: 'callout bad' }, e.message)); }
      finally { buttons.forEach(x => { x.disabled = false; }); }
    } }, label);
    buttons.push(b);
    return b;
  };
  render(
    el('div', { class: 'page-head' }, el('div', {}, el('h1', {}, 'Migrations'),
      el('div', { class: 'sub' }, 'Prepare the separate, authoritative provisioning input. Assessment configurations remain read-only.'))),
    el('div', { class: 'callout warn' }, migrationGates),
    el('div', { class: 'card' },
      el('h2', {}, '1. Prepare and preview'),
      el('p', {}, 'Obtain plan, number-readiness, change-window and rollback approvals first. Import your approved JSON or load a template and replace every example value. Templates are fictional, not approvals. Drafts are kept in memory only until you reload; download the input from a saved run to keep it.'),
      el('div', { class: 'field migration-source-controls' },
        el('label', { for: 'migration-assessment' }, 'Source assessment'), assessment,
        el('div', { class: 'actions migration-template-load' }, loadAssessment),
        el('div', { class: 'hint' }, 'Completed non-demo assessments only. Imported data must be reviewed; it does not authorize migration.')),
      assessmentInfo,
      el('div', { class: 'form-grid migration-source-controls' },
        el('div', { class: 'field' }, el('label', { for: 'migration-template' }, 'Scenario template'), template,
          el('button', { class: 'migration-template-load', onclick: () => {
            if (!confirm('Replace the current draft with the selected template?')) return;
            replaceDraft(data.templates.find(t => t.name === template.value).input);
          } }, 'Load template')),
        el('div', { class: 'field' }, el('label', { for: 'migration-file' }, 'Import provisioning JSON'), file)),
      el('div', { class: 'toolbar' }, el('span', {}, 'View'), el('div', { id: 'migration-view-switch', class: 'actions', role: 'group', 'aria-label': 'Migration input view' }, viewButtons)),
      basic, json,
      el('p', { class: 'muted' }, 'Preview and WhatIf sign in to Teams and, for Event Grid, Azure. No tenant changes occur. A new output folder preserves the exact input and its SHA-256. Do not put credentials or secret-bearing endpoint URLs in this input.'),
      el('div', { class: 'toolbar' }, action('Validate input'), action('Run preview', 'Preview'), action('Run WhatIf', 'WhatIf')), validation),
    el('h2', { class: 'section-title' }, 'Migration runs'),
    table([
      { label: 'Run', key: 'id', cls: 'mono' },
      { label: 'Mode', key: 'mode' },
      { label: 'Status', render: r => statusBadge(r.status) },
      { label: 'Started', render: r => fmtDate(r.started) },
      { label: 'Input SHA-256', render: r => el('code', { class: 'hash' }, r.inputSha256) },
    ], data.runs, { rowHref: r => `#/migrations/${encodeURIComponent(r.id)}`, empty: 'No migration runs yet.' }));
  showEditor(migrationEditorView);
  showAssessmentInfo();
}

async function viewMigration(id) {
  const [d, overview] = await Promise.all([api(`/runs/${encodeURIComponent(id)}`), api('/migration')]);
  if (d.run.Kind !== 'Migration') throw new Error('This is not a migration run.');
  if (d.run.Mode.startsWith('Rollback')) return viewRollback(d, overview);
  const audit = d.provisioningAudit;
  const used = overview.runs.some(r => r.mode === 'Execute' && r.previewId === id);
  const canExecute = d.run.Status === 'Succeeded' && d.run.Mode === 'Preview' &&
    audit && audit.RunMode === 'Preview' && audit.Executed === false && !used;
  render(...[
    el('div', { class: 'page-head' },
      el('div', {}, el('a', { href: '#/migrations' }, 'Back to migrations'), el('h1', { class: 'mono' }, id),
        el('div', { class: 'sub actions' }, statusBadge(d.run.Status), el('span', { class: 'badge' }, d.run.Mode))),
      el('div', { class: 'actions' }, el('button', { onclick: () => route() }, 'Refresh'),
        el('button', { class: 'primary', disabled: !canExecute, onclick: () => migrationExecuteDialog(d) }, 'Execute approved preview'))),
    el('div', { class: 'callout warn' }, migrationGates),
    d.run.Status === 'Failed' || d.run.Status === 'Interrupted'
      ? el('div', { class: 'callout bad' }, d.run.Error || 'Process interrupted.',
        ' Changes may already have occurred in Execute mode. Inspect live state and rollback requirements before starting a new preview.') : null,
    el('div', { class: 'card' },
      el('h2', {}, '2. Review exact input and approval'),
      el('p', {}, 'Tenant: ', el('code', {}, d.run.TenantId)),
      el('p', {}, 'Input SHA-256: ', el('code', { class: 'hash' }, d.run.InputSha256)),
      el('button', { onclick: () => download(id, 'tpe-provisioning-input.json') }, 'Download exact input'),
      el('p', {}, used ? 'This preview has already been used for execution. Inspect live state and create a new preview before retrying.'
          : 'Execution uses only the saved input of a successful Preview (not WhatIf). Review the downloaded input, its hash, approval and live readiness before confirming. Editing the draft requires a new preview.')),
    audit ? el('div', { class: 'card' },
      el('h2', {}, 'Provisioning audit'),
      el('p', {}, `Mode: ${audit.RunMode}. Any changes executed: ${audit.Executed ? 'Yes' : 'No'}. Event Grid: ${audit.EventGridStatus}.`),
      el('p', { class: 'muted' }, 'Succeeded means the provisioning script completed, not that migration or call validation is complete.'),
      table([
        { label: 'Target', key: 'Target', cls: 'mono' },
        { label: 'Action', key: 'Action' },
        { label: 'Outcome', key: 'State' },
        { label: 'Detail', key: 'Detail' },
      ], audit.Actions)) : null,
    d.run.Mode === 'Execute' ? el('div', { class: 'card' },
      el('h2', {}, 'Rollback'),
      el('p', {}, d.changeJournal
        ? 'Preview restoration from this run’s saved before-state, including a failed or interrupted execution. Preview reads live Teams state but makes no tenant changes.'
        : 'No change journal is available. This older run requires manual recovery.'),
      el('p', { class: 'muted' }, 'Only eligible changes to existing Resource Accounts can be restored. New accounts, unsupported association clearing, number moves/porting and Event Grid cleanup remain manual. Rollback never starts automatically.'),
      el('button', { disabled: d.run.Status === 'Running' || !d.changeJournal, onclick: () => startRollbackPreview(id) }, 'Preview rollback')) : null,
    el('h2', { class: 'section-title' }, 'Run log'),
    ...logView(id, d.run.Status === 'Running'),
    el('h2', { class: 'section-title' }, 'Evidence files'),
    table([
      { label: 'File', key: 'name', cls: 'mono' },
      { label: 'Size', render: r => fmtSize(r.size) },
      { label: '', render: r => el('button', { onclick: () => download(id, r.name) }, 'Download') },
    ], d.files),
  ].filter(Boolean));
}

async function startRollbackPreview(sourceRunId) {
  try {
    const { id } = await api('/migration/rollback', { method: 'POST', body: { mode: 'RollbackPreview', sourceRunId } });
    location.hash = `#/migrations/${id}`;
  } catch (e) { toast(e.message, true); }
}

function viewRollback(d, overview) {
  const plan = d.rollbackPreview;
  const result = d.rollbackResult;
  const used = overview.runs.some(r => r.mode === 'RollbackExecute' && r.previewId === d.id);
  const canExecute = d.run.Mode === 'RollbackPreview' && d.run.Status === 'Succeeded' &&
    plan && plan.Entries.some(r => r.Status === 'Ready') && !used;
  render(...[
    el('div', { class: 'page-head' },
      el('div', {}, el('a', { href: `#/migrations/${encodeURIComponent(d.run.SourceRunId)}` }, 'Back to original execution'),
        el('h1', { class: 'mono' }, d.id),
        el('div', { class: 'sub actions' }, statusBadge(d.run.Status), el('span', { class: 'badge' }, d.run.Mode))),
      el('div', { class: 'actions' }, el('button', { onclick: () => route() }, 'Refresh'),
        el('button', { disabled: d.run.Status === 'Running', onclick: () => startRollbackPreview(d.run.SourceRunId) }, 'Preview rollback again'),
        el('button', { class: 'primary', disabled: !canExecute, onclick: () => rollbackExecuteDialog(d) }, 'Execute reviewed rollback'))),
    el('div', { class: 'callout warn' }, 'Rollback is a separately approved compensating change, not a transaction. Live drift blocks restoration. New accounts are retained; manual steps may remain. Carrier/ACS number moves and D365 bindings are not reversed.'),
    ['Failed', 'Interrupted', 'NeedsAttention'].includes(d.run.Status)
      ? el('div', { class: 'callout bad' }, d.run.Error || 'Recovery is incomplete. Review conflicts, failed steps and manual work. Preserve both journals and create a fresh preview to resume; verified restorations are not repeated.') : null,
    el('div', { class: 'card' },
      el('h2', {}, 'Rollback scope'),
      el('p', {}, 'Tenant: ', el('code', {}, d.run.TenantId)),
      el('p', {}, 'Original execution: ', el('a', { href: `#/migrations/${encodeURIComponent(d.run.SourceRunId)}` }, d.run.SourceRunId)),
      el('p', {}, 'Change journal SHA-256: ', el('code', { class: 'hash' }, d.run.SourceJournalSha256)),
      plan ? el('p', {}, 'Rollback preview SHA-256: ', el('code', { class: 'hash' }, d.rollbackPreviewSha256)) : null,
      el('p', {}, used ? 'This preview has been used. Create a fresh preview before another attempt.'
        : 'Review each row and its captured states. Only Ready entries from the reviewed preview may run; live state is checked again before each write.')),
    plan ? el('div', { class: 'card' }, el('h2', {}, 'Restoration preview'),
      table([
        { label: 'Target', key: 'Target', cls: 'mono' },
        { label: 'Operation', key: 'Type' },
        { label: 'Eligibility', render: r => statusBadge(r.Status) },
        { label: 'Detail', key: 'Reason' },
        { label: 'States', render: r => el('details', {}, el('summary', {}, 'Before / current / expected'),
          el('pre', {}, JSON.stringify({ original: r.Before, current: r.Current, migrationExpected: r.ExpectedAfter }, null, 2))) },
      ], plan.Entries, { empty: 'No recorded tenant writes.' })) : null,
    result ? el('div', { class: 'card' }, el('h2', {}, 'Restoration results'),
      table([
        { label: 'Target', key: 'Target', cls: 'mono' },
        { label: 'Operation', key: 'Type' },
        { label: 'Outcome', render: r => statusBadge(r.Outcome) },
        { label: 'Detail', key: 'Detail' },
      ], result.Entries)) : null,
    el('h2', { class: 'section-title' }, 'Run log'), ...logView(d.id, d.run.Status === 'Running'),
    el('h2', { class: 'section-title' }, 'Evidence files'),
    el('p', { class: 'muted' }, 'The original change journal and cumulative rollback journal are kept with the original execution. This folder keeps this attempt’s preview or results.'),
    table([
      { label: 'File', key: 'name', cls: 'mono' }, { label: 'Size', render: r => fmtSize(r.size) },
      { label: '', render: r => el('button', { onclick: () => download(d.id, r.name) }, 'Download') },
    ], d.files),
  ].filter(Boolean));
}

function rollbackExecuteDialog(d) {
  const phrase = `ROLLBACK ${d.run.TenantId}`;
  const confirmation = el('input', { type: 'text', id: 'rollback-confirm', autocomplete: 'off' });
  const approved = el('input', { type: 'checkbox', id: 'rollback-approved' });
  const go = el('button', { type: 'submit', class: 'primary', disabled: true }, 'Restore eligible changes');
  const refresh = () => { go.disabled = confirmation.value !== phrase || !approved.checked; };
  confirmation.addEventListener('input', refresh);
  approved.addEventListener('change', refresh);
  const dlg = el('dialog', {}, el('form', { onsubmit: async ev => {
    ev.preventDefault(); go.disabled = true;
    try {
      const { id } = await api('/migration/rollback', { method: 'POST', body: {
        mode: 'RollbackExecute', sourceRunId: d.run.SourceRunId, previewId: d.id,
        expectedHash: d.rollbackPreviewSha256, confirmation: confirmation.value
      } });
      dlg.close(); dlg.remove(); location.hash = `#/migrations/${id}`;
    } catch (e) { toast(e.message, true); refresh(); }
  } }, el('h2', {}, 'Confirm reviewed rollback'),
  el('div', { class: 'callout bad' }, 'This changes Teams using the original before-state. Conflicts and unsupported steps will not be overwritten. Manual work may still be necessary.'),
  el('p', {}, 'Reviewed preview SHA-256: ', el('code', { class: 'hash' }, d.rollbackPreviewSha256)),
  el('label', { class: 'check' }, approved, 'I reviewed the original execution, captured states, eligible steps, manual work and rollback approval.'),
  el('div', { class: 'field' }, el('label', { for: 'rollback-confirm' }, `Type ${phrase}`), confirmation),
  el('div', { class: 'actions' }, el('button', { type: 'button', onclick: () => { dlg.close(); dlg.remove(); } }, 'Cancel'), go)));
  document.body.append(dlg); dlg.showModal();
}

function migrationExecuteDialog(d) {
  const phrase = `EXECUTE ${d.run.TenantId}`;
  const confirmation = el('input', { type: 'text', id: 'execute-confirm', autocomplete: 'off' });
  const approved = el('input', { type: 'checkbox', id: 'execute-approved' });
  const go = el('button', { type: 'submit', class: 'primary', disabled: true }, 'Execute tenant changes');
  const refresh = () => { go.disabled = confirmation.value !== phrase || !approved.checked; };
  confirmation.addEventListener('input', refresh);
  approved.addEventListener('change', refresh);
  const dlg = el('dialog', {}, el('form', { onsubmit: async ev => {
    ev.preventDefault(); go.disabled = true;
    try {
      const { id } = await api('/migration/runs', { method: 'POST', body: {
        mode: 'Execute', previewId: d.id, expectedHash: d.run.InputSha256, confirmation: confirmation.value
      } });
      dlg.close(); dlg.remove(); location.hash = `#/migrations/${id}`;
    } catch (e) { toast(e.message, true); refresh(); }
  } },
  el('h2', {}, '3. Confirm approved execution'),
  el('div', { class: 'callout bad' }, 'This can change Teams and Event Grid. It is not a dry run. Rollback is separately previewed and confirmed, never automatic on failure.'),
  el('p', {}, 'Approved input SHA-256: ', el('code', { class: 'hash' }, d.run.InputSha256)),
  el('label', { class: 'check' }, approved, 'I verified the exact input/hash, live number readiness, approval, active change window and rollback plan.'),
  el('div', { class: 'field' }, el('label', { for: 'execute-confirm' }, `Type ${phrase}`), confirmation),
  el('div', { class: 'actions' }, el('button', { type: 'button', onclick: () => { dlg.close(); dlg.remove(); } }, 'Cancel'), go)));
  document.body.append(dlg); dlg.showModal();
}

function datasetTable(rows) {
  return table([
    { label: 'Dataset', key: 'Dataset' },
    { label: 'Status', render: r => el('span', { class: `badge ${r.Status === 'Failed' || r.Succeeded === 'False' ? 'bad' : r.Status === 'NotApplicable' ? '' : 'ok'}` }, r.Status || (isTrue(r.Succeeded) ? 'Succeeded' : 'Failed')) },
    { label: 'Records', key: 'RecordCount' },
    { label: 'Error', key: 'Error', cls: 'blocker' },
  ], rows, { empty: 'Not collected.' });
}

function licensingView(id, lic, findings, skus) {
  const n = v => (v === null || v === undefined) ? '–' : v;
  const metric = (label, value, hint) => el('li', {}, el('div', {}, label, hint ? el('div', { class: 'muted' }, hint) : null), el('strong', {}, value ?? 'n/a'));
  const scan = v => !v ? 'n/a' : v === 'Complete' ? el('span', { class: 'badge ok' }, 'Complete') : el('span', { class: `badge ${v === 'Skipped' ? '' : 'warn'}`, title: v }, v.startsWith('Unavailable') ? 'Unavailable' : v);
  const src = { MigrationPlan: 'From the migration plan', Config: 'From the configuration', NotSpecified: 'Not specified', NotVerified: 'Not counted: Teams resource accounts were not checked' }[lic.AdditionalResourceAccountsSource] || '';
  return [
    el('div', { class: 'grid two' },
      el('div', { class: 'card' },
        el('div', { class: 'readiness-head' }, el('h2', {}, 'License readiness'), verdictBadge(lic.OverallVerdict)),
        el('ul', { class: 'gates' },
          el('li', {}, 'SKU inventory', scan(lic.SkuScan)),
          el('li', {}, 'User license scan', scan(lic.UserScan)),
          el('li', {}, 'Teams resource account scan', scan(lic.TeamsScan)))),
      el('div', { class: 'card' }, el('h2', {}, 'Capacity'),
        el('ul', { class: 'gates' },
          metric('Phone System seats (free / purchased)', `${n(lic.PhoneSkuUnassignedSeats)} / ${n(lic.PhoneSkuPurchasedSeats)}`),
          metric('Resource account seats (free / purchased)', `${n(lic.ResourceSkuUnassignedSeats)} / ${n(lic.ResourceSkuPurchasedSeats)}`),
          metric('New Phone System users', lic.AdditionalPhoneUsers, `Phone seats to acquire: ${n(lic.IndicativeAdditionalPhoneSeats)}`),
          metric('New resource accounts', n(lic.AdditionalResourceAccounts), `${src}. Resource seats to acquire: ${n(lic.AdditionalResourceSeats)}`)))),
    el('h3', { class: 'section-title' }, 'Findings'),
    table([
      { label: 'Area', key: 'Area' },
      { label: 'Status', render: r => verdictBadge(r.Status) },
      { label: 'Detail', key: 'Detail' },
    ], findings, { empty: 'No findings.' }),
    el('h3', { class: 'section-title' }, 'Subscribed SKUs'),
    table([
      { label: 'SKU', key: 'SkuPartNumber', cls: 'mono' },
      { label: 'Phone System', render: r => isTrue(r.PhoneSystemIncluded) ? '✓' : '' },
      { label: 'Teams', render: r => isTrue(r.TeamsIncluded) ? '✓' : '' },
      { label: 'Resource account', render: r => isTrue(r.ResourceAccountLicense) ? '✓' : '' },
      { label: 'Enabled', key: 'EnabledSeats' },
      { label: 'Consumed', key: 'ConsumedSeats' },
      { label: 'Free', key: 'UnassignedSeats' },
      { label: 'Status', render: r => el('span', { class: `badge ${r.CapabilityStatus === 'Enabled' ? 'ok' : 'warn'}` }, r.CapabilityStatus) },
    ], skus, { empty: 'No SKU inventory.' }),
    el('p', { class: 'muted' }, 'Indicative, read-only capacity. Spare seats may not suit every user; this is not a purchase recommendation. No user roster is stored.'),
  ];
}

function planView(waves) {
  let filter = 'all', q = '';
  const host = el('div');
  const segBtns = ['all', 'blocked', 'ready'].map(f => el('button', { class: f === filter ? 'active' : null, onclick: () => { filter = f; segBtns.forEach(b => b.classList.toggle('active', b.textContent.toLowerCase().startsWith(f))); draw(); } },
    f === 'all' ? `All (${waves.length})` : f === 'blocked' ? `Blocked (${waves.filter(w => !isTrue(w.Ready)).length})` : `Ready (${waves.filter(w => isTrue(w.Ready)).length})`));
  const search = el('input', { type: 'text', class: 'search', placeholder: 'Search number, UPN, blocker…', oninput: e => { q = e.target.value.toLowerCase(); draw(); } });
  function draw() {
    const rows = waves.filter(w => (filter === 'all' || (filter === 'ready') === isTrue(w.Ready)) &&
      (!q || [w.PhoneNumber, w.TargetResourceAccountUPN, w.Blockers, w.SourceModel, w.TargetModel].join(' ').toLowerCase().includes(q)));
    host.replaceChildren(table([
      { label: 'Wave', key: 'Wave', cls: 'nowrap' },
      { label: 'Number', key: 'PhoneNumber', cls: 'mono nowrap' },
      { label: 'Source → target', render: r => `${r.SourceModel} → ${r.TargetModel}` },
      { label: 'Target Resource Account', key: 'TargetResourceAccountUPN', cls: 'mono' },
      { label: 'Cutover', key: 'CutoverStrategy' },
      { label: 'D365', render: r => el('span', { class: `badge ${r.D365Status === 'Present' ? 'ok' : r.D365Status === 'Missing' ? 'bad' : ''}` }, r.D365Status) },
      { label: 'RA license', render: r => r.ResourceAccountLicense ? el('span', { class: `badge ${['Licensed', 'Seat available'].includes(r.ResourceAccountLicense) ? 'ok' : r.ResourceAccountLicense === 'Not verified' ? 'warn' : 'bad'}`, title: isTrue(r.ResourceAccountExists) ? 'Resource Account already exists' : 'New Resource Account' }, r.ResourceAccountLicense) : '' },
      { label: 'Ready', render: r => okBadge(isTrue(r.Ready), 'Ready', 'Blocked') },
      { label: 'Blockers', key: 'Blockers', cls: 'blocker' },
    ], rows, { empty: 'No plan rows match.' }));
  }
  draw();
  return [el('div', { class: 'toolbar' }, el('div', { class: 'seg' }, segBtns), search,
    el('span', { class: 'muted' }, 'Approval status stays Pending until approved outside this tool.')), host];
}

function logView(id, wasRunning = false) {
  const pre = el('pre', { class: 'log' }, '');
  if (wasRunning) pre.dataset.wasRunning = '1';
  const errBox = el('div');
  let offset = 0;
  const tick = async () => {
    if (!document.body.contains(pre)) return;
    try {
      const l = await api(`/runs/${encodeURIComponent(id)}/log?offset=${offset}`);
      if (l.text) { const atBottom = pre.scrollTop + pre.clientHeight >= pre.scrollHeight - 20; pre.append(l.text); offset = l.offset; if (atBottom) pre.scrollTop = pre.scrollHeight; }
      errBox.replaceChildren(...(l.errors && l.errors.trim() ? [el('h3', {}, 'Errors'), el('pre', { class: 'log' }, l.errors)] : []));
      if (l.status === 'Running') pollTimer = setTimeout(tick, 1500);
      else if (offset === 0 && !l.text) pre.textContent = 'No log for this run (runs started from the command line write to the terminal).';
      else if (pre.dataset.wasRunning) { toast(`Run ${l.status.toLowerCase()}.`, l.status !== 'Succeeded'); currentTab = 'report'; route(); }
      if (l.status === 'Running') pre.dataset.wasRunning = '1';
    } catch (e) { pollTimer = setTimeout(tick, 3000); }
  };
  // The nodes are mounted by the caller after this returns, so the first poll must wait a tick;
  // otherwise the "still on the page?" guard above stops polling before it starts.
  pollTimer = setTimeout(tick, 0);
  return [pre, errBox];
}

// ---------------------------------------------------------------------------------------------
// Configurations
// ---------------------------------------------------------------------------------------------
async function viewConfigs() {
  const data = await api('/configs');
  const newBtn = el('button', { class: 'primary', onclick: () => newConfigDialog(data.templates) }, 'New configuration');
  render(
    el('div', { class: 'page-head' },
      el('div', {}, el('h1', {}, 'Configurations'),
        el('div', { class: 'sub' }, 'Assessment settings saved in config/. The ACS access key stays on this machine and is never shown again after saving.')),
      el('div', { class: 'actions' }, newBtn)),
    table([
      { label: 'Name', key: 'name', cls: 'mono' },
      { label: 'Customer', key: 'customer' },
      { label: 'Scenario', key: 'scenario' },
      { label: 'Tenant', key: 'tenantId', cls: 'mono' },
      { label: 'Ready to run', render: r => r.problems.length ? el('span', { class: 'badge warn', title: r.problems.join('\n') }, `${r.problems.length} to fix`) : el('span', { class: 'badge ok' }, 'Ready') },
      { label: 'Modified', render: r => fmtDate(r.modified) },
    ], data.configs, {
      rowHref: r => `#/configs/${encodeURIComponent(r.name)}`,
      empty: 'No configurations yet. Create one from a scenario template.'
    }));
}

function newConfigDialog(templates) {
  const name = el('input', { type: 'text', id: 'cname', placeholder: 'contoso-prod', required: true, pattern: '[A-Za-z0-9][A-Za-z0-9._\\-]*' });
  const tpl = el('select', { id: 'ctpl' }, templates.map(t => el('option', { value: t.name }, `${t.scenario}  (${t.name})`)));
  const go = el('button', { class: 'primary', type: 'submit' }, 'Create');
  const dlg = el('dialog', {},
    el('form', { method: 'dialog', onsubmit: async ev => {
      ev.preventDefault(); go.disabled = true;
      try {
        const r = await api('/configs', { method: 'POST', body: { name: name.value.trim(), template: tpl.value } });
        dlg.close(); dlg.remove(); location.hash = `#/configs/${encodeURIComponent(r.name)}`;
      } catch (e) { toast(e.message, true); go.disabled = false; }
    } },
      el('h2', {}, 'New configuration'),
      el('div', { class: 'field' }, el('label', { for: 'ctpl' }, 'Scenario'), tpl),
      el('div', { class: 'field' }, el('label', { for: 'cname' }, 'Name'), name, el('div', { class: 'hint' }, 'Letters, numbers, dot, dash, underscore. Saved as config/<name>.json.')),
      el('div', { class: 'actions' }, el('button', { type: 'button', onclick: () => { dlg.close(); dlg.remove(); } }, 'Cancel'), go)));
  document.body.append(dlg); dlg.showModal(); name.focus();
}

function splitConnectionString(cs) {
  const m = { endpoint: '', accesskey: '' };
  for (const part of (cs || '').split(';')) {
    const i = part.indexOf('=');
    if (i > 0) m[part.slice(0, i).trim().toLowerCase()] = part.slice(i + 1).trim();
  }
  return m;
}

async function viewConfig(name) {
  const d = await api(`/configs/${encodeURIComponent(name)}`);
  const c = d.config;
  c.Assessment = c.Assessment || {}; c.ACS = c.ACS || {}; c.D365 = c.D365 || {}; c.Teams = c.Teams || {};
  c.Migration = c.Migration || {}; c.Auth = c.Auth || { Method: 'Interactive' };
  c.Licensing = c.Licensing || { Enabled: true, AdditionalPhoneUsers: 0, AdditionalResourceAccounts: null, ScanUsers: true, ScanResourceAccounts: true };
  for (const k of ['Enabled', 'ScanUsers', 'ScanResourceAccounts']) if (c.Licensing[k] === undefined) c.Licensing[k] = true;
  const cs = splitConnectionString(c.ACS.ConnectionString);
  // Whether a real key is stored on disk. Updated after every save, so a blank field keeps the key
  // that was just saved instead of falling back to the REPLACE_ME placeholder.
  let keyStored = cs.accesskey === '********';

  // Field factory bound to a path in the config object.
  const fields = [];
  function text(label, obj, key, opts = {}) {
    const id = `f-${fields.length}`;
    const input = el('input', { id, type: opts.type || 'text', value: obj[key] ?? '', placeholder: opts.placeholder || '' });
    fields.push(() => { const v = input.value.trim(); obj[key] = opts.type === 'number' ? (v === '' ? null : Number(v)) : (v === '' && opts.nullIfEmpty ? null : v); });
    return el('div', { class: `field ${opts.wide ? 'wide' : ''}` }, el('label', { for: id }, label), input, opts.hint ? el('div', { class: 'hint' }, opts.hint) : null);
  }
  function check(label, obj, key, onchange, hint) {
    const input = el('input', { type: 'checkbox', checked: !!obj[key], onchange });
    fields.push(() => { obj[key] = input.checked; });
    const box = el('label', { class: 'check' }, input, label);
    return hint ? el('div', { class: 'field' }, box, el('div', { class: 'hint' }, hint)) : box;
  }

  const endpoint = el('input', { id: 'acs-ep', type: 'url', value: cs.endpoint, placeholder: 'https://<resource>.communication.azure.com/' });
  const accessKey = el('input', { id: 'acs-key', type: 'password', autocomplete: 'off', placeholder: keyStored ? 'Stored — leave blank to keep' : 'Paste the ACS access key' });
  const authMethod = el('select', { id: 'auth-m' }, ['Interactive', 'DeviceCode', 'Certificate'].map(m => el('option', { value: m }, { Interactive: 'Interactive (browser sign-in)', DeviceCode: 'Device code (code shown in run log)', Certificate: 'App-only certificate' }[m])));
  authMethod.value = c.Auth.Method || 'Interactive';
  const certFields = el('div', { class: 'form-grid' },
    text('Application (client) ID', c.Auth, 'ClientId', { placeholder: 'GUID of the read-only app registration' }),
    text('Certificate thumbprint', c.Auth, 'CertificateThumbprint', { hint: 'Certificate must be in the local certificate store (Windows).' }));
  const syncCert = () => { certFields.hidden = authMethod.value !== 'Certificate'; };
  authMethod.addEventListener('change', syncCert); syncCert();

  const d365Fields = el('div', { class: 'form-grid' },
    text('Environment URL', c.D365, 'EnvironmentUrl', { placeholder: 'https://contoso.crm.dynamics.com' }),
    text('Environment name', c.D365, 'EnvironmentName'));
  const d365Toggle = check('D365 Contact Center is in scope', c.D365, 'Enabled', e => { d365Fields.hidden = !e.target.checked; });
  d365Fields.hidden = !c.D365.Enabled;

  const problems = el('div');
  function showProblems(list) {
    problems.replaceChildren(list.length
      ? el('div', { class: 'callout warn' }, el('strong', {}, 'Fix before running:'), el('ul', {}, list.map(p => el('li', {}, p))))
      : el('div', { class: 'callout ok' }, 'Configuration is ready to run.'));
  }
  showProblems(d.problems);

  const saveBtn = el('button', { class: 'primary', type: 'submit' }, 'Save');
  const startRun = async (btn, mode) => {
    btn.disabled = true;
    try { const { id } = await api('/runs', { method: 'POST', body: { config: name, mode } }); location.hash = `#/runs/${id}`; }
    catch (e) { toast(e.message, true); btn.disabled = false; }
  };
  const runBtn = el('button', { type: 'button', disabled: d.problems.length ? true : null, onclick: () => startRun(runBtn, 'Plan') }, 'Run assessment');
  const licBtn = el('button', { type: 'button', disabled: (d.licensingProblems || []).length ? true : null, onclick: () => startRun(licBtn, 'Licensing'),
    title: 'License readiness only. Needs the tenant ID and sign-in, not ACS details.' }, 'Run licensing only');

  const form = el('form', { onsubmit: async ev => {
    ev.preventDefault(); saveBtn.disabled = true;
    fields.forEach(f => f());
    c.Auth.Method = authMethod.value;
    const key = accessKey.value.trim() || (keyStored ? '********' : 'REPLACE_ME');
    let ep = endpoint.value.trim(); if (ep && !ep.endsWith('/')) ep += '/';
    c.ACS.ConnectionString = `endpoint=${ep};accesskey=${key}`;
    try {
      const r = await api(`/configs/${encodeURIComponent(name)}`, { method: 'PUT', body: c });
      toast('Saved.'); showProblems(r.problems); runBtn.disabled = !!r.problems.length; licBtn.disabled = !!(r.licensingProblems || []).length;
      keyStored = splitConnectionString(r.config.ACS.ConnectionString).accesskey === '********';
      accessKey.value = ''; accessKey.placeholder = keyStored ? 'Stored — leave blank to keep' : 'Paste the ACS access key';
    } catch (e) { toast(e.message, true); }
    saveBtn.disabled = false;
  } },
    el('fieldset', {}, el('legend', {}, 'Customer and tenant'),
      el('div', { class: 'form-grid' },
        text('Customer name', c.Assessment, 'CustomerName'),
        text('Engagement name', c.Assessment, 'EngagementName'),
        text('Assessment owner', c.Assessment, 'AssessmentOwner'),
        text('Tenant ID', c, 'TenantId', { placeholder: '00000000-0000-0000-0000-000000000000' }))),
    el('fieldset', {}, el('legend', {}, 'Sign-in'),
      el('div', { class: 'form-grid' }, el('div', { class: 'field' }, el('label', { for: 'auth-m' }, 'Method'), authMethod,
        el('div', { class: 'hint' }, 'All methods request read-only access. Stop if you are asked to approve write permissions.'))),
      certFields),
    el('fieldset', {}, el('legend', {}, 'Azure Communication Services'),
      el('div', { class: 'form-grid' },
        el('div', { class: 'field' }, el('label', { for: 'acs-ep' }, 'Endpoint'), endpoint),
        el('div', { class: 'field' }, el('label', { for: 'acs-key' }, 'Access key'), accessKey,
          el('div', { class: 'hint' }, 'Stored only in config/' + name + ' on this machine. Prefer a read-only rotation plan.')),
        text('Immutable resource ID', c.ACS, 'ImmutableResourceId', { hint: 'GUID used for the Teams Phone Extensibility association.' }),
        text('Azure resource ID (ARM)', c.ACS, 'AzureResourceId', { wide: true, hint: 'Full /subscriptions/…/communicationServices/… path. Not the same as the immutable ID.' }),
        text('Subscription ID', c.ACS, 'SubscriptionId'),
        text('Phone numbers API version', c.ACS, 'PhoneNumbersApiVersion'),
        text('SIP routing API version', c.ACS, 'SipRoutingApiVersion'))),
    el('fieldset', {}, el('legend', {}, 'Dynamics 365'), d365Toggle, d365Fields),
    el('fieldset', {}, el('legend', {}, 'Licensing'),
      el('p', { class: 'muted' }, 'Read-only Teams Phone and resource account license checks. They run with every assessment while the Teams assessment is enabled, or on their own with "Run licensing only".'),
      check('Run license checks with assessments', c.Licensing, 'Enabled'),
      el('div', { class: 'form-grid' },
        text('New Phone System users', c.Licensing, 'AdditionalPhoneUsers', { type: 'number', hint: 'Users who will newly need Phone System licenses. Not the total.' }),
        text('New resource accounts', c.Licensing, 'AdditionalResourceAccounts', { type: 'number', placeholder: 'From the migration plan', hint: 'Leave blank to count the planned Resource Accounts that do not exist yet.' })),
      check('Scan user license assignments', c.Licensing, 'ScanUsers', null, 'Read in memory only; no user list is saved.'),
      check('Check existing Teams resource accounts', c.Licensing, 'ScanResourceAccounts')),
    el('fieldset', {}, el('legend', {}, 'Migration planning'),
      el('div', { class: 'form-grid' },
        text('Resource Account domain', c.Migration, 'ResourceAccountDomain', { placeholder: 'contoso.com' }),
        text('Resource Account prefix', c.Migration, 'ResourceAccountPrefix'),
        text('Default Direct Routing target', c.Migration, 'DefaultDirectRoutingTarget'),
        text('Default Direct Offer target', c.Migration, 'DefaultDirectOfferTarget'),
        text('Pilot number count', c.Migration, 'PilotNumberCount', { type: 'number' }),
        text('Cleanup after (days)', c.Migration, 'CleanupAfterDays', { type: 'number' }))),
    el('fieldset', {}, el('legend', {}, 'Safety flags (locked)'),
      el('div', { class: 'locked' },
        el('span', { class: 'badge ok' }, 'Assessment.ReadOnly = true'),
        el('span', { class: 'badge ok' }, 'Migration.AllowExecution = false'),
        el('span', { class: 'badge ok' }, 'Porting.ReleaseFromACSBeforeMove = false')),
      el('p', { class: 'muted' }, 'These are enforced on every save. Provisioning uses a separate, approved input on the Migrations page.')),
    el('div', { class: 'actions' }, saveBtn, runBtn, licBtn));

  render(
    el('div', { class: 'page-head' },
      el('div', {}, el('div', {}, el('a', { href: '#/configs' }, '← Configurations')), el('h1', { class: 'mono' }, name),
        el('div', { class: 'sub' }, c.D365.Enabled ? 'ACS + D365 Contact Center → Teams' : 'ACS → Teams only'))),
    problems, form);
}
