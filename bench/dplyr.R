suppressPackageStartupMessages(library(dplyr))

analyze <- function(d) {
  d |>
    filter(Q > 15) |>
    group_by(site) |>
    summarise(Q_mean = mean(Q), count = n())
}

analyze_keys <- function(d) {
  d |> group_by(site) |> summarise(rows = n(), total = sum(value))
}

args <- commandArgs(TRUE)
keys_case <- args[1] == "keys"
if (keys_case) args <- args[-1]
con <- file(args[2], "rb")
if (keys_case) {
  ids <- readBin(con, integer(), file.size(args[2]) / 4)
  labels <- sprintf("site_%06d", seq_len(max(ids)))
  d <- tibble(site = labels[ids], value = seq_along(ids) %% 13L)
  f <- analyze_keys
} else {
  n <- file.size(args[2]) / 16
  d <- tibble(site = readBin(con, double(), n), Q = readBin(con, double(), n))
  f <- analyze
}
close(con)
start <- proc.time()[["elapsed"]]
out <- f(d)
first_seconds <- proc.time()[["elapsed"]] - start
switch(args[1],
  verify = {
    options(digits = 17)
    write.table(out, stdout(), sep = "\t", row.names = FALSE, quote = FALSE)
  },
  warm = for (i in seq_len(as.integer(args[3]))) {
    t <- proc.time()[["elapsed"]]
    f(d)
    cat(proc.time()[["elapsed"]] - t, "\n")
  },
  cold = cat(first_seconds, "\n"),
  stop("unknown mode")
)
