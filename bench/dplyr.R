suppressPackageStartupMessages(library(dplyr))

analyze <- function(d) {
  d |>
    filter(Q > 15) |>
    group_by(site) |>
    summarise(Q_mean = mean(Q), count = n())
}

args <- commandArgs(TRUE)
n <- file.size(args[2]) / 16
con <- file(args[2], "rb")
d <- tibble(site = readBin(con, double(), n), Q = readBin(con, double(), n))
close(con)
out <- analyze(d)
switch(args[1],
  verify = {
    options(digits = 17)
    write.table(out, stdout(), sep = "\t", row.names = FALSE, quote = FALSE)
  },
  warm = for (i in seq_len(as.integer(args[3]))) {
    t <- proc.time()[["elapsed"]]
    analyze(d)
    cat(proc.time()[["elapsed"]] - t, "\n")
  },
  cold = NULL,
  stop("unknown mode")
)
