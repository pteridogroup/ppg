source("R/packages.R")
source("R/functions.R")
source("R/functions_patch.R")

# Need to increase download timeout for WFO data
timeout_old <- getOption("timeout")
options(timeout = 1200)
on.exit({
  timeout <- timeout_old
})

tar_plan(
  # Tests ----
  # Unit tests (tests/testthat). They re-run when a test file or a tested
  # function changes; list each tested function or object below so that
  # targets tracks it (functions they call are tracked automatically).
  tar_target(
    test_files,
    list.files("tests", pattern = "\\.R$", recursive = TRUE,
               full.names = TRUE),
    format = "file"
  ),
  tar_target(
    tests,
    {
      list(
        # R/functions.R
        load_ppg_from_wfo, tidy_ppg, check_self_accepted, export_fixes,
        fix_export_errors, validate_ppg, clean_ppg, get_ladderized_tips,
        dwc_to_tl, write_csv_tar, set_taxon_priority,
        # R/functions_patch.R
        ppg_nom_status_pass, ppg_nom_status_na, ppg_compare_cols,
        strip_html, rhakhis_to_ppg_row, diff_ppg_row, build_ppg_patch,
        apply_ppg_patch, list_recent_rhakhis_changes, parse_rhakhis_time,
        read_recent_cache, make_rhakhis_patch, write_rhakhis_patch
      )
      run_tests(test_files)
    }
  ),
  # Download WFO backbone exported from Rhakhis. Waits for the tests, so
  # that failing code neither queries Rhakhis nor commits data: everything
  # else that touches Rhakhis or git is downstream of this target.
  tar_target(
    wfo_backbone_zip,
    {
      tests
      download_wfo_backbone(
        url = "https://rhakhis-live.rbge.info/api/downloads/dwc/_uber.zip", # nolint
        dest = "_targets/user/_uber.zip"
      )
    },
    cue = tar_cue(mode = "always"),
    format = "file"
  ),
  # Load and clean PPG data ----
  ppg_raw = load_ppg_from_wfo(wfo_backbone_zip),
  # Tidy, and correct known errors in the export (export_fixes in
  # R/functions.R; warns when a fix is no longer needed)
  ppg_export = fix_export_errors(tidy_ppg(ppg_raw)),
  # Patch: live Rhakhis edits not yet in the export (which lags by days).
  # Queries Rhakhis read-only on every run; see .claude/skills/rhakhis-patch
  tar_target(
    rhakhis_patch,
    make_rhakhis_patch(
      ppg_export, cache_file = ".cache/rhakhis/recent_changes.rds"
    ),
    cue = tar_cue(mode = "always")
  ),
  # Record the patch (data/rhakhis_patch/) so it is reviewed and committed
  tar_file(
    rhakhis_patch_files,
    write_rhakhis_patch(rhakhis_patch, "data/rhakhis_patch")
  ),
  ppg = clean_ppg(ppg_export, patch = rhakhis_patch$patch),
  # Make family-level tree ---
  phy_family = make_family_tree(),
  # Get families in 'phylogenetic' order
  families_in_phy_order = get_ladderized_tips(phy_family),

  # Format data ----
  # - convert DarwinCore format to dataframe in taxonomic order for printing
  #   (only includes accepted taxa at genus and higher)
  ppg_tl = dwc_to_tl(ppg, families_in_phy_order),

  # Output data files ----
  # - Taxonomic treatment (markdown)
  tar_quarto(
    ppg_md,
    "ppg.Qmd",
    quiet = FALSE
  ),
  tar_file(
    ppg_csv,
    write_csv_tar(ppg, "data/ppg.csv")
  ),
  # Commit and push the data files if modified
  ppg_data_status = check_git_status(
    c(ppg_md, ppg_csv, rhakhis_patch_files)
  ),
  last_commit = commit_and_push(ppg_data_status$modified_files)
)
