# Small, valid PPG tables and Rhakhis records for the tests.

# A tidied PPG table (as tidy_ppg() returns): a class down to two species
# and a synonym. Valid under validate_ppg().
make_ppg <- function(modified = "2026-11-27") {
  tibble::tribble(
    ~taxonID, ~scientificName, ~scientificNameAuthorship, ~taxonRank,
    ~parentNameUsageID, ~nomenclaturalStatus, ~namePublishedIn,
    ~taxonomicStatus, ~acceptedNameUsageID,
    "wfo-0000000001", "Polypodiopsida", "Cronquist", "class",
    NA, "valid", "Pub 1", "accepted", NA,
    "wfo-0000000002", "Polypodiales", "Link", "order",
    "wfo-0000000001", "valid", "Pub 2", "accepted", NA,
    "wfo-0000000003", "Aaceae", "Smith", "family",
    "wfo-0000000002", "valid", "Pub 3", "accepted", NA,
    "wfo-0000000004", "Aus", "Smith", "genus",
    "wfo-0000000003", "valid", "Pub 4", "accepted", NA,
    "wfo-0000000005", "Aus bus", "Smith", "species",
    "wfo-0000000004", "valid", "Pub 5", "accepted", NA,
    "wfo-0000000006", "Aus cus", "Jones", "species",
    "wfo-0000000004", "valid", "Pub 6", "accepted", NA,
    "wfo-0000000007", "Aus dus", "Jones", "species",
    NA, "valid", "Pub 7", "synonym", "wfo-0000000005"
  ) |>
    dplyr::mutate(
      created = as.Date("2022-04-16"),
      modified = as.Date(modified)
    )
}

# One record as `lookup.js --json` returns it (parsed with
# jsonlite::fromJSON(simplifyVector = FALSE)). `accepted` NULL and `parent`
# NULL give an accepted name with no parent; `placed = FALSE` gives a name
# with no taxon placement (unchecked).
rhakhis_rec <- function(
  wfo, name, rank = "species", authors = "Smith", status = "valid",
  accepted = wfo, parent = NULL, hybrid = FALSE, placed = TRUE,
  citation = "New Pub", last_modified = 1764806400 # 2025-12-04 UTC
) {
  tp <- if (placed) {
    list(
      isHybrid = hybrid,
      rank = rank,
      acceptedName = list(wfo = accepted),
      parent = if (is.null(parent)) NULL else
        list(acceptedName = list(wfo = parent))
    )
  }
  list(
    query = wfo, wfo = wfo, status = status,
    rank = list(name = rank),
    fullNameString = paste0("<i>", name, "</i>"),
    authorsString = authors, citationMicro = citation,
    lastModified = last_modified, taxonPlacement = tp
  )
}

# The record that matches row `id` of `ppg` exactly (no change), with any
# fields overridden through `...`.
rec_from_row <- function(ppg, id, ...) {
  row <- ppg[ppg$taxonID == id, ]
  is_acc <- row$taxonomicStatus == "accepted"
  args <- list(
    wfo = id, name = row$scientificName, rank = row$taxonRank,
    authors = row$scientificNameAuthorship,
    status = row$nomenclaturalStatus,
    accepted = if (is_acc) id else row$acceptedNameUsageID,
    parent = if (is_acc && !is.na(row$parentNameUsageID)) {
      row$parentNameUsageID
    },
    last_modified = as.numeric(as.POSIXct(row$modified, tz = "UTC"))
  )
  do.call(rhakhis_rec, utils::modifyList(args, list(...)))
}

# One entry of the `lookup.js --recent-since` output
change <- function(wfo, genus, time, accepted = NULL, parent = NULL) {
  list(
    wfo = wfo, genus = genus, status = "valid", lastModified = time,
    acceptedWfo = accepted, parentWfo = parent
  )
}

# A stand-in for run_rhakhis_lookup(): returns `responses` in turn (each a
# list of json and status) and records the arguments of each call.
fake_lookup <- function(...) {
  responses <- list(...)
  calls <- list()
  inputs <- list()
  fn <- function(lookup_args, input = NULL) {
    i <- length(calls) + 1
    calls[[i]] <<- lookup_args
    inputs[[i]] <<- input
    if (i > length(responses)) {
      stop("fake_lookup: unexpected call ", i, call. = FALSE)
    }
    responses[[i]]
  }
  list(
    fn = fn,
    calls = function() calls,
    inputs = function() inputs
  )
}

# The value given for `flag` in a vector of command-line arguments
arg_value <- function(args, flag) {
  args[which(args == flag) + 1]
}

# Swap run_rhakhis_lookup() for `fake` for the rest of the calling test.
# (testthat::local_mocked_bindings() needs a package; this repo is not one.)
mock_lookup <- function(fake, env = parent.frame()) {
  home <- environment(list_recent_rhakhis_changes)
  original <- get("run_rhakhis_lookup", envir = home)
  assign("run_rhakhis_lookup", fake$fn, envir = home)
  withr::defer(
    assign("run_rhakhis_lookup", original, envir = home),
    envir = env
  )
}
