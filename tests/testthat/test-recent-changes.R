# list_recent_rhakhis_changes(): the window, the PPG filter, and the cache of
# the change list. run_rhakhis_lookup() is mocked, so nothing is requested
# from Rhakhis.

ok <- function(...) list(json = list(...), status = 0L)
cut_off <- function(...) list(json = list(...), status = 3L)

# Changes, newest first (as lookup.js lists them). Aus is a PPG genus, Zus
# is not.
ch_bus <- change("wfo-0000000005", "Aus", "2026-12-01T10:00:00.000Z")
ch_new <- change("wfo-0000000099", "Zus", "2026-11-30T08:00:00.000Z",
                 parent = "wfo-0000000004")
ch_zus <- change("wfo-0000000098", "Zus", "2026-11-29T12:00:00.000Z")
ch_cus <- change("wfo-0000000006", "Aus", "2026-11-28T09:00:00.000Z")

utc <- function(x) as.POSIXct(x, tz = "UTC")

cache_path <- function() {
  file.path(withr::local_tempdir(.local_envir = parent.frame()), "c.rds")
}

write_cache <- function(path, changes, covered_from = "2026-11-27",
                        server = "live") {
  saveRDS(
    list(server = server, covered_from = utc(covered_from),
         changes = changes),
    path
  )
}

cached_changes <- function(...) {
  purrr::map_dfr(list(...), function(x) {
    tibble::tibble(
      wfo = x$wfo, genus = x$genus, lastModified = x$lastModified,
      acceptedWfo = x$acceptedWfo %||% NA_character_,
      parentWfo = x$parentWfo %||% NA_character_
    )
  })
}

test_that("the window starts at the export's latest modified date", {
  fake <- fake_lookup(ok())
  mock_lookup(fake)
  expect_message(
    list_recent_rhakhis_changes(make_ppg("2026-11-27")),
    "since 2026-11-27T00:00:00Z"
  )
  args <- fake$calls()[[1]]
  expect_equal(arg_value(args, "--recent-since"), "2026-11-27T00:00:00Z")
  expect_equal(arg_value(args, "--max-pages"), "200")
  expect_equal(arg_value(args, "--server"), "live")
})

test_that("margin_days and lookback_days widen the window", {
  fake <- fake_lookup(ok(), ok())
  mock_lookup(fake)
  suppressMessages({
    list_recent_rhakhis_changes(make_ppg("2026-11-27"), margin_days = 2)
    list_recent_rhakhis_changes(make_ppg("2026-11-27"), lookback_days = 30)
  })
  expect_equal(
    arg_value(fake$calls()[[1]], "--recent-since"), "2026-11-25T00:00:00Z"
  )
  since <- utc(sub("Z$", "", arg_value(fake$calls()[[2]], "--recent-since")))
  expect_lte(as.numeric(since), as.numeric(Sys.time()) - 30 * 86400 + 60)
})

test_that("only changes that touch PPG are returned", {
  fake <- fake_lookup(ok(
    ch_bus, # in PPG by ID
    change("wfo-0000000090", "Aus", "2026-11-30T00:00:00.000Z"), # PPG genus
    change("wfo-0000000091", "Xus", "2026-11-30T00:00:00.000Z",
           accepted = "wfo-0000000005"), # synonym of a PPG name
    ch_new, # child of a PPG genus
    ch_zus # unrelated
  ))
  mock_lookup(fake)
  res <- suppressMessages(list_recent_rhakhis_changes(make_ppg()))
  expect_setequal(
    res$wfo,
    c("wfo-0000000005", "wfo-0000000090", "wfo-0000000091", "wfo-0000000099")
  )
  expect_named(
    res, c("wfo", "genus", "lastModified", "acceptedWfo", "parentWfo")
  )
})

test_that("an empty list gives a zero-row tibble with the usual columns", {
  fake <- fake_lookup(ok())
  mock_lookup(fake)
  res <- suppressMessages(list_recent_rhakhis_changes(make_ppg()))
  expect_equal(nrow(res), 0)
  expect_named(
    res, c("wfo", "genus", "lastModified", "acceptedWfo", "parentWfo")
  )
})

test_that("hitting max_pages is an error", {
  fake <- fake_lookup(cut_off(ch_bus))
  mock_lookup(fake)
  expect_error(
    suppressMessages(list_recent_rhakhis_changes(make_ppg(), max_pages = 1)),
    "cut off by max_pages = 1"
  )
})

# Cache ----

test_that("with no cache file, the whole window is requested and cached", {
  path <- cache_path()
  fake <- fake_lookup(ok(ch_bus, ch_zus, ch_cus))
  mock_lookup(fake)
  expect_message(
    res <- list_recent_rhakhis_changes(make_ppg(), cache_file = path),
    "No cache"
  )
  expect_length(fake$calls(), 1)
  expect_equal(
    arg_value(fake$calls()[[1]], "--recent-since"), "2026-11-27T00:00:00Z"
  )
  expect_setequal(res$wfo, c("wfo-0000000005", "wfo-0000000006"))
  # The cache holds the unfiltered list, how far back it is complete, and
  # the server
  cache <- readRDS(path)
  expect_equal(cache$server, "live")
  expect_equal(cache$covered_from, utc("2026-11-27"))
  expect_setequal(
    cache$changes$wfo,
    c("wfo-0000000005", "wfo-0000000098", "wfo-0000000006")
  )
})

test_that("with a complete cache, only changes since a day before its newest
          one are requested, and merged in", {
  path <- cache_path()
  write_cache(path, cached_changes(ch_bus, ch_zus, ch_cus))
  # Aus bus was edited again (now a synonym), and a new name appeared
  bus_again <- change("wfo-0000000005", "Aus", "2026-12-02T09:00:00.000Z",
                      accepted = "wfo-0000000006")
  fake <- fake_lookup(ok(bus_again, ch_new))
  mock_lookup(fake)
  expect_message(
    res <- list_recent_rhakhis_changes(make_ppg(), cache_file = path),
    "Using the cache"
  )
  # Newest cached change is 2026-12-01T10:00; one day of overlap. Nothing
  # to resume.
  expect_length(fake$calls(), 1)
  expect_equal(
    arg_value(fake$calls()[[1]], "--recent-since"), "2026-11-30T10:00:00Z"
  )
  expect_setequal(
    res$wfo, c("wfo-0000000005", "wfo-0000000099", "wfo-0000000006")
  )
  # One row per name, its newest edit
  expect_equal(sum(res$wfo == "wfo-0000000005"), 1)
  expect_equal(
    res$acceptedWfo[res$wfo == "wfo-0000000005"], "wfo-0000000006"
  )
  # The cache now holds the merged, unfiltered list
  cache <- readRDS(path)
  expect_equal(nrow(cache$changes), 4)
  expect_true("wfo-0000000098" %in% cache$changes$wfo)
  expect_equal(cache$covered_from, utc("2026-11-27"))
})

test_that("the cached result equals a full pull of the same changes", {
  # Same changes, served either all at once or as cache + increment
  all_changes <- list(ch_bus, ch_new, ch_zus, ch_cus)
  fake_full <- fake_lookup(do.call(ok, all_changes))
  mock_lookup(fake_full)
  full <- suppressMessages(list_recent_rhakhis_changes(make_ppg()))

  path <- cache_path()
  write_cache(path, cached_changes(ch_zus, ch_cus))
  fake_inc <- fake_lookup(ok(ch_bus, ch_new))
  mock_lookup(fake_inc)
  inc <- suppressMessages(
    list_recent_rhakhis_changes(make_ppg(), cache_file = path)
  )
  expect_equal(dplyr::arrange(inc, wfo), dplyr::arrange(full, wfo))
})

test_that("cached changes older than the window are dropped", {
  path <- cache_path()
  write_cache(path, cached_changes(ch_bus, ch_zus, ch_cus))
  fake <- fake_lookup(ok())
  mock_lookup(fake)
  # A newer export: the window now starts 2026-11-29
  res <- suppressMessages(
    list_recent_rhakhis_changes(make_ppg("2026-11-29"), cache_file = path)
  )
  expect_equal(res$wfo, "wfo-0000000005")
  cache <- readRDS(path)
  expect_equal(cache$covered_from, utc("2026-11-29"))
  expect_setequal(cache$changes$wfo, c("wfo-0000000005", "wfo-0000000098"))
})

test_that("the request never starts before the window start", {
  path <- cache_path()
  write_cache(path, cached_changes(ch_cus)) # newest 2026-11-28T09:00
  fake <- fake_lookup(ok())
  mock_lookup(fake)
  suppressMessages(
    list_recent_rhakhis_changes(make_ppg("2026-11-28"), cache_file = path)
  )
  expect_equal(
    arg_value(fake$calls()[[1]], "--recent-since"), "2026-11-28T00:00:00Z"
  )
})

test_that("an empty cache means the whole window is requested", {
  path <- cache_path()
  write_cache(path, cached_changes())
  fake <- fake_lookup(ok())
  mock_lookup(fake)
  suppressMessages(list_recent_rhakhis_changes(make_ppg(), cache_file = path))
  expect_equal(
    arg_value(fake$calls()[[1]], "--recent-since"), "2026-11-27T00:00:00Z"
  )
})

test_that("an unusable cache means the whole window is requested", {
  bad_caches <- list(
    other_server = function(p) {
      write_cache(p, cached_changes(ch_bus), server = "test")
    },
    old_format = function(p) {
      saveRDS(list(server = "live", since = utc("2026-11-27"),
                   changes = cached_changes(ch_bus)), p)
    },
    not_rds = function(p) writeLines("not an rds file", p),
    wrong_shape = function(p) saveRDS(list(a = 1), p),
    missing_columns = function(p) {
      saveRDS(list(server = "live", covered_from = utc("2026-11-27"),
                   changes = tibble::tibble(wfo = "wfo-0000000005")), p)
    }
  )
  for (nm in names(bad_caches)) {
    path <- cache_path()
    bad_caches[[nm]](path)
    fake <- fake_lookup(ok(ch_bus))
    mock_lookup(fake)
    expect_message(
      list_recent_rhakhis_changes(make_ppg(), cache_file = path),
      "unusable",
      info = nm
    )
    expect_equal(
      arg_value(fake$calls()[[1]], "--recent-since"), "2026-11-27T00:00:00Z",
      info = nm
    )
    # ...and is replaced by a good one
    cache <- readRDS(path)
    expect_equal(cache$server, "live", info = nm)
    expect_equal(cache$covered_from, utc("2026-11-27"), info = nm)
  }
})

# Resuming a cut-off listing ----

test_that("a cut-off listing is saved before the error", {
  path <- cache_path()
  fake <- fake_lookup(cut_off(ch_bus, ch_new))
  mock_lookup(fake)
  expect_error(
    suppressMessages(
      list_recent_rhakhis_changes(make_ppg(), cache_file = path)
    ),
    "complete back to 2026-11-30T08:00:00Z.*next run resumes it"
  )
  cache <- readRDS(path)
  expect_equal(cache$covered_from, utc("2026-11-30 08:00:00"))
  expect_setequal(cache$changes$wfo, c("wfo-0000000005", "wfo-0000000099"))
})

test_that("the next run resumes where the cut-off listing stopped", {
  path <- cache_path()
  # Saved by a run cut off at 2026-11-30T08:00 (two changes listed)
  write_cache(path, cached_changes(ch_bus, ch_new),
              covered_from = "2026-11-30 08:00:00")
  bus_again <- change("wfo-0000000005", "Aus", "2026-12-02T09:00:00.000Z")
  fake <- fake_lookup(
    ok(bus_again), # 1. changes since the cache was made
    ok(ch_new, ch_zus, ch_cus) # 2. the rest of the window
  )
  mock_lookup(fake)
  res <- suppressMessages(list_recent_rhakhis_changes(
    make_ppg(), cache_file = path, max_pages = 10
  ))
  calls <- fake$calls()
  expect_length(calls, 2)
  expect_equal(arg_value(calls[[1]], "--recent-since"), "2026-11-30T10:00:00Z")
  expect_false("--recent-before" %in% calls[[1]])
  # Resume: the whole window, starting just above the cut-off change; one
  # name (Aus bus) was changed after it
  expect_equal(arg_value(calls[[2]], "--recent-since"), "2026-11-27T00:00:00Z")
  expect_equal(
    arg_value(calls[[2]], "--recent-before"), "2026-11-30T08:00:00Z"
  )
  expect_equal(arg_value(calls[[2]], "--start-offset"), "1")
  # What is left of max_pages after the first request
  expect_equal(arg_value(calls[[2]], "--max-pages"), "9")

  expect_setequal(
    res$wfo, c("wfo-0000000005", "wfo-0000000099", "wfo-0000000006")
  )
  expect_equal(
    res$lastModified[res$wfo == "wfo-0000000005"], "2026-12-02T09:00:00.000Z"
  )
  cache <- readRDS(path)
  expect_equal(cache$covered_from, utc("2026-11-27"))
  expect_equal(nrow(cache$changes), 4)
})

test_that("a resumed listing that is cut off again saves its progress", {
  path <- cache_path()
  write_cache(path, cached_changes(ch_bus, ch_new),
              covered_from = "2026-11-30 08:00:00")
  fake <- fake_lookup(ok(), cut_off(ch_new, ch_zus))
  mock_lookup(fake)
  expect_error(
    suppressMessages(
      list_recent_rhakhis_changes(make_ppg(), cache_file = path)
    ),
    "complete back to 2026-11-29T12:00:00Z"
  )
  cache <- readRDS(path)
  expect_equal(cache$covered_from, utc("2026-11-29 12:00:00"))
  expect_setequal(
    cache$changes$wfo,
    c("wfo-0000000005", "wfo-0000000099", "wfo-0000000098")
  )
})

test_that("if the new changes alone are cut off, the cache restarts from
          them", {
  path <- cache_path()
  write_cache(path, cached_changes(ch_zus, ch_cus))
  big <- change("wfo-0000000097", "Zus", "2026-12-03T16:00:00.000Z")
  fake <- fake_lookup(cut_off(big))
  mock_lookup(fake)
  expect_error(
    suppressMessages(
      list_recent_rhakhis_changes(make_ppg(), cache_file = path)
    ),
    "complete back to 2026-12-03T16:00:00Z"
  )
  # No resume in the same run: the budget is used up
  expect_length(fake$calls(), 1)
  cache <- readRDS(path)
  expect_equal(cache$covered_from, utc("2026-12-03 16:00:00"))
  expect_equal(cache$changes$wfo, "wfo-0000000097")
})

test_that("no resume request is made when the budget is used up", {
  path <- cache_path()
  write_cache(path, cached_changes(ch_bus),
              covered_from = "2026-12-01 10:00:00")
  # 1 page budget; the first request returns a full page's worth of changes
  many <- lapply(seq_len(50), function(i) {
    change(sprintf("wfo-00000010%02d", i), "Zus", "2026-12-02T00:00:00.000Z")
  })
  fake <- fake_lookup(do.call(ok, many))
  mock_lookup(fake)
  expect_error(
    suppressMessages(list_recent_rhakhis_changes(
      make_ppg(), cache_file = path, max_pages = 1
    )),
    "complete back to 2026-12-01T10:00:00Z"
  )
  expect_length(fake$calls(), 1)
})

test_that("the cache is neither read nor written with users_file", {
  path <- cache_path()
  write_cache(path, cached_changes(ch_bus))
  before <- readRDS(path)
  fake <- fake_lookup(ok(ch_cus))
  mock_lookup(fake)
  res <- suppressMessages(list_recent_rhakhis_changes(
    make_ppg(), cache_file = path, users_file = "users.csv"
  ))
  args <- fake$calls()[[1]]
  expect_equal(arg_value(args, "--recent-since"), "2026-11-27T00:00:00Z")
  expect_equal(arg_value(args, "--user-file"), "users.csv")
  expect_true("--only-active" %in% args)
  # Only this editor's changes, not the cached ones
  expect_equal(res$wfo, "wfo-0000000006")
  expect_equal(readRDS(path), before)

  # A cut-off editor listing is an error, and nothing is saved
  fake2 <- fake_lookup(cut_off(ch_cus))
  mock_lookup(fake2)
  expect_error(
    suppressMessages(list_recent_rhakhis_changes(
      make_ppg(), cache_file = path, users_file = "users.csv"
    )),
    "cut off by max_pages"
  )
  expect_equal(readRDS(path), before)
})

test_that("the cache directory is created if needed", {
  dir <- withr::local_tempdir()
  path <- file.path(dir, "nested", "dir", "c.rds")
  fake <- fake_lookup(ok(ch_bus))
  mock_lookup(fake)
  suppressMessages(list_recent_rhakhis_changes(make_ppg(), cache_file = path))
  expect_true(file.exists(path))
})

test_that("parse_rhakhis_time() reads lookup.js times as UTC", {
  expect_equal(
    parse_rhakhis_time("2026-12-02T18:20:51.000Z"),
    utc("2026-12-02 18:20:51")
  )
  expect_equal(
    parse_rhakhis_time("2026-12-02T18:20:51Z"), utc("2026-12-02 18:20:51")
  )
})
