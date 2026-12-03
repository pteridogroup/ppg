# Run the test suite from the project root:
#   Rscript tests/testthat.R
# The tests need no network access: Rhakhis lookups are mocked.
testthat::test_dir("tests/testthat", stop_on_failure = TRUE)
