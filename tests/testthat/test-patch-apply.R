# apply_ppg_patch(): applying a patch to the PPG table

# A patch row from a PPG row, as the patch csv would hold it
patch_row <- function(row, op) {
  dplyr::mutate(row, op = op, .before = 1)
}

test_that("an empty patch returns the table unchanged", {
  ppg <- make_ppg()
  empty <- dplyr::mutate(ppg[0, ], op = character(), .before = 1)
  expect_identical(apply_ppg_patch(ppg, empty), ppg)
})

test_that("add, modify and drop are applied", {
  ppg <- make_ppg()
  new <- ppg[ppg$taxonID == "wfo-0000000006", ] |>
    dplyr::mutate(taxonID = "wfo-0000000061", scientificName = "Aus gus")
  mod <- ppg[ppg$taxonID == "wfo-0000000006", ] |>
    dplyr::mutate(scientificNameAuthorship = "Brown")
  drop <- ppg[ppg$taxonID == "wfo-0000000007", ]
  patch <- dplyr::bind_rows(
    patch_row(new, "add"), patch_row(mod, "modify"), patch_row(drop, "drop")
  )
  out <- apply_ppg_patch(ppg, patch)
  expect_named(out, names(ppg))
  expect_setequal(
    out$taxonID,
    c(setdiff(ppg$taxonID, "wfo-0000000007"), "wfo-0000000061")
  )
  expect_equal(
    out$scientificNameAuthorship[out$taxonID == "wfo-0000000006"], "Brown"
  )
  expect_equal(out$scientificName[out$taxonID == "wfo-0000000061"], "Aus gus")
})

test_that("an NA in a modify row clears the field", {
  ppg <- make_ppg()
  # Aus cus becomes a synonym of Aus bus: parent cleared, accepted name set
  mod <- ppg[ppg$taxonID == "wfo-0000000006", ] |>
    dplyr::mutate(
      taxonomicStatus = "synonym", parentNameUsageID = NA,
      acceptedNameUsageID = "wfo-0000000005"
    )
  out <- apply_ppg_patch(ppg, patch_row(mod, "modify"))
  row <- out[out$taxonID == "wfo-0000000006", ]
  expect_true(is.na(row$parentNameUsageID))
  expect_equal(row$acceptedNameUsageID, "wfo-0000000005")
  expect_equal(row$taxonomicStatus, "synonym")
})

test_that("dwctaxon's cascades are off: other rows are not touched", {
  ppg <- make_ppg()
  # Aus bus becomes a synonym of Aus cus; its synonym Aus dus keeps pointing
  # at it (the patch would carry Aus dus's own new state if it had one), and
  # modified dates are not re-stamped
  mod <- ppg[ppg$taxonID == "wfo-0000000005", ] |>
    dplyr::mutate(
      taxonomicStatus = "synonym", parentNameUsageID = NA,
      acceptedNameUsageID = "wfo-0000000006"
    )
  dus <- ppg[ppg$taxonID == "wfo-0000000007", ] |>
    dplyr::mutate(acceptedNameUsageID = "wfo-0000000006")
  out <- apply_ppg_patch(
    ppg, dplyr::bind_rows(patch_row(mod, "modify"), patch_row(dus, "modify"))
  )
  untouched <- setdiff(ppg$taxonID, c("wfo-0000000005", "wfo-0000000007"))
  expect_equal(
    out[out$taxonID %in% untouched, ], ppg[ppg$taxonID %in% untouched, ]
  )
  expect_equal(out$modified, ppg$modified)
})

test_that("patch columns read from a csv are coerced to the table's types", {
  ppg <- make_ppg()
  mod <- ppg[ppg$taxonID == "wfo-0000000006", ] |>
    dplyr::mutate(scientificNameAuthorship = "Brown")
  path <- withr::local_tempfile(fileext = ".csv")
  readr::write_csv(patch_row(mod, "modify"), path, na = "NA")
  patch <- readr::read_csv(path, show_col_types = FALSE)
  out <- apply_ppg_patch(ppg, patch)
  expect_s3_class(out$created, "Date")
  expect_s3_class(out$modified, "Date")
  expect_equal(
    out$scientificNameAuthorship[out$taxonID == "wfo-0000000006"], "Brown"
  )
})

test_that("a malformed patch is refused", {
  ppg <- make_ppg()
  row6 <- ppg[ppg$taxonID == "wfo-0000000006", ]
  expect_error(
    apply_ppg_patch(ppg, patch_row(row6, "rename")), "op \\(add/modify/drop\\)"
  )
  expect_error(
    apply_ppg_patch(ppg, dplyr::select(patch_row(row6, "drop"), -op)),
    "needs columns op"
  )
  expect_error(
    apply_ppg_patch(
      ppg, dplyr::bind_rows(patch_row(row6, "modify"), patch_row(row6, "drop"))
    ),
    "unique taxonID"
  )
  expect_error(
    apply_ppg_patch(
      ppg, patch_row(dplyr::mutate(row6, taxonID = "wfo-0000000099"), "modify")
    ),
    "not in the PPG table: wfo-0000000099"
  )
  expect_error(
    apply_ppg_patch(ppg, patch_row(row6, "add")),
    "already in the PPG table: wfo-0000000006"
  )
})

test_that("a patch that leaves the table invalid is an error", {
  ppg <- make_ppg()
  # Dropping the genus orphans its species
  genus <- ppg[ppg$taxonID == "wfo-0000000004", ]
  expect_error(apply_ppg_patch(ppg, patch_row(genus, "drop")))
})

test_that("build then apply brings the table to the Rhakhis state", {
  ppg <- make_ppg()
  recs <- list(
    # Aus cus sunk into Aus bus
    rec_from_row(ppg, "wfo-0000000006", accepted = "wfo-0000000005"),
    # A new species
    rhakhis_rec("wfo-0000000061", "Aus gus", parent = "wfo-0000000004"),
    # The synonym deprecated
    rec_from_row(ppg, "wfo-0000000007", status = "deprecated")
  )
  built <- build_ppg_patch(ppg, recs)
  out <- apply_ppg_patch(ppg, built$patch)
  cus <- out[out$taxonID == "wfo-0000000006", ]
  expect_equal(cus$taxonomicStatus, "synonym")
  expect_equal(cus$acceptedNameUsageID, "wfo-0000000005")
  expect_true("wfo-0000000061" %in% out$taxonID)
  expect_false("wfo-0000000007" %in% out$taxonID)
})
