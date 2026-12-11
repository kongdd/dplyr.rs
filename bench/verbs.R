suppressPackageStartupMessages(library(dplyr))

args <- commandArgs(TRUE)
workload <- args[1]
mode <- args[2]
d <- read.csv(args[3])
code <- switch(workload,
  across = "d |> group_by(site) |> summarise(across(c(x, y), sum, .names = '{.col}_sum'))",
  count = "d |> count(site, batch, wt = w)",
  select = "d |> select(y, site, x)",
  rename = "d |> rename(station = site, score = y)",
  group_by = "d |> group_by(site, batch)"
)

verify <- function(out) {
  options(digits = 17)
  emit <- function(table) write.table(table, sep = "\t", row.names = FALSE, quote = FALSE)
  emit(out)
  if (is_grouped_df(out)) {
    cat("\n")
    groups <- group_data(out)
    groups$.rows <- vapply(groups$.rows, paste, character(1L), collapse = ",")
    emit(groups)
  }
}

if (mode == "warm") {
  query <- parse(text = code)
  invisible(eval(query))
  for (i in seq_len(as.integer(args[4]))) {
    t <- as.numeric(Sys.time())
    out <- eval(query)
    cat(as.numeric(Sys.time()) - t, "\n")
  }
} else if (mode == "cold") {
  t <- as.numeric(Sys.time())
  out <- eval(parse(text = code))
  cat(as.numeric(Sys.time()) - t, "\n")
} else {
  stopifnot(mode == "verify")
  verify(eval(parse(text = code)))
}
