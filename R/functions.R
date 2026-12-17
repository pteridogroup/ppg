#' Download WFO Backbone File
#'
#' Downloads the World Flora Online backbone ZIP file using wget with SSL
#' certificate verification disabled. This workaround is necessary because
#' the WFO server has an incomplete SSL certificate chain (missing
#' intermediate certificates).
#'
#' @param url A string specifying the URL to download from.
#' @param dest A string specifying the destination file path.
#'
#' @return The destination file path (invisibly).
#'
#' @details Uses wget with --no-check-certificate flag to bypass SSL
#'   verification. The directory for the destination file is created if it
#'   doesn't exist.
download_wfo_backbone <- function(url, dest) {
  dir.create(dirname(dest), showWarnings = FALSE, recursive = TRUE)
  system2("wget", c("--no-check-certificate", "-O", dest, url))
  invisible(dest)
}

#' Run the Unit Tests
#'
#' Runs the testthat suite in `tests/testthat` and stops if any test fails,
#' so that a pipeline step waiting on the tests does not run.
#'
#' @param test_files Paths of the test files (only so that targets re-runs
#'   the tests when one changes).
#'
#' @return A data frame with one row per test (testthat's results).
run_tests <- function(test_files) {
  res <- testthat::test_dir(
    "tests/testthat", stop_on_failure = TRUE, stop_on_warning = TRUE
  )
  as.data.frame(res)
}

#' Load PPG Data from WFO Backbone Zip File
#'
#' This function extracts and processes a Darwin Core (DwC) classification
#' file from a zipped WFO (World Flora Online) backbone file. It filters
#' the data to include only ferns and lycophytes (major groups
#' "Lycopodiophyta" and "Polypodiophyta").
#'
#' @param wfo_backbone_zip A string specifying the path to the WFO backbone
#'   zip file containing the DwC classification file.
#'
#' @return A data frame containing the filtered PPG (Pteridophyte Phylogeny
#'   Group) data.
#'
#' @details The function performs the following steps:
#'   1. Unzips the specified WFO backbone zip file to a temporary directory.
#'   2. Reads the `classification.csv` file from the unzipped contents.
#'   3. Filters the data to include only rows where the `majorGroup` column
#'      is either "Lycopodiophyta" or "Polypodiophyta".
#'   4. Deletes the temporary directory after processing.
load_ppg_from_wfo <- function(wfo_backbone_zip) {
  # Unzip dwc file to temp dir
  unzip_dir <- tempfile()
  dwc_file <- "classification.csv"
  unzip(wfo_backbone_zip, files = dwc_file, exdir = unzip_dir)
  # Read it
  ppg <-
    fs::path(unzip_dir, dwc_file) |>
    readr::read_csv() |>
    dplyr::filter(
      majorGroup == "Lycopodiophyta" | majorGroup == "Polypodiophyta"
    )
  # Delete temp file
  fs::dir_delete(unzip_dir)
  ppg
}

#' Check for Taxa That Are Their Own Accepted Name
#'
#' Stops with a descriptive error if any row has an `acceptedNameUsageID`
#' identical to its own `taxonID`. Such rows are errors in Rhakhis that must be
#' fixed there. Runs after the known export errors are corrected (export_fixes)
#' and the live Rhakhis patch is applied, so an error fixed in live Rhakhis is
#' already gone.
#'
#' @param ppg A data frame of PPG data with Darwin Core columns.
#'
#' @return `ppg`, invisibly, if no problem rows are found.
check_self_accepted <- function(ppg) {
  bad <- ppg |>
    filter(
      !is.na(acceptedNameUsageID),
      taxonID == acceptedNameUsageID
    )
  if (nrow(bad) == 0) {
    return(invisible(ppg))
  }
  details <- paste0(
    "  - ", bad$taxonID, " ", bad$scientificName,
    " (rank: ", bad$taxonRank,
    ", status: ", bad$taxonomicStatus,
    ", parent: ", bad$parentNameUsageID, ")",
    collapse = "\n"
  )
  stop(
    nrow(bad), " taxon/taxa in the WFO/Rhakhis export are listed as their ",
    "own accepted name (acceptedNameUsageID == taxonID):\n", details, "\n",
    "This is a data error in Rhakhis (e.g. a synonym of itself, or an ",
    "accepted name with a stray acceptedNameUsageID). Fix it in Rhakhis, ",
    "then re-run. Look up the current state at ",
    "https://rhakhis-live.rbge.info",
    call. = FALSE
  )
}

#' Tidy Raw PPG Data (No Validation)
#'
#' Removes duplicates and deprecated names, selects the PPG columns and
#' standardizes values. Fails if the export has no `deprecated` column. Does
#' not otherwise check the result, so it also works on an export that has
#' errors (used by the Rhakhis patch skill to rebuild the table the pipeline
#' would see).
#'
#' @param ppg_raw A data frame containing raw PPG taxonomic data, typically
#'   produced by load_ppg_from_wfo().
#'
#' @return A tidied data frame with the PPG (Darwin Core) columns.
tidy_ppg <- function(ppg_raw) {
  # Deprecated names must never reach ppg.csv: fail if the export stops
  # flagging them rather than let them through
  if (!"deprecated" %in% names(ppg_raw)) {
    stop("The export has no 'deprecated' column; can't drop deprecated names")
  }
  ppg_raw |>
    mutate(
      keep = case_when(
        # Exclude duplicates
        str_detect(doNotProcess_reason, "Duplicate") ~ FALSE,
        # Exclude deprecated names
        !is.na(deprecated) & deprecated == 1 ~ FALSE,
        .default = TRUE
      )
    ) |>
    filter(keep) |>
    # Select cols
    select(
      taxonID,
      scientificName,
      scientificNameAuthorship,
      taxonRank,
      parentNameUsageID,
      nomenclaturalStatus,
      namePublishedIn,
      taxonomicStatus,
      acceptedNameUsageID,
      # Need to check if this is actually the basionym
      # originalNameUsageID,
      # Exclude taxonRemarks from WFO for now, as we can get them from
      # the WFO ID and most are not relevant
      # taxonRemarks,
      created,
      modified
    ) |>
    # Set class as the highest recognized rank
    filter(!taxonRank %in% c("kingdom", "subkingdom", "phylum")) |>
    mutate(
      parentNameUsageID = case_when(
        taxonRank == "class" ~ NA_character_,
        .default = parentNameUsageID
      ),
      taxonomicStatus = case_when(
        taxonomicStatus == "Accepted" ~ "accepted",
        taxonomicStatus == "Synonym" ~ "synonym",
        taxonomicStatus == "Unchecked" ~ "unchecked",
        .default = taxonomicStatus
      ),
      nomenclaturalStatus = str_to_lower(nomenclaturalStatus)
    )
}

#' Known Errors in the Rhakhis Export, and Their Corrections
#'
#' Records that the Rhakhis export (_uber.zip) gets wrong although live
#' Rhakhis has them right, so that neither waiting for a new export nor the
#' live Rhakhis patch (which only fetches recently edited records) fixes them.
#' One row per field: `export_value` is the wrong value in the export,
#' `fixed_value` the value in live Rhakhis. Report each to the Rhakhis
#' maintainers, and remove its rows once the export is fixed
#' (fix_export_errors() warns when a fix no longer matches the export).
export_fixes <- tibble::tribble(
  ~taxonID, ~field, ~export_value, ~fixed_value
  # (none at present. Matoniales, wfo-9000000318, was exported as a synonym
  # of itself in the exports of 2026-11-21 and 2026-11-28; the export was
  # correct again by 2026-12-02, so its fix was removed.)
)

#' Correct Known Errors in the Rhakhis Export
#'
#' Applies `fixes` (see `export_fixes`) to the tidied export. The fixes for a
#' taxon are applied only if every one of its fields still has the wrong
#' `export_value`; otherwise none are applied and a warning says the fix
#' looks out of date (the export was probably corrected, so the rows can be
#' removed from `export_fixes`). Each applied fix is reported with a message.
#'
#' @param ppg Tidied PPG data (tidy_ppg()).
#' @param fixes Tibble with columns taxonID, field, export_value, fixed_value.
#'
#' @return `ppg` with the fixes applied.
fix_export_errors <- function(ppg, fixes = export_fixes) {
  same <- function(a, b) (is.na(a) & is.na(b)) | (!is.na(a) & !is.na(b) & a == b)
  for (id in unique(fixes$taxonID)) {
    fx <- fixes[fixes$taxonID == id, ]
    row <- match(id, ppg$taxonID)
    current <- if (is.na(row)) {
      rep(NA_character_, nrow(fx))
    } else {
      vapply(fx$field, function(f) as.character(ppg[[f]][row]), character(1))
    }
    if (is.na(row) || !all(same(current, fx$export_value))) {
      warning(
        "Export fix for ", id, " not applied: the export no longer has the ",
        "known wrong values (", paste0(fx$field, " = ", current, collapse = ", "),
        "). If the export is now correct, remove the fix from export_fixes ",
        "in R/functions.R.",
        call. = FALSE
      )
      next
    }
    for (i in seq_len(nrow(fx))) {
      ppg[[fx$field[i]]][row] <- fx$fixed_value[i]
    }
    message(
      "Corrected known export error for ", id, " ", ppg$scientificName[row],
      ": ", paste0(fx$field, " -> ", fx$fixed_value, collapse = ", ")
    )
  }
  ppg
}

#' Validate PPG Taxonomic Data
#'
#' Validates a PPG data frame according to Darwin Core standards, with the
#' settings used for the PPG database.
#'
#' @param ppg A data frame of PPG data, e.g. from tidy_ppg().
#'
#' @return `ppg`, if valid; otherwise an error.
validate_ppg <- function(ppg) {
  dwctaxon::dct_validate(
    ppg,
    valid_tax_status = "accepted, synonym, unchecked, variant",
    extra_cols = "created",
    check_taxon_id = TRUE,
    check_tax_status = TRUE,
    check_mapping_accepted = TRUE,
    check_mapping_parent = TRUE,
    check_mapping_accepted_status = TRUE,

    # Don't check basionyms for now
    check_mapping_original = FALSE,

    # Enable when https://github.com/ropensci/dwctaxon/issues/118 is fixed
    check_sci_name = FALSE,
    check_status_diff = FALSE,

    check_col_names = TRUE
  )
}

#' Patch, Check and Validate PPG Taxonomic Data
#'
#' Applies the live Rhakhis patch (if any) to the tidied and corrected export,
#' then checks for taxa that are their own accepted name and validates the
#' result according to Darwin Core standards.
#'
#' @param ppg_export Tidied PPG data with known export errors corrected:
#'   `fix_export_errors(tidy_ppg(load_ppg_from_wfo(...)))`.
#' @param patch Optional Rhakhis patch (see the `rhakhis-patch` skill and
#'   apply_ppg_patch() in R/functions_patch.R, which must be sourced). `NULL`
#'   (default) for none.
#'
#' @return A cleaned and validated data frame of PPG taxonomic records,
#'   suitable for downstream analysis.
#'
clean_ppg <- function(ppg_export, patch = NULL) {
  ppg <- ppg_export
  if (!is.null(patch)) {
    ppg <- apply_ppg_patch(ppg, patch)
  }
  ppg |>
    # Give a clear error for self-referencing accepted names before the
    # generic dwctaxon validation
    check_self_accepted() |>
    validate_ppg()
}

#' Get Ladderized Tip Labels from a Phylogenetic Tree
#'
#' Returns the tip labels of a phylogenetic tree in ladderized order.
#'
#' @param tree A phylogenetic tree object of class phylo.
#'
#' @return A character vector of tip labels in ladderized order.
get_ladderized_tips <- function(tree) {
  is_tip <- tree$edge[, 2] <= length(tree$tip.label)
  ordered_tips <- tree$edge[is_tip, 2]
  tree$tip.label[ordered_tips]
}

#' Make a Family-Level Fern Phylogeny
#'
#' Constructs a family-level phylogenetic tree for ferns using the FTOL
#' backbone and taxonomy, ensuring each family is represented by a single
#' exemplar species and that all families are monophyletic or monotypic.
#'
#' @return A ladderized phylogenetic tree object of class phylo with
#'   family names as tip labels.
make_family_tree <- function() {
  require(ftolr)
  # Load tree
  phy <- ftolr::ft_tree(branch_len = "ultra", rooted = TRUE, drop_og = TRUE)
  # Load fern taxonomy
  taxonomy <- ftol_taxonomy |>
    # Subset to only species in tree
    filter(species %in% phy$tip.label) |>
    select(species, family)

  # Analyze monophyly of each family
  family_mono_test <- MonoPhy::AssessMonophyly(
    phy,
    as.data.frame(taxonomy[, c("species", "family")])
  )

  # Check that all families are monophyletic or monotypic
  family_mono_summary <-
    family_mono_test$family$result |>
    tibble::rownames_to_column("family") |>
    as_tibble() |>
    assert(in_set("Yes", "Monotypic"), Monophyly)

  # Get one exemplar tip (species) per family
  rep_tips <-
    taxonomy |>
    group_by(family) |>
    slice(1) |>
    ungroup()

  # Subset phylogeny to one tip per family
  phy_family <- ape::keep.tip(phy, rep_tips$species)

  # Relabel with family names
  new_tips <-
    tibble(species = phy_family$tip.label) |>
    left_join(rep_tips, by = "species") |>
    pull(family)

  phy_family$tip.label <- new_tips

  ape::ladderize(phy_family)
}

#' Write a Data Frame to CSV and Return the File Path
#'
#' Writes a data frame to a CSV file and returns the file path.
#'
#' @param x A data frame to write.
#' @param file The file path to write to.
#' @param ... Additional arguments passed to readr::write_csv().
#'
#' @return The file path of the written CSV file.
write_csv_tar <- function(x, file, ...) {
  readr::write_csv(x = x, file = file, ...)
  file
}

#' Check Git Status for Watched Files
#'
#' Checks the git status for a set of watched files, optionally excluding a
#' specific file, and returns the list of modified files and the last commit.
#'
#' @param watched_files A character vector of file paths to watch.
#' @param exclude_file A file to exclude from the check (default: "ppg.Qmd").
#'
#' @return A list with `modified_files` and `last_commit.`
#'
check_git_status <- function(watched_files, exclude_file = "ppg.Qmd") {
  res <- gert::git_status() |>
    filter(file %in% watched_files)

  if (!is.null(exclude_file)) {
    res <- res |>
      filter(file != exclude_file)
  }

  # Return list of modified files and the last commit made
  list(
    modified_files = res |> pull(file),
    last_commit = gert::git_log(max = 1)$commit
  )
}

#' Commit and Push Modified Files to Git
#'
#' Adds, commits, and pushes modified files to the git repository if there are
#' any changes. If no relevant changes are found, returns the last commit.
#'
#' @param modified A character vector of modified file paths.
#'
#' @return The commit hash of the last commit made or found.
#'
commit_and_push <- function(modified) {
  # If there are relevant changes, commit and push
  if (length(modified) > 0) {
    gert::git_add(files = modified)
    last_commit <- gert::git_commit(message = paste("Auto-update:", Sys.time()))
    gert::git_push()
  } else {
    last_commit <- gert::git_log(max = 1)$commit
    message("No relevant changes to commit.")
  }
  last_commit
}

#' Convert Darwin Core Taxonomy to Indented Taxonomic Data Frame
#'
#' Converts a cleaned PPG (Pteridophyte Phylogeny Group) Darwin Core
#' taxonomy data frame to an indented, ordered taxonomic data frame
#' suitable for printing or reporting. The function selects higher
#' taxonomic ranks, orders them according to phylogenetic and
#' classification priorities, and formats the output with markdown-style
#' indentation for each rank.
#'
#' @param ppg A cleaned data frame of PPG taxonomic data, typically the
#'   output of clean_ppg().
#' @param families_in_phy_order A character vector of family names in
#'   phylogenetic order (as returned by make_family_tree()).
#' @param higher_tax_levels Character vector; taxonomic levels to include
#'
#' @return A tibble with columns:
#'   \describe{
#'     \item{taxonID}{Unique taxon identifier.}
#'     \item{scientificName}{Scientific name of the taxon.}
#'     \item{scientificNameAuthorship}{Authorship of the scientific name.}
#'     \item{taxonRank}{Taxonomic rank (e.g., family, order).}
#'     \item{indent}{Markdown-style header string for indentation.}
#'   }
dwc_to_tl <- function(
  ppg,
  families_in_phy_order,
  higher_tax_levels = c(
    "class",
    "subclass",
    "order",
    "suborder",
    "family",
    "subfamily",
    "tribe",
    "subtribe",
    "genus"
  ),
  return_taxlist = TRUE
) {
  require(taxlist)

  # Format PPG data for printing out
  ppg_print <-
    ppg |>
    # Only keeping higher, accepted taxa
    filter(taxonRank %in% higher_tax_levels) |>
    filter(taxonomicStatus == "accepted")

  # Identify higher taxonomic levels actually used
  higher_tax_levels_used <- higher_tax_levels[
    higher_tax_levels %in% ppg_print$taxonRank
  ]

  # Convert to taxonlist format
  res <-
    ppg_print |>
    dplyr::select(
      TaxonConceptID = taxonID,
      TaxonUsageID = taxonID,
      TaxonName = scientificName,
      AuthorName = scientificNameAuthorship,
      Level = taxonRank,
      Parent = parentNameUsageID
    ) |>
    mutate(AcceptedName = TRUE) |>
    as.data.frame() |>
    taxlist::df2taxlist(levels = rev(higher_tax_levels_used))

  if (return_taxlist) {
    return(res)
  }

  ppg_print
}

#' Set Taxon Priority Order for Sorting
#'
#' Determines the priority order of higher taxonomic ranks (class, subclass,
#' order, suborder, family) for sorting and reporting, and checks that all
#' expected taxa are present in the provided data. The function returns a
#' character vector of taxon names in the desired order for sorting.
#'
#' @param ppg A cleaned data frame of PPG taxonomic data, typically the output
#'   of clean_ppg().
#' @param families_in_phy_order A character vector of family names in
#'   phylogenetic order, as returned by make_family_tree().
#'
#' @return A character vector of taxon names in the desired priority order for
#'   sorting.
set_taxon_priority <- function(ppg, families_in_phy_order) {
  # Set priorities for sorting by rank ----
  # Also check that all names are in data

  # - class
  priority_class <- c(
    "Lycopodiopsida",
    "Polypodiopsida"
  )

  class_check <- ppg |>
    filter(taxonRank == "class") |>
    filter(taxonomicStatus == "accepted") |>
    assert(
      in_set(priority_class),
      scientificName,
      success_fun = success_logical
    )

  # - subclass
  priority_subclass <- c(
    "Equisetidae",
    "Ophioglossidae",
    "Marattiidae",
    "Polypodiidae"
  )

  subclass_check <- ppg |>
    filter(taxonRank == "subclass") |>
    filter(taxonomicStatus == "accepted") |>
    assert(
      in_set(priority_subclass),
      scientificName,
      success_fun = success_logical
    )

  # - order
  priority_order <- c(
    # (Lycopodiopsida)
    "Lycopodiales",
    "Isoetales",
    "Selaginellales",
    # (Equisetidae)
    "Equisetales",
    # (Ophioglossidae)
    "Psilotales",
    "Ophioglossales",
    # (Marattiidae)
    "Marattiales",
    # (Polypodiidae)
    "Osmundales",
    "Hymenophyllales",
    "Gleicheniales",
    "Matoniales",
    "Schizaeales",
    "Salviniales",
    "Cyatheales",
    "Polypodiales"
  )

  order_check <- ppg |>
    filter(taxonRank == "order") |>
    filter(taxonomicStatus == "accepted") |>
    assert(
      in_set(priority_order),
      scientificName,
      success_fun = success_logical
    )

  # suborder
  priority_suborder <- c(
    "Saccolomatineae",
    "Lindsaeineae",
    "Pteridineae",
    "Dennstaedtiineae",
    "Aspleniineae",
    "Polypodiineae"
  )

  suborder_check <- ppg |>
    filter(taxonRank == "suborder") |>
    filter(taxonomicStatus == "accepted") |>
    assert(
      in_set(priority_suborder),
      scientificName,
      success_fun = success_logical
    )

  # - family
  priority_family <- c(
    # Lycophytes
    "Lycopodiaceae",
    "Isoetaceae",
    "Selaginellaceae",
    # Ferns are determined from FTOL
    rev(families_in_phy_order)
  )

  family_check <- ppg |>
    filter(taxonRank == "family") |>
    filter(taxonomicStatus == "accepted") |>
    assert(
      in_set(priority_family),
      scientificName,
      success_fun = success_logical
    )

  # Compile all priorities
  c(
    priority_class,
    priority_subclass,
    priority_order,
    priority_suborder,
    priority_family
  )
}
