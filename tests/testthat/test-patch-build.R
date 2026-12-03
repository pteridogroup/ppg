# Turning Rhakhis records into PPG rows and a patch (R/functions_patch.R)

test_that("strip_html() removes tags and squishes spaces", {
  expect_equal(strip_html("<i>Aus</i>  <i>bus</i> "), "Aus bus")
  expect_equal(strip_html("Aus"), "Aus")
})

# rhakhis_to_ppg_row() ----

test_that("an accepted name maps to an accepted row under its parent", {
  rec <- rhakhis_rec("wfo-0000000005", "Aus bus", parent = "wfo-0000000004")
  row <- rhakhis_to_ppg_row(rec)
  expect_equal(row$taxonID, "wfo-0000000005")
  expect_equal(row$scientificName, "Aus bus")
  expect_equal(row$taxonomicStatus, "accepted")
  expect_true(is.na(row$acceptedNameUsageID))
  expect_equal(row$parentNameUsageID, "wfo-0000000004")
  expect_equal(row$taxonRank, "species")
  expect_equal(row$nomenclaturalStatus, "valid")
  expect_true(is.na(row$review))
  expect_equal(row$rhakhis_status, "valid")
})

test_that("a synonym maps to a synonym row with no parent", {
  rec <- rhakhis_rec("wfo-0000000007", "Aus dus",
                     accepted = "wfo-0000000005", parent = "wfo-0000000004")
  row <- rhakhis_to_ppg_row(rec)
  expect_equal(row$taxonomicStatus, "synonym")
  expect_equal(row$acceptedNameUsageID, "wfo-0000000005")
  expect_true(is.na(row$parentNameUsageID))
})

test_that("a name with no placement is unchecked", {
  row <- rhakhis_to_ppg_row(rhakhis_rec("wfo-0000000050", "Aus eus",
                                        placed = FALSE))
  expect_equal(row$taxonomicStatus, "unchecked")
  expect_true(is.na(row$acceptedNameUsageID))
  expect_true(is.na(row$parentNameUsageID))
})

test_that("the hybrid sign goes only on a hybrid taxon's accepted name", {
  acc <- rhakhis_rec("wfo-0000000005", "Aus bus", hybrid = TRUE,
                     parent = "wfo-0000000004")
  expect_equal(rhakhis_to_ppg_row(acc)$scientificName, "Aus × bus")

  syn <- rhakhis_rec("wfo-0000000007", "Aus dus", hybrid = TRUE,
                     accepted = "wfo-0000000005")
  expect_equal(rhakhis_to_ppg_row(syn)$scientificName, "Aus dus")

  infra <- rhakhis_rec("wfo-0000000051", "Aus bus var. eus", rank = "variety",
                       hybrid = TRUE, parent = "wfo-0000000005")
  row <- rhakhis_to_ppg_row(infra)
  expect_equal(row$scientificName, "Aus bus var. eus")
  expect_match(row$review, "hybrid below species rank")
})

test_that("nomenclatural statuses are passed, cleared or flagged", {
  status_of <- function(status, export_row = NULL) {
    rhakhis_to_ppg_row(
      rhakhis_rec("wfo-0000000005", "Aus bus", status = status),
      export_row
    )
  }
  expect_equal(status_of("Conserved")$nomenclaturalStatus, "conserved")
  for (s in c("unknown", "later homonym", "isonym", "orthovar")) {
    expect_true(is.na(status_of(s)$nomenclaturalStatus), info = s)
    expect_true(is.na(status_of(s)$review), info = s)
  }
  # Unknown mapping: flagged, and the export's value kept (NA if new)
  new <- status_of("sanctioned")
  expect_true(is.na(new$nomenclaturalStatus))
  expect_match(new$review, "'sanctioned' \\(export mapping unknown\\)")
  ppg <- make_ppg()
  kept <- status_of("sanctioned", ppg[ppg$taxonID == "wfo-0000000005", ])
  expect_equal(kept$nomenclaturalStatus, "valid")
})

test_that("existing rows keep their citation and created date", {
  ppg <- make_ppg()
  export_row <- ppg[ppg$taxonID == "wfo-0000000005", ]
  rec <- rhakhis_rec("wfo-0000000005", "Aus bus", parent = "wfo-0000000004",
                     citation = "Other Pub", last_modified = 1764806400)
  row <- rhakhis_to_ppg_row(rec, export_row)
  expect_equal(row$namePublishedIn, "Pub 5")
  expect_equal(row$created, as.Date("2022-04-16"))
  expect_equal(row$modified, as.Date("2025-12-04"))

  new <- rhakhis_to_ppg_row(rec)
  expect_equal(new$namePublishedIn, "Other Pub")
  expect_equal(new$created, as.Date("2025-12-04"))
})

test_that("empty strings from Rhakhis become NA", {
  row <- rhakhis_to_ppg_row(rhakhis_rec("wfo-0000000005", "Aus bus",
                                        authors = ""))
  expect_true(is.na(row$scientificNameAuthorship))
})

# diff_ppg_row() ----

test_that("diff_ppg_row() lists only the compared fields that differ", {
  ppg <- make_ppg()
  export_row <- ppg[ppg$taxonID == "wfo-0000000005", ]
  same <- rhakhis_to_ppg_row(rec_from_row(ppg, "wfo-0000000005"), export_row)
  expect_equal(nrow(diff_ppg_row(export_row, same)), 0)

  changed <- rhakhis_to_ppg_row(
    rec_from_row(ppg, "wfo-0000000005", authors = "Brown",
                 accepted = "wfo-0000000006", last_modified = 0),
    export_row
  )
  d <- diff_ppg_row(export_row, changed)
  expect_setequal(
    d$field,
    c("scientificNameAuthorship", "taxonomicStatus", "acceptedNameUsageID",
      "parentNameUsageID")
  )
  # modified is not compared
  expect_false("modified" %in% d$field)
  expect_equal(d$export[d$field == "taxonomicStatus"], "accepted")
  expect_equal(d$rhakhis[d$field == "taxonomicStatus"], "synonym")
})

# build_ppg_patch() ----

test_that("records that match the export give an empty patch", {
  ppg <- make_ppg()
  recs <- lapply(ppg$taxonID, function(id) rec_from_row(ppg, id))
  built <- build_ppg_patch(ppg, recs)
  expect_equal(nrow(built$patch), 0)
  expect_equal(nrow(built$changes), 0)
  expect_equal(nrow(built$review), 0)
  expect_named(built$patch, c("op", names(ppg)))
  expect_named(built$changes,
               c("taxonID", "scientificName", "field", "export", "rhakhis"))
  expect_named(built$review, c("taxonID", "scientificName", "note"))
})

test_that("a changed record is a modify", {
  ppg <- make_ppg()
  built <- build_ppg_patch(
    ppg, list(rec_from_row(ppg, "wfo-0000000006", authors = "Brown"))
  )
  expect_equal(built$patch$op, "modify")
  expect_equal(built$patch$scientificNameAuthorship, "Brown")
  expect_equal(built$changes$field, "scientificNameAuthorship")
})

test_that("a deprecated record is a drop", {
  ppg <- make_ppg()
  built <- build_ppg_patch(
    ppg, list(rec_from_row(ppg, "wfo-0000000007", status = "deprecated"))
  )
  expect_equal(built$patch$op, "drop")
  expect_equal(built$patch$taxonID, "wfo-0000000007")
  expect_equal(built$changes$rhakhis, "deprecated: dropped")
})

test_that("a deprecated record not in the export is ignored", {
  built <- build_ppg_patch(
    make_ppg(),
    list(rhakhis_rec("wfo-0000000060", "Aus fus", status = "deprecated"))
  )
  expect_equal(nrow(built$patch), 0)
  expect_equal(nrow(built$changes), 0)
})

test_that("an ID Rhakhis does not know goes to review", {
  rec <- list(query = "wfo-0000000006", wfo = NULL)
  built <- build_ppg_patch(make_ppg(), list(rec))
  expect_equal(nrow(built$patch), 0)
  expect_equal(built$review$taxonID, "wfo-0000000006")
  expect_equal(built$review$note, "ID not found in Rhakhis")
})

test_that("a new name is added only if it hangs off PPG", {
  ppg <- make_ppg()
  linked <- rhakhis_rec("wfo-0000000061", "Aus gus", parent = "wfo-0000000004")
  # Linked through another name added in the same patch
  linked2 <- rhakhis_rec("wfo-0000000062", "Aus hus",
                         accepted = "wfo-0000000061")
  unlinked <- rhakhis_rec("wfo-0000000063", "Zus bus",
                          parent = "wfo-0000000999")
  built <- build_ppg_patch(ppg, list(linked, linked2, unlinked))
  expect_setequal(built$patch$taxonID, c("wfo-0000000061", "wfo-0000000062"))
  expect_true(all(built$patch$op == "add"))
  expect_equal(built$review$taxonID, "wfo-0000000063")
  expect_match(built$review$note, "not linked to PPG")
})

test_that("a record needing review is still patched", {
  ppg <- make_ppg()
  built <- build_ppg_patch(
    ppg,
    list(rec_from_row(ppg, "wfo-0000000006", status = "sanctioned",
                      authors = "Brown"))
  )
  expect_equal(built$patch$op, "modify")
  expect_match(built$review$note, "sanctioned")
})

# make_rhakhis_patch() ----

test_that("make_rhakhis_patch() fetches edited records and their neighbours", {
  ppg <- make_ppg()
  # Aus bus (wfo-...05) was edited: fetch it, its synonym (07), and its
  # parent (04). A non-PPG name in the list is fetched too (it may be new).
  recent <- tibble::tibble(
    wfo = c("wfo-0000000005", "wfo-0000000061"),
    genus = "Aus", lastModified = "2026-12-01T00:00:00.000Z",
    acceptedWfo = NA_character_, parentWfo = NA_character_
  )
  json <- list(
    rec_from_row(ppg, "wfo-0000000005", authors = "Brown"),
    rec_from_row(ppg, "wfo-0000000007"),
    rec_from_row(ppg, "wfo-0000000004"),
    rhakhis_rec("wfo-0000000061", "Aus gus", parent = "wfo-0000000004")
  )
  fake <- fake_lookup(list(json = json, status = 0L))
  mock_lookup(fake)
  built <- suppressMessages(make_rhakhis_patch(ppg, recent = recent))
  args <- fake$calls()[[1]]
  expect_true("--json" %in% args)
  expect_equal(arg_value(args, "--server"), "live")
  expect_setequal(
    fake$inputs()[[1]],
    c("wfo-0000000005", "wfo-0000000061", "wfo-0000000007", "wfo-0000000004")
  )
  expect_equal(
    dplyr::arrange(built$patch, taxonID)$op, c("modify", "add")
  )
})

test_that("make_rhakhis_patch() with no recent edits fetches nothing", {
  fake <- fake_lookup()
  mock_lookup(fake)
  recent <- tibble::tibble(
    wfo = character(), genus = character(), lastModified = character(),
    acceptedWfo = character(), parentWfo = character()
  )
  built <- suppressMessages(make_rhakhis_patch(make_ppg(), recent = recent))
  expect_length(fake$calls(), 0)
  expect_equal(nrow(built$patch), 0)
})

# write_rhakhis_patch() ----

test_that("write_rhakhis_patch() writes the three csvs and warns on review", {
  ppg <- make_ppg()
  dir <- withr::local_tempdir()
  clean <- build_ppg_patch(
    ppg, list(rec_from_row(ppg, "wfo-0000000006", authors = "Brown"))
  )
  expect_no_warning(paths <- write_rhakhis_patch(clean, dir))
  expect_equal(basename(paths), c("patch.csv", "changes.csv", "review.csv"))
  expect_true(all(file.exists(paths)))
  patch <- readr::read_csv(paths[1], show_col_types = FALSE)
  expect_equal(patch$scientificNameAuthorship, "Brown")

  flagged <- build_ppg_patch(
    ppg, list(list(query = "wfo-0000000006", wfo = NULL))
  )
  expect_warning(
    write_rhakhis_patch(flagged, dir),
    "1 patched record\\(s\\) need a human look"
  )
})
