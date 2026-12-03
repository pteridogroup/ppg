# Load the pipeline's packages and functions, as _targets.R does. testthat
# runs helpers with the working directory set to tests/testthat.
local({
  root <- file.path("..", "..")
  suppressPackageStartupMessages(source(file.path(root, "R", "packages.R")))
})
source(file.path("..", "..", "R", "functions.R"))
source(file.path("..", "..", "R", "functions_patch.R"))
