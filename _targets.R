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
  # Download WFO backbone exported from Rhakhis
  tar_target(
    wfo_backbone_zip,
    download_wfo_backbone(
      url = "https://rhakhis-live.rbge.info/api/downloads/dwc/_uber.zip", # nolint
      dest = "_targets/user/_uber.zip"
    ),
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
    make_rhakhis_patch(ppg_export),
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
  # patch to fix missing Cryptocaulaceae
  # should be able to remove this after updating FTOL
  families_in_phy_order_patched = append(
    families_in_phy_order,
    "Cryptocaulaceae",
    after = which(families_in_phy_order == "Nephrolepidaceae")
  ) |> unique(),


  # Format data ----
  # - convert DarwinCore format to dataframe in taxonomic order for printing
  #   (only includes accepted taxa at genus and higher)
  ppg_tl = dwc_to_tl(ppg, families_in_phy_order_patched),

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
