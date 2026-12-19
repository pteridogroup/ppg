---
name: rhakhis-patch
description: Explain, preview, debug or change the Rhakhis "patch" step of the ppg targets pipeline, which carries live Rhakhis edits that the lagging _uber.zip export lacks into data/ppg.csv (add/modify/drop rows, recorded in data/rhakhis_patch/). Use when the user has edited Rhakhis and wants the data updated before the next export, when the pipeline fails on an export error already fixed in live Rhakhis, or when a patch row or review.csv entry needs explaining. Read-only toward Rhakhis.
user-invocable: true
---

# rhakhis-patch: live Rhakhis edits in the PPG pipeline

The pipeline downloads `https://rhakhis-live.rbge.info/api/downloads/dwc/_uber.zip`
(target `wfo_backbone_zip`). That export is regenerated only every several
days, and nobody here controls when. So on every run the pipeline also asks
live Rhakhis (read-only) which names changed since just before the export was
made, fetches their current state, and applies the differences as a patch
before validation. When the export catches up, the patch empties by itself.

## Rules

- **Read-only toward Rhakhis.** Queries go through the `rhakhis` skill
  (`.claude/skills/rhakhis/`). Read its hard rules (no mutations, no login or
  tokens, be gentle, ask before large pulls, don't work around blocking)
  before changing what the pipeline queries. Writing to Rhakhis is the user's
  job.
- **Fail loudly, no fallbacks** (memory `ppg-data-errors-fail-loudly`). If
  Rhakhis can't be reached, the lookup fails, or the list of recent changes is
  cut off by `max_pages`, the pipeline stops with an error. Don't change that
  into "skip the patch". Raise `max_pages` only with the user's OK.
- **The patch only mirrors live Rhakhis.** Never hand-edit patch rows or add
  rows that aren't in Rhakhis. To fix data, fix Rhakhis.
- **Don't commit** unless the user asks. A full `tar_make()` commits and
  pushes (`last_commit` target); to update the data locally without that, run
  `targets::tar_make(names = c(ppg_csv, ppg_md, rhakhis_patch_files))` in
  tmux (per the user's global rules).

## How it works

Targets in `_targets.R`:

| Target | What it does |
|---|---|
| `ppg_export` | `fix_export_errors(tidy_ppg(ppg_raw))`: the tidied export with known export errors corrected (see "Export fixes" below) |
| `rhakhis_patch` | `make_rhakhis_patch(ppg_export)`, cue always. Lists recent Rhakhis edits, keeps those in PPG's scope, fetches them plus 1-hop neighbours (synonyms, children, accepted name, parent), diffs against the export |
| `rhakhis_patch_files` | Writes `data/rhakhis_patch/{patch,changes,review}.csv`; warns if `review.csv` has rows. Watched by `check_git_status()`, so CI commits them with the data |
| `ppg` | `clean_ppg(ppg_export, patch = rhakhis_patch$patch)`: `apply_ppg_patch()`, then `check_self_accepted()` and `validate_ppg()` |

Code: `R/functions_patch.R` (`list_recent_rhakhis_changes()`,
`make_rhakhis_patch()`, `build_ppg_patch()`, `rhakhis_to_ppg_row()`,
`apply_ppg_patch()`, `write_rhakhis_patch()`); `tidy_ppg()`,
`export_fixes`, `fix_export_errors()`, `validate_ppg()`, `clean_ppg()` in
`R/functions.R`.

## Export fixes (records the export gets wrong)

The patch only fetches *recently edited* records, so it can't fix a record
that live Rhakhis has right but the export keeps getting wrong (e.g.
Matoniales, `wfo-9000000318`, exported as a synonym of itself). For those,
add rows to `export_fixes` in `R/functions.R`, but only when the user asks,
and only after checking the record in live Rhakhis (`rhakhis-lookup`). The
`fixed_value` must be the live Rhakhis value, never a guess. Each fix gives
the wrong `export_value` too. `fix_export_errors()` applies a taxon's fixes
only while the export still has exactly those wrong values, and otherwise
warns that the fix looks out of date. When that warning appears, check the
export and remove the rows. Tell the user to report each such record to the
Rhakhis maintainers.

Details worth knowing:
- **Window:** edits since the start (UTC) of the export's latest `modified`
  date (`margin_days` = 0; `lookback_days` can widen it). The export holds
  every edit up to when it was made, which is no earlier than that date.
  Large batch edits anywhere in WFO (e.g. 1000+ on 2026-11-26 within a
  minute, 10,000+ on 2026-12-03) fill the request cap quickly, which is
  why the window is no wider. The list covers all of WFO, about 150
  changes a day at 50 per request (measured 2026-11-29), so each day of
  window costs about 3 requests. Hitting `max_pages` stops the run with an
  error, by design. The cap is 400 (raised from 20 to 40, to 200,
  then to 400, with the user's OK, in December 2026); don't raise it
  without the user's OK.
- **Cache of the change list:** `list_recent_rhakhis_changes(cache_file =)`
  keeps the unfiltered list in `.cache/rhakhis/recent_changes.rds`
  (gitignored; CI restores and saves it with actions/cache), with
  `covered_from`, the time back to which it is complete. A run requests
  only changes since a day before the newest cached one (about 3-5
  requests) and merges them in. If a run is cut off by `max_pages` (e.g. a
  bulk edit of thousands of names elsewhere in WFO), it saves what it got
  before failing, and the next run resumes the listing below that point
  (lookup.js `--recent-before` / `--start-offset`) within what is left of
  `max_pages`, so a backlog is cleared over a few runs instead of needing a
  higher cap. The build stays red until the list reaches the window start.
  The cache never changes the result: a missing, unreadable or other-server
  cache means the whole window is requested.
- **Scope:** an edited name is in scope if its ID, genus, accepted name or
  parent is in the export. A *new* name is added only if its parent or
  accepted name is in PPG; others go to `review.csv` and are left out.
- **Mapping:** Rhakhis `deprecated` becomes `drop`. No taxon placement
  becomes `unchecked`. Nomenclatural statuses not known to the export go to
  `review.csv` and keep the export value. Existing rows keep the export's
  `namePublishedIn` and `created`.
- **Patch output files:** `patch.csv` has `op` (add/modify/drop) plus the PPG
  columns (the full live state of each record). `changes.csv` has one row per
  changed field (`export` vs `rhakhis`), which is the one to read.
- dwctaxon must be attached (it is, in `R/packages.R`), and the version
  should match `renv.lock` (2.0.4); 2.0.3 warns about unknown options.
- Needs Node >= 18 (present on GitHub's ubuntu runners) or Docker; see the
  `rhakhis` skill.

## Previewing without the pipeline

```
Rscript .claude/skills/rhakhis-patch/scripts/ppg_rhakhis_patch.R --dry-run
Rscript .claude/skills/rhakhis-patch/scripts/ppg_rhakhis_patch.R
```

It reads `_targets/user/_uber.zip`, so download a current export first (run
the `wfo_backbone_zip` target in tmux, as it is large). `--dry-run` lists the
edits in scope only. Without it, the script writes the patch files to a
temporary directory, prints `changes.csv`, and checks that the patched table
validates. Options are in the script header.

## When the user reports edits in Rhakhis

1. Ask (or check) which taxa they changed. After a run, confirm each appears
   in `data/rhakhis_patch/changes.csv` with the expected new state. A live
   check is `.claude/skills/rhakhis/scripts/rhakhis-lookup <wfo-id>`.
2. If an edit is missing, the usual causes are: the edit predates the window
   (the export may already include it; compare `data/ppg.csv`), or the name
   is out of scope (see "Scope" above).
3. Report `review.csv` entries to the user; don't resolve them in code.
