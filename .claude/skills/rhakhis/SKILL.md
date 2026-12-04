---
name: rhakhis
description: Look up the current status of plant names (accepted/synonym, accepted name, parent, authority) in live Rhakhis, the WFO/PPG taxonomic editing database, by WFO ID or by name. Use when checking whether a PPG curation change has landed, or when the ppg GitHub csv may be behind the database. Read-only, no login.
---

# Rhakhis read-only lookups

Rhakhis (https://rhakhis-live.rbge.info) is where PPG/WFO taxonomy is edited. The `ppg`
GitHub csv and the WFO Plant List are snapshots (the csv lags by up to about a week; the
Plant List is biannual), and Rhakhis has no live export. Its GraphQL API, however, is
documented as the interface between the web app and the backend, and is open to read.

Sources (read these before extending the skill):
- Technical manual: https://github.com/worldflora/wfo-docs (`docs/manual/rhakhis.md`)
- Backend and schema: https://github.com/worldflora/wfo-backbone-management (`www/gql.php`
  defines the queries and has an "How authentication works" comment)
- API URL: https://rhakhis-live.rbge.info/api/gql.php (the manual suggests browsing the schema
  with a GraphQL client such as Altair)

## Rules (hard)

- **Read-only.** Send GraphQL queries only. Never send mutations, never log in, never ask the
  user for their ORCID password, cookies or personal `wfo_access_token` (that token carries
  their edit rights). Writing to Rhakhis is the user's job, in the UI.
- **Be gentle.** Batched queries (default 15 items per request, 1.5 s pause between
  requests). Look up only what the question needs; save results to a file and reuse them
  instead of re-querying. `--names` is heavier on the server than IDs (it fuzzy-matches), so
  prefer IDs when the user has them (PPG csv `taxonID` is the WFO ID).
- **Large pulls need the user's go-ahead.** `--recent-since` is capped at `--max-pages 5` (about
  250 changes) by default and exits with status 3 and a warning when the cap is hit before the
  cutoff. Raise the cap, or run a full-family sweep (about 120 requests), only after the user
  says so. Develop and test against `--server test` with tiny windows. Check the pull's request
  count (printed on stderr) against what the user agreed to.
- **Restrict to editors with `--user`.** `--recent-since ... --user ORCID` (repeatable) lists only
  that editor's changes, so a window needs far fewer pages (`--max-pages` counts per user). An
  ORCID is resolved to the database id with one `getPossibleEditors { id orcid }` request; names
  are not requested or stored. `--user-file F` reads ORCIDs from a csv's `orcid` column (keep such
  a file out of the repo; the script never prints it), and `--only-active` skips listed editors
  with no changes in the window (one extra `getMostActiveUsers` request), which is needed for
  more than 10 editors. The result misses edits by anyone not listed: say so wherever the
  output is used.
- **Do not work around blocking.** If the server returns 403 or similar after the one
  automatic token refresh, stop and tell the user. Do not change User-Agent or other headers,
  and do not retry in a loop. Ask the Rhakhis team (Alan Elliott, RBGE; Roger Hyam for the
  software) about access and rate limits. The docs say nothing about rate limits.
- **Live for reads, test for experiments.** https://rhakhis-test.rbge.info is a copy of live
  synced nightly (time unknown), so it can be up to a day behind and its edits are wiped.
  Use `--server test` only to try the tooling or for edits the user makes by hand.

## Usage

```bash
scripts/rhakhis-lookup wfo-0001226953 wfo-0001116511             # by WFO ID
cut -f1 ids.tsv | scripts/rhakhis-lookup - > live.tsv            # IDs from stdin
scripts/rhakhis-lookup --names --family Hymenophyllaceae "Crepidomanes minutum"   # by name
scripts/rhakhis-lookup --json wfo-0001226953 > rec.json          # full records (JSON), for rebuilding csv rows
scripts/rhakhis-lookup --recent-since 2026-10-15T00:00:00Z --max-pages 10 > changes.json   # who changed lately
```

Output TSV columns: `query distance wfo genus name authors status accepted_wfo accepted_name
accepted_authors parent parent_rank`. `NOT_FOUND` in `status` means no match.

- **Accepted vs synonym:** a row is an accepted taxon when `status` is `valid` and
  `accepted_wfo` equals `wfo`. A synonym has another `accepted_wfo` and `accepted_name`.
  Other statuses seen: `orthovar`, `unchecked`, `deprecated`, `unknown`.
- **`parent`:** the parent taxon's name; for a species it is a genus or an infrageneric taxon
  (use the csv for the full hierarchy).
- **`--names`:** give the name without authors ("Genus epithet"). It returns every match,
  including homonyms and duplicate records, one row each. `distance` is Rhakhis's own:
  0 perfect and unambiguous; 1 perfect name but homonyms with different authors; 2 imperfect,
  usually differing author strings (always the case here, since no author is sent); 3
  approximate. Check the result is the name you meant. `--family` is only a hint.
- **Compare with a PPG csv:** join `wfo` = `taxonID`.
- **`--json`:** one object per ID with `status` (the name's nomenclatural status), `rank` (the
  name's own rank), `fullNameString` (HTML, strip the tags), `authorsString`, `citationMicro`,
  `year`, `lastModified` (Unix seconds) and `taxonPlacement` (`isHybrid`, the placement's `rank`,
  `acceptedName.wfo`, `parent.acceptedName.wfo`). A name with no `taxonPlacement` is unplaced
  (`unchecked` in PPG); its accepted name is itself when `acceptedName.wfo` equals `wfo`. The
  curator's name (`lastEditor`) is deliberately not requested.
- **`--recent-since`:** JSON array of `{wfo, genus, status, lastModified, acceptedWfo, parentWfo}`
  for names changed since the cutoff, newest first, across all of WFO (filter locally). The
  rate varies a lot (about 13 changes per day on one sandbox sample, about 200 per day during
  a large batch edit).
- **`--recent-before ISO` (with `--recent-since`, not `--user`):** resume a cut-off listing.
  Paging starts just above the first change at or before that time rather than at the newest
  change. `--start-offset N` gives the expected position (e.g. the number of names changed after
  that time). It is checked with one single-change request, and if it is past the point, the
  start is found by bisection (about 15 single-change requests for an offset of 20,000; these
  don't count toward `--max-pages`). Used by the ppg pipeline's change-list cache (see the
  `rhakhis-patch` skill).

## How it works

Rhakhis's web app is a React app that posts GraphQL to `/api/gql.php`, with the header
`wfo_access_token`. Per the backend source, the app uses a well-known token belonging to a
special "web-ui" user "with few powers" (read access; `canEdit` is false); people who log
in with ORCID are swapped to their own user. The script fetches the app's HTML and JavaScript
bundle, reads that web-ui token, caches it in `~/.cache/rhakhis/<host>.token`, and sends batched
queries (one aliased `getNameForWfoId` or `getNamesByDarwinCoreMatch` per item). If the server
answers 403 once, it re-reads the token (it can change with a new app release) and tries once more.
No browser is needed. Other queries exist (`getNamesByStringMatch`, `getNamesByAlphaMatch`,
`getDownloads`, ...); see `www/gql.php`.

A different client (Python urllib, with the same token) once got 403 for reasons the docs
don't explain. Node's built-in `fetch` works. Do not probe the difference.

## Running it in a container

The code only needs Node >= 18 and outbound HTTPS; it writes only the cached token.

- **Dev container with Node >= 18:** run `scripts/rhakhis-lookup` directly (tested). No
  install step, no root, no npm packages.
- **Docker:** `scripts/rhakhis-docker <same arguments>` builds `scripts/Dockerfile` (a
  `node:20-slim` image with just `lookup.js`) on first use, mounts nothing, and prints the TSV.
  The Dockerfile and wrapper are untested as written because they were developed inside a
  container without Docker; the code they run is the tested `lookup.js`.

Tip: don't `pkill -f lookup.js` from a shell command that itself contains that string; it
kills the shell.
