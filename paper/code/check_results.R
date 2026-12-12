suppressPackageStartupMessages(library(dplyr))
root <- commandArgs(trailingOnly = TRUE)[1]
read_table <- function(dir, name) {
  read.csv(file.path(dir, paste0(name, ".csv")), na.strings = "missing")
}

check <- function(dir, name, expected) {
  actual <- read_table(dir, name)
  stopifnot(identical(names(actual), names(expected)), nrow(actual) == nrow(expected))
  for (key in names(actual)) {
    x <- actual[[key]]
    y <- expected[[key]]
    if (!identical(is.na(x), is.na(y)) || !identical(is.nan(x), is.nan(y)) ||
        !isTRUE(all.equal(x, y, tolerance = 1e-13))) {
      stop("Mismatch in ", dir, "/", name, ": ", key)
    }
  }
}

lookup <- read_table(root, "lookup")
for (i in 1:100) {
  dir <- file.path(root, i)
  data <- read_table(dir, "data")
  rates <- data |>
    group_by(site) |>
    summarise(rows = n(), used = sum(is.finite(flow)),
              rate = if (used == 0) NA_real_ else mean(flow[is.finite(flow)] >= 100))
  check(dir, "rates", rates)
  valid <- data |> filter(is.finite(flow)) |> group_by(site)
  check(dir, "stats", valid |> summarise(rows = n(), peak = max(flow), total = sum(flow)))
  peaks <- valid |> slice_max(flow, n = 1) |> ungroup() |> arrange(site, id)
  check(dir, "peaks", peaks)
  joined <- left_join(data, lookup, by = "site", relationship = "many-to-many")
  check(dir, "joined", joined)
}
message("100 inputs × 4 workflows match R dplyr")
