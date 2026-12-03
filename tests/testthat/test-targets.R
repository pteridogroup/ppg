# The `tests` target in _targets.R must name every function or object from
# R/ that the tests use: targets only tracks the names its command mentions,
# so a function missing from that list could change without the tests
# re-running.

# Names assigned at the top level of an R file
defined_names <- function(path) {
  exprs <- parse(path, keep.source = FALSE)
  is_assign <- vapply(exprs, function(e) {
    is.call(e) && as.character(e[[1]]) %in% c("<-", "=") && is.name(e[[2]])
  }, logical(1))
  vapply(exprs[is_assign], function(e) as.character(e[[2]]), character(1))
}

# Symbols (variables and function calls) used in R files
used_symbols <- function(paths) {
  unique(unlist(lapply(paths, function(p) {
    pd <- utils::getParseData(parse(p, keep.source = TRUE))
    pd$text[pd$token %in% c("SYMBOL", "SYMBOL_FUNCTION_CALL")]
  })))
}

# The command of tar_target(tests, ...) in _targets.R
tests_target_command <- function(path) {
  found <- NULL
  walk <- function(e) {
    if (!is.call(e)) return()
    if (identical(e[[1]], as.name("tar_target")) && length(e) >= 3 &&
          identical(e[[2]], as.name("tests"))) {
      found <<- e[[3]]
      return()
    }
    for (arg in as.list(e)[-1]) if (!missing(arg)) walk(arg)
  }
  for (e in parse(path, keep.source = FALSE)) walk(e)
  found
}

test_that("the tests target lists every function the tests use", {
  root <- file.path("..", "..")
  r_files <- file.path(root, "R", c("functions.R", "functions_patch.R"))
  defined <- unlist(lapply(r_files, defined_names))
  test_files <- list.files(".", pattern = "\\.R$")
  used <- intersect(used_symbols(test_files), defined)
  # run_rhakhis_lookup() is replaced by a fake in the tests, not tested
  used <- setdiff(used, "run_rhakhis_lookup")

  command <- tests_target_command(file.path(root, "_targets.R"))
  expect_false(is.null(command))
  listed <- all.names(command)
  missing_names <- setdiff(used, listed)
  expect(
    length(missing_names) == 0,
    paste0(
      "Add to the `tests` target in _targets.R (so that targets re-runs ",
      "the tests when they change): ",
      paste(missing_names, collapse = ", ")
    )
  )
})
