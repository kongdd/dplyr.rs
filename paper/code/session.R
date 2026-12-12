args <- commandArgs(trailingOnly = TRUE)
suppressPackageStartupMessages(library(dplyr))
d <- read.csv(args[1], header = FALSE, col.names = c("site", "year", "flow"))

measure <- function(keys, cutoff) {
  code <- sprintf(
    "d |> group_by(%s) |>
       summarise(peak = max(flow), low = min(flow), .groups = 'drop') |>
       filter(peak >= %d) |> arrange(%s)",
    keys, cutoff, keys
  )
  start <- Sys.time()
  out <- eval(parse(text = code))
  end <- Sys.time()
  elapsed <- as.numeric(difftime(end, start, units = "secs")) * 1000
  list(ms = elapsed, out = out)
}

results <- Map(measure, c("site", "site", "site, year", "site, year"), c(950, 990, 990, 950))
for (i in seq_along(results)) {
  cat(results[[i]]$ms, "\n")
  write.csv(results[[i]]$out, file.path(args[2], paste0(i, ".csv")), row.names = FALSE)
}
