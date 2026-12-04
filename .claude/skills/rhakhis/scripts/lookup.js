#!/usr/bin/env node
// Read-only batched lookups in Rhakhis via its documented GraphQL API. See ../SKILL.md for the rules.
//
//   lookup.js [options] ID [ID ...]            WFO IDs (wfo-0001226953)
//   lookup.js [options] --names NAME [NAME..]  names without authors ("Crepidomanes minutum")
//   lookup.js [options] -                      read IDs (or names, with --names) from stdin, one per line
//   lookup.js [options] --recent-since ISO     names changed since an ISO time (any group, newest first)
//
//   --server live|test|URL   default live
//   --family NAME            family hint for --names (e.g. Hymenophyllaceae)
//   --curators               with IDs: JSON of the curators of each taxon, [{query, curators: [{id, orcid}]}] (no names).
//                            Personal data: write it to a file outside the repo, do not print or commit it
//   --json                   with IDs: full records as a JSON array (fields needed to rebuild a PPG csv row)
//   --batch N                items per request, default 15 (max 25)
//   --delay MS               pause between requests, default 1500 (min 500)
//   --page-size N            --recent-since: changes per request, default 50
//   --max-pages N            --recent-since: stop after N requests (per user with --user), default 5 (about 250 changes)
//   --user ORCID|ID          --recent-since: only changes by this editor (repeatable). An ORCID is resolved to the
//                            database id with one getPossibleEditors request (id and orcid fields only, no names)
//   --user-file FILE         like --user, ORCIDs from the 'orcid' column of a csv (or one per line); the file is
//                            never printed or copied
//   --only-active            with --user: skip listed editors with no changes in the window (one getMostActiveUsers
//                            request), so a long list costs a few requests, not one per editor
//   --recent-before ISO      --recent-since: resume an earlier, cut-off listing. Start the paging just above the first
//                            change at or before this time, instead of at the newest change (not with --user)
//   --start-offset N         with --recent-before: where that change is expected in the list (e.g. the number of
//                            names changed after it). Checked with a one-change request; if wrong, the start is
//                            found by bisection (a few one-change requests)
//
// Output: TSV (or JSON) on stdout; progress and errors on stderr. Only queries are sent, never mutations.
// --recent-since prints a JSON array of {wfo, genus, status, lastModified (ISO), acceptedWfo, parentWfo}
// and exits with status 3 (output still printed) if --max-pages was reached before the cutoff.
// Needs only Node >= 18. The anonymous "web-ui" token is read from the app's public JavaScript.
const fs = require('fs');
const os = require('os');
const path = require('path');

const SERVERS = { live: 'https://rhakhis-live.rbge.info', test: 'https://rhakhis-test.rbge.info' };
const COLS = ['query', 'distance', 'wfo', 'genus', 'name', 'authors', 'status', 'accepted_wfo',
  'accepted_name', 'accepted_authors', 'parent', 'parent_rank'];
const NAME_FIELDS = `wfo genusString nameString authorsString status
  taxonPlacement { acceptedName { wfo genusString nameString authorsString }
                   parent { acceptedName { nameString rank { name } } } }`;
// Everything needed to rebuild a PPG csv row (see .claude/skills/rhakhis-patch/scripts/ppg_rhakhis_patch.R)
const FULL_FIELDS = `wfo genusString nameString authorsString status citationMicro year lastModified
  rank { name }
  fullNameString(abbreviateGenus: false, authors: false, italics: false)
  taxonPlacement { isHybrid rank { name } acceptedName { wfo } parent { acceptedName { wfo } } }`;
const RECENT_FIELDS = `wfo genusString status lastModified
  taxonPlacement { acceptedName { wfo } parent { acceptedName { wfo } } }`;

function parseArgs(argv) {
  const o = { server: 'live', batch: 15, delay: 1500, names: false, json: false, curators: false, family: '',
    recentSince: null, recentBefore: null, startOffset: 0, pageSize: 50, maxPages: 5, users: [], onlyActive: false,
    items: [] };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === '--server') o.server = argv[++i];
    else if (a === '--family') o.family = argv[++i];
    else if (a === '--names') o.names = true;
    else if (a === '--json') o.json = true;
    else if (a === '--curators') o.curators = true;
    else if (a === '--user') o.users.push(argv[++i]);
    else if (a === '--only-active') o.onlyActive = true;
    else if (a === '--user-file') {
      const lines = fs.readFileSync(argv[++i], 'utf8').replace(/^\uFEFF/, '').split(/\r?\n/).filter(Boolean);
      const col = lines[0].toLowerCase().split(',').indexOf('orcid');
      const rows = col >= 0 ? lines.slice(1).map(l => l.split(',')[col]) : lines;
      o.users.push(...rows.map(x => (x || '').trim().replace(/^"|"$/g, '')).filter(Boolean));
    }
    else if (a === '--recent-since') o.recentSince = argv[++i];
    else if (a === '--recent-before') o.recentBefore = argv[++i];
    else if (a === '--start-offset') o.startOffset = Math.max(0, Math.floor(+argv[++i]) || 0);
    else if (a === '--batch') o.batch = Math.max(1, Math.min(25, +argv[++i]));
    else if (a === '--delay') o.delay = Math.max(500, +argv[++i]);
    else if (a === '--page-size') o.pageSize = Math.max(1, Math.min(200, +argv[++i]));
    else if (a === '--max-pages') o.maxPages = Math.max(1, +argv[++i]);
    else if (a === '-h' || a === '--help') { console.error(fs.readFileSync(__filename, 'utf8').split('\n').slice(1, 30).join('\n')); process.exit(0); }
    else o.items.push(a);
  }
  if (o.recentSince) {
    if (Number.isNaN(Date.parse(o.recentSince))) { console.error('--recent-since needs an ISO date/time'); process.exit(2); }
  } else if (!o.items.length) { console.error('nothing to look up (use - for stdin)'); process.exit(2); }
  if (o.users.length && !o.recentSince) { console.error('--user works with --recent-since'); process.exit(2); }
  if (o.recentBefore) {
    if (!o.recentSince) { console.error('--recent-before works with --recent-since'); process.exit(2); }
    if (o.users.length) { console.error('--recent-before does not work with --user'); process.exit(2); }
    if (Number.isNaN(Date.parse(o.recentBefore))) { console.error('--recent-before needs an ISO date/time'); process.exit(2); }
  }
  if (o.json && o.names) { console.error('--json works with WFO IDs, not --names'); process.exit(2); }
  return o;
}

const tokenFile = base => path.join(process.env.XDG_CACHE_HOME || path.join(os.homedir(), '.cache'), 'rhakhis',
  new URL(base).host + '.token');

async function fetchToken(base) {
  const html = await (await fetch(base + '/')).text();
  const src = (html.match(/src="(?:\.\/|\/)?(static\/js\/main\.[^"]+\.js)"/) || [])[1];
  if (!src) throw new Error('could not find the app bundle at ' + base);
  const js = await (await fetch(base + '/' + src)).text();
  const token = (js.match(/wfo_access_token:"([0-9a-f]+)"/) || [])[1];
  if (!token) throw new Error('could not find the web-ui token in the app bundle');
  fs.mkdirSync(path.dirname(tokenFile(base)), { recursive: true });
  fs.writeFileSync(tokenFile(base), token, { mode: 0o600 });
  return token;
}

async function getToken(base) {
  try { return fs.readFileSync(tokenFile(base), 'utf8').trim() || fetchToken(base); } catch (e) { return fetchToken(base); }
}

const gqlString = s => JSON.stringify(String(s));   // valid GraphQL string literal
const sleep = ms => new Promise(r => setTimeout(r, ms));
const iso = s => (s == null ? null : new Date(s * 1000).toISOString());

const row = (query, distance, n) => {
  const tp = n.taxonPlacement || {}, acc = tp.acceptedName || {}, par = (tp.parent || {}).acceptedName || {};
  return [query, distance, n.wfo, n.genusString, n.nameString, n.authorsString, n.status, acc.wfo,
    [acc.genusString, acc.nameString].filter(Boolean).join(' '), acc.authorsString, par.nameString,
    (par.rank || {}).name].map(v => v ?? '').join('\t');
};

(async () => {
  const o = parseArgs(process.argv.slice(2));
  const base = (SERVERS[o.server] || o.server).replace(/\/$/, '');
  let token = await getToken(base), refreshed = false, requests = 0;
  const post = async query => {
    for (;;) {
      requests++;
      const res = await fetch(base + '/api/gql.php', { method: 'POST',
        headers: { 'Content-Type': 'application/json', wfo_access_token: token }, body: JSON.stringify({ query }) });
      if (res.status === 403 && !refreshed) { refreshed = true; token = await fetchToken(base); continue; }  // token rotated with a new app release
      if (!res.ok) throw new Error(`HTTP ${res.status} from the server; stopping (do not work around this, see SKILL.md)`);
      const body = await res.json();
      if (body.errors && !body.data) throw new Error(JSON.stringify(body.errors).slice(0, 400));
      return body.data || {};
    }
  };

  // Changes since a cutoff (newest first), paged and capped
  if (o.recentSince) {
    const cutoff = Date.parse(o.recentSince) / 1000, byWfo = new Map();
    // One pass over the changes, optionally restricted to one editor (userId 0 = everyone)
    const pass = async (userId, label, start = 0) => {
      let offset = start, pages = 0, reached = false, n_ = 0;
      while (pages < o.maxPages) {
        const data = await post(`query { getRecentChanges(limit: ${o.pageSize}, offset: ${offset}${userId ? `, userId: ${userId}` : ''}) { ${RECENT_FIELDS} } }`);
        const page = data.getRecentChanges || [];
        pages++;
        for (const n of page) {
          if (n.lastModified < cutoff) { reached = true; break; }
          const tp = n.taxonPlacement || {};
          n_++;
          if (!byWfo.has(n.wfo)) byWfo.set(n.wfo, { wfo: n.wfo, genus: n.genusString, status: n.status, lastModified: iso(n.lastModified),
            acceptedWfo: (tp.acceptedName || {}).wfo ?? null, parentWfo: ((tp.parent || {}).acceptedName || {}).wfo ?? null });
        }
        console.error(`${label} page ${pages}/${o.maxPages}: ${n_} changes so far, oldest ${page.length ? iso(page[page.length - 1].lastModified) : 'n/a'}`);
        if (reached || page.length < o.pageSize) { reached = true; break; }
        offset += o.pageSize;
        await sleep(o.delay);
      }
      return reached;
    };
    let reached = true;
    if (o.users.length) {
      const bare = x => (x || '').replace(/^https?:\/\/orcid\.org\//, '');
      const editors = (await post('query { getPossibleEditors { id orcid } }')).getPossibleEditors || [];
      const ids = [];
      let unknown = 0;
      for (const u of o.users) {
        const id = /^\d+$/.test(u) ? +u : (editors.find(e => bare(e.orcid) === bare(u)) || {}).id;
        if (id === undefined) unknown++; else ids.push(id);
      }
      if (unknown) console.error(`${unknown} of ${o.users.length} listed ORCIDs are not Rhakhis editors; ignored`);
      let todo = ids;
      if (o.onlyActive) {
        const days = Math.ceil((Date.now() / 1000 - cutoff) / 86400) + 1;
        await sleep(o.delay);
        const active = new Set(((await post(`query { getMostActiveUsers(limit: 1000, days: ${days}) { id } }`)).getMostActiveUsers || []).map(u => u.id));
        todo = ids.filter(id => active.has(id));
        console.error(`${todo.length} of ${ids.length} listed editors changed something in the last ${days} days`);
      } else if (ids.length > 10) {
        throw new Error(`${ids.length} editors would take at least ${ids.length} requests; add --only-active or list fewer`);
      }
      for (const [i, id] of todo.entries()) {
        await sleep(o.delay);
        if (!(await pass(id, `editor ${i + 1}/${todo.length}`))) reached = false;
      }
    } else if (o.recentBefore) {
      // Resume: start at the largest offset whose change is newer than `before`, so that no change at or before it
      // is skipped (the list is newest first). Offsets shift as names are edited, so check the expected one first.
      const before = Date.parse(o.recentBefore) / 1000;
      const newer = async offset => {
        const page = (await post(`query { getRecentChanges(limit: 1, offset: ${offset}) { lastModified } }`)).getRecentChanges || [];
        await sleep(o.delay);
        return page.length > 0 && page[0].lastModified > before;
      };
      let start = 0;
      if (o.startOffset > 0) {
        if (await newer(o.startOffset)) {
          start = o.startOffset;
        } else {
          // Largest offset in [0, startOffset) that is still newer; offset 0 counts as newer
          let lo = 0, hi = o.startOffset;
          while (hi - lo > 1) {
            const mid = Math.floor((lo + hi) / 2);
            if (await newer(mid)) lo = mid; else hi = mid;
          }
          start = lo;
        }
      }
      console.error(`resuming at offset ${start} (expected ${o.startOffset}), before ${o.recentBefore}`);
      reached = await pass(0, 'page', start);
    } else {
      reached = await pass(0, 'page');
    }
    const out = [...byWfo.values()].sort((a, b) => (a.lastModified < b.lastModified ? 1 : -1));
    console.error(`${requests} requests to ${base}`);
    process.stdout.write(JSON.stringify(out) + '\n');
    if (!reached) { console.error(`WARNING: stopped at --max-pages ${o.maxPages} before reaching ${o.recentSince}; rerun with a larger --max-pages for the full window`); process.exitCode = 3; }
    return;
  }

  let items = o.items;
  if (items.length === 1 && items[0] === '-') {
    items = fs.readFileSync(0, 'utf8').split('\n').map(l => (o.names ? l : l.split('\t')[0]).trim());
  }
  items = [...new Set(items.filter(Boolean))];
  if (!o.names) {
    const bad = items.filter(x => !/^wfo-\d{10}$/.test(x));
    if (bad.length) throw new Error('not WFO IDs (use --names for names): ' + bad.slice(0, 5).join(', '));
  }

  if (o.curators) {
    const res = [];
    for (let i = 0; i < items.length; i += o.batch) {
      const chunk = items.slice(i, i + o.batch);
      const data = await post('query { ' + chunk.map((x, j) => `a${j}: getNameForWfoId(id: ${gqlString(x)}) { curators { id orcid } }`).join(' ') + ' }');
      chunk.forEach((x, j) => res.push({ query: x, curators: ((data['a' + j] || {}).curators || []) }));
      if (i + o.batch < items.length) await sleep(o.delay);
    }
    console.error(`${requests} requests to ${base}`);
    process.stdout.write(JSON.stringify(res) + '\n');
    return;
  }

  const out = [COLS.join('\t')], records = [];
  for (let i = 0; i < items.length; i += o.batch) {
    const chunk = items.slice(i, i + o.batch);
    const query = 'query { ' + chunk.map((x, j) => o.names
      ? `a${j}: getNamesByDarwinCoreMatch(scientificName: ${gqlString(x)}, family: ${gqlString(o.family)}) { distances names { ${NAME_FIELDS} } }`
      : `a${j}: getNameForWfoId(id: ${gqlString(x)}) { ${o.json ? FULL_FIELDS : NAME_FIELDS} }`).join(' ') + ' }';
    const data = await post(query);
    chunk.forEach((x, j) => {
      const r = data['a' + j];
      if (o.json) { records.push(r ? { query: x, ...r } : { query: x, wfo: null }); return; }
      if (o.names) {
        const names = (r && r.names) || [];
        if (!names.length) out.push([x, '', '', '', '', '', 'NOT_FOUND', '', '', '', '', ''].join('\t'));
        names.forEach((n, k) => out.push(row(x, r.distances[k], n)));
      } else if (!r) out.push([x, '', x, '', '', '', 'NOT_FOUND', '', '', '', '', ''].join('\t'));
      else out.push(row(x, '', r));
    });
    console.error(`batch ${i / o.batch + 1}/${Math.ceil(items.length / o.batch)} ok`);
    if (i + o.batch < items.length) await sleep(o.delay);
  }
  console.error(`${requests} requests to ${base}`);
  process.stdout.write(o.json ? JSON.stringify(records) + '\n' : out.join('\n') + '\n');
})().catch(e => { console.error('ERROR:', e.message); process.exit(1); });
