# Loading, tidying, correcting and validating the export, and the helpers
# for the printed treatment (R/functions.R)

# A raw export, as load_ppg_from_wfo() returns it (only the columns used)
make_raw <- function() {
  tibble::tribble(
    ~taxonID, ~scientificName, ~scientificNameAuthorship, ~taxonRank,
    ~parentNameUsageID, ~nomenclaturalStatus, ~namePublishedIn,
    ~taxonomicStatus, ~acceptedNameUsageID, ~doNotProcess_reason,
    ~majorGroup,
    "wfo-0000000100", "Plantae", NA, "kingdom",
    NA, "Valid", NA, "Accepted", NA, NA, "Polypodiophyta",
    "wfo-0000000001", "Polypodiopsida", "Cronquist", "class",
    "wfo-0000000100", "Valid", "Pub 1", "Accepted", NA, NA, "Polypodiophyta",
    "wfo-0000000005", "Aus bus", "Smith", "species",
    "wfo-0000000001", "Conserved", "Pub 5", "Accepted", NA, NA,
    "Polypodiophyta",
    "wfo-0000000007", "Aus dus", "Jones", "species",
    NA, "Valid", "Pub 7", "Synonym", "wfo-0000000005", NA, "Polypodiophyta",
    "wfo-0000000008", "Aus eus", "Jones", "species",
    NA, NA, "Pub 8", "Unchecked", NA, "Other reason", "Polypodiophyta",
    "wfo-0000000009", "Aus bus", "Smith", "species",
    "wfo-0000000001", "Valid", "Pub 5", "Accepted", NA,
    "Duplicate of wfo-0000000005", "Polypodiophyta",
    "wfo-0000000010", "Aus fus", "Brown", "species",
    NA, NA, "Pub 10", "Unchecked", NA, NA, "Polypodiophyta"
  ) |>
    dplyr::mutate(
      # Only the last record is deprecated
      deprecated = c(rep(NA, 6), 1),
      created = as.Date("2022-04-16"), modified = as.Date("2026-11-27")
    )
}

# load_ppg_from_wfo() ----

test_that("load_ppg_from_wfo() reads classification.csv, ferns and lycophytes
          only", {
  dir <- withr::local_tempdir()
  csv <- file.path(dir, "classification.csv")
  readr::write_csv(
    tibble::tibble(
      taxonID = c("wfo-1", "wfo-2", "wfo-3"),
      majorGroup = c("Polypodiophyta", "Lycopodiophyta", "Angiosperms")
    ),
    csv
  )
  zipfile <- file.path(dir, "_uber.zip")
  zip::zipr(zipfile, csv)
  res <- suppressMessages(load_ppg_from_wfo(zipfile))
  expect_equal(res$taxonID, c("wfo-1", "wfo-2"))
})

# tidy_ppg() ----

test_that("tidy_ppg() drops duplicates and ranks above class", {
  res <- tidy_ppg(make_raw())
  expect_false("wfo-0000000009" %in% res$taxonID) # duplicate
  expect_false("wfo-0000000100" %in% res$taxonID) # kingdom
  # Other reasons not to process are kept
  expect_true("wfo-0000000008" %in% res$taxonID)
})

test_that("tidy_ppg() drops deprecated names", {
  res <- tidy_ppg(make_raw())
  expect_false("wfo-0000000010" %in% res$taxonID)
  # Names that aren't deprecated (deprecated is NA) are kept
  expect_true(all(
    c("wfo-0000000001", "wfo-0000000005", "wfo-0000000007") %in% res$taxonID
  ))
})

test_that("tidy_ppg() fails if the export has no deprecated column", {
  expect_error(
    tidy_ppg(dplyr::select(make_raw(), -deprecated)),
    "no 'deprecated' column"
  )
})

test_that("tidy_ppg() keeps the PPG columns, in order", {
  expect_named(
    tidy_ppg(make_raw()),
    c("taxonID", "scientificName", "scientificNameAuthorship", "taxonRank",
      "parentNameUsageID", "nomenclaturalStatus", "namePublishedIn",
      "taxonomicStatus", "acceptedNameUsageID", "created", "modified")
  )
})

test_that("tidy_ppg() standardizes statuses and makes class the top rank", {
  res <- tidy_ppg(make_raw())
  expect_equal(
    res$taxonomicStatus[match(
      c("wfo-0000000005", "wfo-0000000007", "wfo-0000000008"), res$taxonID
    )],
    c("accepted", "synonym", "unchecked")
  )
  expect_equal(
    res$nomenclaturalStatus[res$taxonID == "wfo-0000000005"], "conserved"
  )
  expect_true(is.na(res$parentNameUsageID[res$taxonRank == "class"]))
})

# check_self_accepted() ----

test_that("check_self_accepted() passes a good table through", {
  ppg <- make_ppg()
  expect_identical(check_self_accepted(ppg), ppg)
})

test_that("check_self_accepted() names each self-accepted taxon", {
  ppg <- make_ppg()
  ppg$acceptedNameUsageID[ppg$taxonID == "wfo-0000000002"] <- "wfo-0000000002"
  expect_error(
    check_self_accepted(ppg),
    "1 taxon/taxa .* own accepted name.*wfo-0000000002 Polypodiales"
  )
})

# fix_export_errors() ----

fixes <- tibble::tribble(
  ~taxonID, ~field, ~export_value, ~fixed_value,
  "wfo-0000000002", "taxonomicStatus", "synonym", "accepted",
  "wfo-0000000002", "acceptedNameUsageID", "wfo-0000000002", NA,
  "wfo-0000000002", "parentNameUsageID", NA, "wfo-0000000001"
)

broken_ppg <- function() {
  ppg <- make_ppg()
  i <- ppg$taxonID == "wfo-0000000002"
  ppg$taxonomicStatus[i] <- "synonym"
  ppg$acceptedNameUsageID[i] <- "wfo-0000000002"
  ppg$parentNameUsageID[i] <- NA
  ppg
}

test_that("fix_export_errors() applies a fix that still matches", {
  expect_message(
    res <- fix_export_errors(broken_ppg(), fixes),
    "Corrected known export error for wfo-0000000002 Polypodiales"
  )
  expect_equal(res, make_ppg())
})

test_that("fix_export_errors() skips and warns once the export changed", {
  # Export already correct
  expect_warning(
    res <- fix_export_errors(make_ppg(), fixes),
    "no longer has the known wrong values"
  )
  expect_equal(res, make_ppg())
  # Only partly as expected: nothing applied
  partly <- broken_ppg()
  partly$parentNameUsageID[partly$taxonID == "wfo-0000000002"] <-
    "wfo-0000000001"
  expect_warning(res <- fix_export_errors(partly, fixes), "not applied")
  expect_equal(res, partly)
})

test_that("fix_export_errors() warns if the taxon is gone", {
  ppg <- make_ppg()[make_ppg()$taxonID != "wfo-0000000002", ]
  expect_warning(fix_export_errors(ppg, fixes), "not applied")
})

test_that("the current export_fixes table is well formed", {
  expect_named(
    export_fixes, c("taxonID", "field", "export_value", "fixed_value")
  )
  expect_true(all(export_fixes$field %in% names(make_ppg())))
  expect_identical(fix_export_errors(make_ppg()), make_ppg())
})

# validate_ppg() and clean_ppg() ----

test_that("validate_ppg() accepts a valid table", {
  expect_no_error(validate_ppg(make_ppg()))
})

test_that("validate_ppg() rejects broken mappings and statuses", {
  bad_parent <- make_ppg()
  bad_parent$parentNameUsageID[bad_parent$taxonID == "wfo-0000000005"] <-
    "wfo-0000000999"
  expect_error(validate_ppg(bad_parent))

  bad_status <- make_ppg()
  bad_status$taxonomicStatus[1] <- "provisional"
  expect_error(validate_ppg(bad_status))

  dup_id <- dplyr::bind_rows(make_ppg(), make_ppg()[5, ])
  expect_error(validate_ppg(dup_id))
})

test_that("clean_ppg() validates, with or without a patch", {
  ppg <- make_ppg()
  expect_equal(clean_ppg(ppg), ppg)
  mod <- ppg[ppg$taxonID == "wfo-0000000006", ] |>
    dplyr::mutate(op = "modify", scientificNameAuthorship = "Brown",
                  .before = 1)
  out <- clean_ppg(ppg, patch = mod)
  expect_equal(
    out$scientificNameAuthorship[out$taxonID == "wfo-0000000006"], "Brown"
  )
})

test_that("clean_ppg() gives the self-accepted error first", {
  expect_error(clean_ppg(broken_ppg()), "own accepted name")
})

# Treatment helpers ----

test_that("get_ladderized_tips() returns tips in edge order", {
  tree <- ape::read.tree(text = "((A,B),(C,(D,E)));")
  expect_equal(get_ladderized_tips(tree), c("A", "B", "C", "D", "E"))
  # The order follows the tree's edges, so it changes with ladderizing
  expect_equal(
    get_ladderized_tips(ape::ladderize(tree)), c("D", "E", "C", "A", "B")
  )
  expect_equal(
    get_ladderized_tips(ape::ladderize(tree, right = FALSE)),
    c("A", "B", "C", "D", "E")
  )
})

test_that("dwc_to_tl() keeps accepted taxa of the higher ranks", {
  ppg <- make_ppg()
  printed <- dwc_to_tl(ppg, "Aaceae", return_taxlist = FALSE)
  expect_setequal(
    printed$taxonID,
    c("wfo-0000000001", "wfo-0000000002", "wfo-0000000003", "wfo-0000000004")
  )
  tl <- suppressMessages(dwc_to_tl(ppg, "Aaceae"))
  expect_s4_class(tl, "taxlist")
})

test_that("write_csv_tar() writes the csv and returns its path", {
  path <- withr::local_tempfile(fileext = ".csv")
  expect_equal(write_csv_tar(make_ppg(), path), path)
  expect_equal(nrow(readr::read_csv(path, show_col_types = FALSE)), 7)
})

# make_ppg() with a subclass and a suborder: set_taxon_priority() needs at
# least one accepted taxon of each higher rank (assertr::assert() errors on
# an empty table)
make_ppg_all_ranks <- function() {
  ppg <- make_ppg()
  extra <- ppg[c(2, 2), ] |>
    dplyr::mutate(
      taxonID = c("wfo-0000000010", "wfo-0000000011"),
      scientificName = c("Polypodiidae", "Polypodiineae"),
      taxonRank = c("subclass", "suborder"),
      parentNameUsageID = c("wfo-0000000001", "wfo-0000000002")
    )
  ppg$parentNameUsageID[ppg$taxonID == "wfo-0000000002"] <- "wfo-0000000010"
  ppg$parentNameUsageID[ppg$taxonID == "wfo-0000000003"] <- "wfo-0000000011"
  dplyr::bind_rows(ppg, extra)
}

test_that("set_taxon_priority() orders known higher taxa", {
  ppg <- make_ppg_all_ranks()
  expect_no_error(validate_ppg(ppg))
  res <- set_taxon_priority(ppg, families_in_phy_order = "Aaceae")
  expect_equal(res[1:2], c("Lycopodiopsida", "Polypodiopsida"))
  expect_true(all(c("Polypodiales", "Aaceae") %in% res))
  expect_lt(which(res == "Polypodiopsida"), which(res == "Polypodiales"))
})

test_that("set_taxon_priority() fails on a higher taxon it doesn't know", {
  ppg <- make_ppg_all_ranks()
  ppg$scientificName[ppg$taxonRank == "order"] <- "Newales"
  # assertr prints the offending rows, then stops
  expect_output(
    expect_error(set_taxon_priority(ppg, "Aaceae"), "assertr stopped"),
    "in_set\\(priority_order\\).*Newales"
  )
  expect_output(
    expect_error(
      set_taxon_priority(make_ppg_all_ranks(), "Bbaceae"), "assertr stopped"
    ),
    "in_set\\(priority_family\\).*Aaceae"
  )
})
