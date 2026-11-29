# Preview the Rhakhis patch outside the pipeline
#
# The pipeline makes and applies the patch itself (targets rhakhis_patch,
# rhakhis_patch_files and ppg in _targets.R, using R/functions_patch.R). This
# script runs the same functions by hand, to see what a patch would contain
# before tar_make(), or to look at the list of recent Rhakhis edits only.
#
# Run from the project root:
#   Rscript .claude/skills/rhakhis-patch/scripts/ppg_rhakhis_patch.R [options]
#     --zip F              the Rhakhis export (default _targets/user/_uber.zip,
#                          written by the wfo_backbone_zip target)
#     --server live|test   Rhakhis to query (default live)
#     --lookback-days N    widen the window to at least N days ago (default: none;
#                          see list_recent_rhakhis_changes())
#     --max-pages N        cap on requests for the list of recent changes, 50
#                          changes each (default 20; raise only with the user's OK)
#     --users-file F       csv of Rhakhis editors (an `orcid` column; keep it
#                          outside the repo): only their edits are listed
#     --dry-run            list the recent edits in scope; fetch nothing, write
#                          nothing
#     --out-dir D          write the files here (default: a temporary
#                          directory, so the pipeline's data/rhakhis_patch/ is
#                          left alone)

suppressPackageStartupMessages({
  library(dplyr)
  library(readr)
  library(stringr)
  library(purrr)
  # Must be attached, not just called with `::`: dwctaxon internals look up
  # the `dct_terms` dataset on the search path (used by apply_ppg_patch())
  library(dwctaxon)
})
source("R/functions.R")
source("R/functions_patch.R")

args <- commandArgs(trailingOnly = TRUE)
opt <- function(name, default = NULL) {
  i <- match(paste0("--", name), args)
  if (is.na(i)) default else args[i + 1]
}
zip_file <- opt("zip", "_targets/user/_uber.zip")
server <- opt("server", "live")
lookback_days <- opt("lookback-days")
if (!is.null(lookback_days)) lookback_days <- as.numeric(lookback_days)
max_pages <- as.integer(opt("max-pages", 20))
users_file <- opt("users-file")
out_dir <- opt("out-dir", file.path(tempdir(), "rhakhis_patch"))

if (!file.exists(zip_file)) {
  stop(zip_file, " not found. Run the wfo_backbone_zip target (or pass --zip).",
       call. = FALSE)
}
ppg_export <- load_ppg_from_wfo(zip_file) |> tidy_ppg() |> fix_export_errors()
message("Export ", zip_file, ": ", nrow(ppg_export), " records")

recent <- list_recent_rhakhis_changes(
  ppg_export, lookback_days = lookback_days, max_pages = max_pages,
  server = server, users_file = users_file
)
if ("--dry-run" %in% args) {
  message("--dry-run: ", nrow(recent), " edits in scope (newest first)")
  print(arrange(recent, desc(lastModified)), n = 50)
  quit(save = "no")
}

built <- make_rhakhis_patch(ppg_export, server = server, recent = recent)
files <- write_rhakhis_patch(built, out_dir)
message("Wrote ", paste(files, collapse = ", "))
print(built$changes, n = 100)
# Check that the patched table validates, as the pipeline would
patched <- clean_ppg(ppg_export, patch = built$patch)
message("Patched table validates: ", nrow(patched), " records")
