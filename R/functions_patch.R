# Functions for the `rhakhis-patch` skill (.claude/skills/rhakhis-patch).
# The generator (scripts/ppg_rhakhis_patch.R) compares the tidied Rhakhis
# export with live Rhakhis and writes a patch; apply_ppg_patch() (at the end of
# this file) applies it. Rhakhis records come from
# .claude/skills/rhakhis/scripts/lookup.js (--json).

# Nomenclatural statuses that PPG's export passes through (lower-cased).
# Statuses seen to be exported as NA: "unknown", "later homonym", "isonym"
# and "orthovar" (the last two checked against the export of 2026-11-28; how
# they should be exported is an open question, pteridogroup/ppg#171, so update
# this if the export changes). Any other status is flagged for review rather
# than guessed
ppg_nom_status_pass <- c(
  "valid", "illegitimate", "invalid", "superfluous", "conserved", "rejected"
)
ppg_nom_status_na <- c("unknown", "later homonym", "isonym", "orthovar")

# Columns of a Rhakhis-derived row compared with the export row
ppg_compare_cols <- c(
  "scientificName", "scientificNameAuthorship", "taxonRank",
  "parentNameUsageID", "nomenclaturalStatus", "taxonomicStatus",
  "acceptedNameUsageID"
)

strip_html <- function(x) {
  x |>
    stringr::str_remove_all("<[^>]+>") |>
    stringr::str_squish()
}

#' Rebuild a PPG csv row from a Rhakhis record
#'
#' @param rec One record from `lookup.js --json` (a list, as read with
#'   `jsonlite::fromJSON(simplifyVector = FALSE)`).
#' @param export_row One-row tibble: the same taxonID in the tidied export,
#'   or NULL for a name that is new.
#'
#' @return One-row tibble with the PPG columns plus `review` (NA, or a note
#'   on something that needs a human look) and `rhakhis_status` (the name's
#'   status in Rhakhis).
rhakhis_to_ppg_row <- function(rec, export_row = NULL) {
  val <- function(x) {
    if (is.null(x) || identical(as.character(x), "")) NA_character_ else as.character(x)
  }
  review <- character()
  tp <- rec$taxonPlacement
  wfo <- rec$wfo

  # Name string: Rhakhis gives HTML, and the hybrid sign is a flag on the taxon
  # (placement), not on the name. A synonym's placement is its accepted
  # taxon, so the flag only applies to the taxon's own accepted name; the
  # export likewise writes synonyms of hybrids without the sign
  name <- strip_html(rec$fullNameString)
  is_taxon_name <- identical(val(tp$acceptedName$wfo), val(wfo))
  if (isTRUE(tp$isHybrid) && is_taxon_name) {
    if (identical(rec$rank$name, "species")) {
      name <- stringr::str_replace(name, "^(\\S+) ", "\\1 × ")
    } else {
      review <- c(review, "hybrid below species rank: check scientificName")
    }
  }

  # Taxonomic status follows the placement
  if (is.null(tp)) {
    tax_status <- "unchecked"
    accepted_id <- NA_character_
    parent_id <- NA_character_
  } else {
    acc <- val(tp$acceptedName$wfo)
    is_accepted <- identical(acc, wfo)
    tax_status <- if (is_accepted) "accepted" else "synonym"
    accepted_id <- if (is_accepted) NA_character_ else acc
    parent_id <- if (is_accepted) val(tp$parent$acceptedName$wfo) else NA_character_
  }

  # Nomenclatural status: pass known values, NA for the ones PPG exports as NA
  nom <- stringr::str_to_lower(val(rec$status))
  if (is.na(nom) || nom %in% ppg_nom_status_na) {
    nom_out <- NA_character_
  } else if (nom %in% ppg_nom_status_pass) {
    nom_out <- nom
  } else {
    # Unknown mapping: keep the export value (NA for a new name) and flag it
    nom_out <- if (is.null(export_row)) NA_character_ else export_row$nomenclaturalStatus
    review <- c(review, paste0("Rhakhis status '", nom, "' (export mapping unknown)"))
  }

  modified <- as.Date(as.POSIXct(rec$lastModified, origin = "1970-01-01", tz = "UTC"))
  out <- tibble::tibble(
    taxonID = wfo,
    scientificName = name,
    scientificNameAuthorship = val(rec$authorsString),
    taxonRank = val(rec$rank$name),
    parentNameUsageID = parent_id,
    nomenclaturalStatus = nom_out,
    # Existing rows keep their citation; new rows take Rhakhis' (which
    # already includes the year, as in the csv)
    namePublishedIn = if (is.null(export_row)) val(rec$citationMicro) else export_row$namePublishedIn,
    taxonomicStatus = tax_status,
    acceptedNameUsageID = accepted_id,
    created = if (is.null(export_row)) modified else export_row$created,
    modified = modified
  )
  out$review <- if (length(review)) paste(review, collapse = "; ") else NA_character_
  out$rhakhis_status <- val(rec$status)
  out
}

#' Fields that differ between a export row and its Rhakhis-derived row
#'
#' @return Tibble with taxonID, scientificName, field, export, rhakhis (zero
#'   rows if nothing differs).
diff_ppg_row <- function(export_row, new_row) {
  purrr::map(ppg_compare_cols, function(col) {
    a <- as.character(export_row[[col]])
    b <- as.character(new_row[[col]])
    if (identical(a, b)) {
      return(NULL)
    }
    tibble::tibble(
      taxonID = new_row$taxonID,
      scientificName = export_row$scientificName,
      field = col, export = a, rhakhis = b
    )
  }) |>
    dplyr::bind_rows()
}

#' Build the patch from Rhakhis records
#'
#' @param ppg_export Tidied PPG export (tidy_ppg()).
#' @param records List of Rhakhis records (`lookup.js --json`, each with
#'   `query` and `wfo`; `wfo` is NULL for an ID Rhakhis does not know).
#'
#' @return List: `patch` (op + PPG columns), `changes` (one row per changed
#'   field, or per new/dropped/unresolved record), and `review` (records
#'   needing a human look, not in the patch).
build_ppg_patch <- function(ppg_export, records) {
  patch <- list()
  changes <- list()
  review <- list()
  for (rec in records) {
    id <- rec$query
    export_row <- ppg_export[ppg_export$taxonID == id, ]
    in_export <- nrow(export_row) == 1
    if (is.null(rec$wfo)) {
      review[[length(review) + 1]] <- tibble::tibble(
        taxonID = id, scientificName = export_row$scientificName[1],
        note = "ID not found in Rhakhis"
      )
      next
    }
    if (identical(rec$status, "deprecated")) {
      if (in_export) {
        patch[[length(patch) + 1]] <- dplyr::mutate(export_row, op = "drop")
        changes[[length(changes) + 1]] <- tibble::tibble(
          taxonID = id, scientificName = export_row$scientificName,
          field = "(record)", export = "present", rhakhis = "deprecated: dropped"
        )
      }
      next
    }
    new_row <- rhakhis_to_ppg_row(rec, if (in_export) export_row else NULL)
    if (!is.na(new_row$review)) {
      review[[length(review) + 1]] <- tibble::tibble(
        taxonID = id, scientificName = new_row$scientificName, note = new_row$review
      )
    }
    if (in_export) {
      d <- diff_ppg_row(export_row, new_row)
      if (nrow(d) == 0) next
      changes[[length(changes) + 1]] <- d
      patch[[length(patch) + 1]] <- dplyr::mutate(new_row, op = "modify")
    } else {
      changes[[length(changes) + 1]] <- tibble::tibble(
        taxonID = id, scientificName = new_row$scientificName,
        field = "(record)", export = "absent",
        rhakhis = paste(new_row$taxonomicStatus, new_row$scientificNameAuthorship)
      )
      patch[[length(patch) + 1]] <- dplyr::mutate(new_row, op = "add")
    }
  }
  patch_cols <- c("op", names(ppg_export))
  empty <- function(cols) {
    tibble::as_tibble(stats::setNames(rep(list(character()), length(cols)), cols))
  }
  patch <- dplyr::bind_rows(
    c(list(dplyr::mutate(ppg_export[0, ], op = character())), patch)
  ) |>
    dplyr::select(dplyr::all_of(patch_cols))
  # A new name is added only if it hangs off PPG (its parent or accepted name
  # is in the table or is added too). Others (e.g. a non-fern homonym of a
  # fern genus, or an unplaced name) are left out and listed for review
  known <- c(ppg_export$taxonID, patch$taxonID[patch$op == "add"])
  unlinked <- patch$op == "add" &
    !(patch$parentNameUsageID %in% known) &
    !(patch$acceptedNameUsageID %in% known)
  if (any(unlinked)) {
    review[[length(review) + 1]] <- tibble::tibble(
      taxonID = patch$taxonID[unlinked],
      scientificName = patch$scientificName[unlinked],
      note = "new in Rhakhis but not linked to PPG (no parent or accepted name in it): not added"
    )
    patch <- patch[!unlinked, ]
  }
  list(
    patch = patch,
    changes = dplyr::bind_rows(
      c(list(empty(c("taxonID", "scientificName", "field", "export", "rhakhis"))), changes)
    ),
    review = dplyr::bind_rows(
      c(list(empty(c("taxonID", "scientificName", "note"))), review)
    )
  )
}

#' Apply a Rhakhis patch to the PPG table
#'
#' The Rhakhis export (_uber.zip) lags live Rhakhis, where PPG is edited, by
#' days. `.claude/skills/rhakhis-patch/scripts/ppg_rhakhis_patch.R` compares the
#' tidied export with live Rhakhis and writes the differences to
#' `data/rhakhis_patch/patch.csv`; this function applies them with dwctaxon so
#' that the table matches Rhakhis as of the patch date. See the `rhakhis-patch`
#' skill.
#'
#' The patch holds the explicit Rhakhis state of every changed record
#' (including records changed only because a neighbour was), so dwctaxon's own
#' cascades (remapping synonyms and children, re-stamping `modified`) are
#' switched off. Adds are applied first, then modifications, then drops, and
#' the result is validated with the settings PPG uses for its own table.
#'
#' @param ppg PPG table the patch was made against (tidied export).
#' @param patch Tibble with `op` ("add", "modify", "drop"), `taxonID`, and
#'   the PPG columns to set (all PPG columns for "add" and "modify").
#'
#' @return The patched PPG table, in the column order of `ppg`.
apply_ppg_patch <- function(ppg, patch) {
  assertthat::assert_that(
    all(c("op", "taxonID") %in% names(patch)),
    all(patch$op %in% c("add", "modify", "drop")),
    !anyDuplicated(patch$taxonID),
    msg = "`patch` needs columns op (add/modify/drop) and unique taxonID"
  )
  if (nrow(patch) == 0) {
    return(ppg)
  }
  known <- patch$taxonID %in% ppg$taxonID
  assertthat::assert_that(
    all(known[patch$op %in% c("modify", "drop")]),
    msg = paste(
      "Patch modifies or drops taxonIDs not in the PPG table:",
      paste(patch$taxonID[patch$op != "add" & !known], collapse = ", ")
    )
  )
  assertthat::assert_that(
    !any(known[patch$op == "add"]),
    msg = paste(
      "Patch adds taxonIDs already in the PPG table:",
      paste(patch$taxonID[patch$op == "add" & known], collapse = ", ")
    )
  )
  cols <- names(ppg)
  # The patch comes from a csv: give its columns the types of the PPG table
  for (col in intersect(cols, names(patch))) {
    patch[[col]] <- if (inherits(ppg[[col]], "Date")) {
      as.Date(patch[[col]])
    } else {
      as.character(patch[[col]])
    }
  }
  edit_opts <- list(
    clear_usage_id = FALSE, clear_usage_name = FALSE, fill_usage_name = FALSE,
    remap_names = FALSE, remap_parent = FALSE, stamp_modified = FALSE,
    extra_cols = "created", quiet = TRUE
  )
  # Validate once at the end: intermediate states (e.g. a synonym whose
  # accepted name is edited later in the patch) need not be valid
  checks_off <- list(
    check_taxon_id = FALSE, check_tax_status = FALSE,
    check_mapping_accepted = FALSE, check_mapping_parent = FALSE,
    check_mapping_accepted_status = FALSE, check_mapping_original = FALSE,
    check_sci_name = FALSE, check_col_names = FALSE
  )
  old_opts <- do.call(dwctaxon::dct_options, c(edit_opts, checks_off))
  on.exit(do.call(dwctaxon::dct_options, old_opts), add = TRUE)

  out <- ppg
  for (i in which(patch$op == "add")) {
    out <- dwctaxon::dct_add_row(
      out,
      new_dat = dplyr::select(patch[i, ], dplyr::all_of(cols)),
      fill_taxon_id = FALSE, fill_usage_id = FALSE
    )
  }
  for (i in which(patch$op == "modify")) {
    new <- as.list(patch[i, setdiff(cols, "taxonID")])
    out <- do.call(
      dwctaxon::dct_modify_row,
      c(list(tax_dat = out, taxonID = patch$taxonID[i]), new)
    )
    # dct_modify_row() leaves a field alone when given NA, but the patch row is
    # the full new state, so an NA in it means "clear this field"
    row <- match(patch$taxonID[i], out$taxonID)
    for (col in names(new)[is.na(new)]) {
      out[[col]][row] <- NA
    }
  }
  for (id in patch$taxonID[patch$op == "drop"]) {
    out <- dwctaxon::dct_drop_row(out, taxonID = id)
  }
  out <- dplyr::select(out, dplyr::all_of(cols))

  # Same settings PPG uses for its own table (validate_ppg())
  validate_ppg(out)
}

#' List the records that changed in Rhakhis recently
#'
#' Queries live Rhakhis (read-only, through the `rhakhis` skill's lookup.js)
#' for names changed since just before the export was made, across all of WFO,
#' and keeps those that belong to the PPG table, or that point at it.
#'
#' @param ppg_export Tidied PPG export (tidy_ppg()).
#' @param margin_days The window starts this many days before the start (UTC)
#'   of the export's latest `modified` date. The export holds all edits up to
#'   the time it was made, which is no earlier than that date, so 0 is enough
#'   (`modified` is the Rhakhis edit date: e.g. Matoniales, fixed 2026-11-21,
#'   has that date). A larger margin re-lists edits the export already has.
#' @param lookback_days Optional: widen the window to at least this many days
#'   ago. `NULL` (default) for no minimum. The list covers all of WFO (about
#'   150 changes a day, 50 per request), so a wide window costs many requests.
#' @param max_pages Cap on requests for the list per run (50 changes each).
#'   Reaching it before the window start is an error, as the list would be
#'   incomplete (with `cache_file`, the progress is saved first).
#' @param server "live" or "test".
#' @param users_file Optional csv with an `orcid` column: list only these
#'   editors' changes (misses everyone else's). The cache is not used.
#' @param cache_file Optional path of an `.rds` cache of the (unfiltered)
#'   list, which saves most requests. It records how far back the list is
#'   complete (`covered_from`). A run then requests the changes since a day
#'   before the newest cached one, and, if the cached list does not yet reach
#'   the window start (an earlier run was cut off by `max_pages`), resumes the
#'   listing where that run stopped, within what is left of `max_pages`. A
#'   missing, unreadable or other-server cache means the whole window is
#'   requested. The cache never changes the result, only the requests.
#'
#' @return Tibble: wfo, genus, lastModified, acceptedWfo, parentWfo.
list_recent_rhakhis_changes <- function(
  ppg_export, margin_days = 0, lookback_days = NULL, max_pages = 200,
  server = "live", users_file = NULL, cache_file = NULL
) {
  export_date <- max(as.Date(ppg_export$modified), na.rm = TRUE)
  since_time <- as.POSIXct(export_date - margin_days, tz = "UTC")
  if (!is.null(lookback_days)) {
    since_time <- min(since_time, Sys.time() - lookback_days * 86400)
  }
  since <- format_rhakhis_time(since_time)
  message(
    "Export's latest modified date: ", export_date,
    "; listing Rhakhis edits since ", since
  )
  page_size <- 50

  if (!is.null(users_file)) {
    res <- fetch_recent_changes(
      server, since, max_pages,
      c("--user-file", users_file, "--only-active")
    )
    if (!res$complete) stop_cut_off(max_pages, since, saved = FALSE)
    return(filter_recent_to_ppg(res$changes, ppg_export))
  }

  cached <- if (!is.null(cache_file)) read_recent_cache(cache_file, server)
  pages_left <- max_pages
  if (is.null(cached)) {
    res <- fetch_recent_changes(server, since, pages_left)
    pages_left <- 0
    changes <- res$changes
    covered_from <- if (res$complete) since_time else oldest_change(changes)
  } else {
    # 1. Changes since the cache was made (one day of overlap)
    changes <- cached$changes
    covered_from <- cached$covered_from
    newest <- if (nrow(changes) > 0) {
      max(parse_rhakhis_time(changes$lastModified))
    } else {
      since_time
    }
    fetch_since <- format_rhakhis_time(max(since_time, newest - 86400))
    message(
      "Using the cache of the Rhakhis change list (", nrow(changes),
      " changes, complete back to ", format_rhakhis_time(covered_from),
      "); requesting changes since ", fetch_since
    )
    res <- fetch_recent_changes(server, fetch_since, pages_left)
    if (res$complete) {
      pages_left <- pages_left - ceiling((nrow(res$changes) + 1) / page_size)
      changes <- merge_recent_changes(res$changes, changes)
    } else {
      # Cut off before reaching the cached changes: the gap can't be resumed,
      # so start again from this listing
      pages_left <- 0
      changes <- res$changes
      covered_from <- oldest_change(changes)
    }
  }

  # 2. Resume a listing that does not yet reach the window start
  if (covered_from > since_time && pages_left > 0) {
    # The cut-off change's place in the list: the number of names changed
    # after it (lookup.js checks it, and searches if it has moved)
    start_offset <- sum(parse_rhakhis_time(changes$lastModified) > covered_from)
    message(
      "Resuming the listing before ", format_rhakhis_time(covered_from),
      " (about ", start_offset, " changes down the list)"
    )
    res <- fetch_recent_changes(
      server, since, pages_left,
      c("--recent-before", format_rhakhis_time(covered_from),
        "--start-offset", start_offset)
    )
    changes <- merge_recent_changes(changes, res$changes)
    covered_from <- if (res$complete) {
      since_time
    } else {
      min(covered_from, oldest_change(res$changes))
    }
  }

  complete <- covered_from <= since_time
  if (complete) covered_from <- since_time
  if (nrow(changes) > 0) {
    changes <- dplyr::filter(
      changes, parse_rhakhis_time(lastModified) >= since_time
    )
  }
  if (!is.null(cache_file)) {
    fs::dir_create(fs::path_dir(cache_file))
    saveRDS(
      list(server = server, covered_from = covered_from, changes = changes),
      cache_file
    )
  }
  if (!complete) {
    stop_cut_off(
      max_pages, since, saved = !is.null(cache_file),
      reached = format_rhakhis_time(covered_from)
    )
  }
  filter_recent_to_ppg(changes, ppg_export)
}

# Run one --recent-since listing. `complete` is FALSE if it was cut off by
# max_pages before reaching `since`.
fetch_recent_changes <- function(server, since, max_pages, extra = NULL) {
  res <- run_rhakhis_lookup(c(
    "--server", server, "--recent-since", since,
    "--max-pages", max_pages, extra
  ))
  list(changes = recent_to_tibble(res$json), complete = res$status != 3)
}

recent_to_tibble <- function(json) {
  out <- purrr::map_dfr(json, function(x) {
    # JSON null (no accepted name or parent) comes through as NULL
    tibble::tibble(
      wfo = x$wfo, genus = x$genus %||% NA_character_,
      lastModified = x$lastModified,
      acceptedWfo = x$acceptedWfo %||% NA_character_,
      parentWfo = x$parentWfo %||% NA_character_
    )
  })
  if (nrow(out) == 0) {
    out <- tibble::tibble(
      wfo = character(), genus = character(), lastModified = character(),
      acceptedWfo = character(), parentWfo = character()
    )
  }
  out
}

# Combine change lists: the newest edit of each name, newest first
merge_recent_changes <- function(...) {
  dplyr::bind_rows(...) |>
    dplyr::arrange(dplyr::desc(parse_rhakhis_time(lastModified))) |>
    dplyr::distinct(wfo, .keep_all = TRUE)
}

oldest_change <- function(changes) {
  min(parse_rhakhis_time(changes$lastModified))
}

# Keep the changes that touch PPG: the name, its genus, its accepted name or
# its parent is in the export
filter_recent_to_ppg <- function(changes, ppg_export) {
  ids <- ppg_export$taxonID
  genera <- unique(stringr::word(ppg_export$scientificName, 1))
  dplyr::filter(
    changes,
    wfo %in% ids | genus %in% genera | acceptedWfo %in% ids |
      parentWfo %in% ids
  )
}

stop_cut_off <- function(max_pages, since, saved, reached = NULL) {
  stop(
    "The list of recent Rhakhis changes was cut off by max_pages = ",
    max_pages, " before reaching ", since, ".",
    if (saved) {
      paste0(
        " The listing so far (complete back to ", reached, ") is saved in ",
        "the cache, and the next run resumes it."
      )
    },
    " Raise max_pages only with the user's OK (see the rhakhis skill).",
    call. = FALSE
  )
}

# Parse the ISO times lookup.js prints (e.g. "2026-12-02T18:20:51.000Z")
parse_rhakhis_time <- function(x) {
  as.POSIXct(x, format = "%Y-%m-%dT%H:%M:%OSZ", tz = "UTC")
}

format_rhakhis_time <- function(x) {
  format(x, "%Y-%m-%dT%H:%M:%SZ", tz = "UTC")
}

# Read the change-list cache. NULL (so the whole window is requested) if it
# is missing or unreadable, or from another server.
read_recent_cache <- function(cache_file, server) {
  if (!file.exists(cache_file)) {
    message("No cache of the Rhakhis change list; requesting the whole window")
    return(NULL)
  }
  cached <- tryCatch(readRDS(cache_file), error = function(e) NULL)
  ok <- is.list(cached) &&
    identical(cached$server, server) &&
    inherits(cached$covered_from, "POSIXct") &&
    length(cached$covered_from) == 1 &&
    is.data.frame(cached$changes) &&
    all(c("wfo", "genus", "lastModified", "acceptedWfo", "parentWfo") %in%
      names(cached$changes))
  if (!ok) {
    message(
      "The cache of the Rhakhis change list is unusable; requesting the ",
      "whole window"
    )
    return(NULL)
  }
  cached
}

# Run lookup.js (Node >= 18 locally, else the Docker wrapper). stderr
# (progress, request counts) goes to the console. Returns the parsed JSON and
# the exit status (3 = --max-pages reached).
run_rhakhis_lookup <- function(lookup_args, input = NULL) {
  lookup <- if (nzchar(Sys.which("node"))) {
    ".claude/skills/rhakhis/scripts/rhakhis-lookup"
  } else {
    ".claude/skills/rhakhis/scripts/rhakhis-docker"
  }
  out <- suppressWarnings(
    system2(lookup, lookup_args, stdout = TRUE, input = input)
  )
  status <- attr(out, "status") %||% 0L
  if (status != 0 && status != 3) {
    stop("Rhakhis lookup failed (exit status ", status, "); see messages above.",
         call. = FALSE)
  }
  list(
    json = jsonlite::fromJSON(paste(out, collapse = "\n"), simplifyVector = FALSE),
    status = status
  )
}

#' Make a patch from live Rhakhis
#'
#' The Rhakhis export lags live Rhakhis by days. This finds the records edited
#' in Rhakhis recently, fetches their live state (and that of their neighbours:
#' synonyms, children, accepted name, parent) and returns the differences from
#' the export as a patch for apply_ppg_patch(). Read-only toward Rhakhis.
#'
#' @param ppg_export Tidied PPG export (tidy_ppg()).
#' @param server "live" or "test".
#' @param recent Tibble from list_recent_rhakhis_changes(); queried if NULL.
#' @param ... Passed to list_recent_rhakhis_changes() (`lookback_days`,
#'   `margin_days`, `max_pages`, `users_file`).
#'
#' @return List: `patch`, `changes`, `review` (see build_ppg_patch()).
make_rhakhis_patch <- function(
  ppg_export, server = "live", recent = NULL, ...
) {
  if (is.null(recent)) {
    recent <- list_recent_rhakhis_changes(ppg_export, server = server, ...)
  }
  changed <- intersect(recent$wfo, ppg_export$taxonID)
  # 1-hop neighbours, so that a cascade done inside Rhakhis is fetched
  # explicitly, with its own state
  neighbours <- ppg_export$taxonID[
    ppg_export$acceptedNameUsageID %in% changed |
      ppg_export$parentNameUsageID %in% changed
  ]
  points_to <- ppg_export |>
    dplyr::filter(taxonID %in% changed) |>
    dplyr::select(acceptedNameUsageID, parentNameUsageID) |>
    unlist() |>
    stats::na.omit() |>
    intersect(ppg_export$taxonID)
  to_fetch <- unique(c(recent$wfo, neighbours, points_to))
  message(
    nrow(recent), " Rhakhis edits in scope; fetching ", length(to_fetch),
    " records (edited + neighbours)"
  )
  records <- if (length(to_fetch) == 0) {
    list()
  } else {
    run_rhakhis_lookup(
      c("--server", server, "--json", "--batch", 25, "-"), input = to_fetch
    )$json
  }
  build_ppg_patch(ppg_export, records)
}

#' Write a patch to disk (for review and for the git history)
#'
#' @param built List from make_rhakhis_patch().
#' @param out_dir Directory to write `patch.csv`, `changes.csv`, `review.csv`.
#'
#' @return Paths of the files written.
write_rhakhis_patch <- function(built, out_dir = "data/rhakhis_patch") {
  fs::dir_create(out_dir)
  out <- fs::path(out_dir, c("patch.csv", "changes.csv", "review.csv"))
  readr::write_csv(built$patch, out[1], na = "NA")
  readr::write_csv(built$changes, out[2], na = "NA")
  readr::write_csv(built$review, out[3], na = "NA")
  if (nrow(built$review) > 0) {
    warning(
      nrow(built$review), " patched record(s) need a human look; see ", out[3],
      call. = FALSE
    )
  }
  as.character(out)
}
