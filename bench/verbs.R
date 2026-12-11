suppressPackageStartupMessages(library(dplyr))

args <- commandArgs(TRUE)
workload <- args[1]
mode <- args[2]
d <- read.csv(args[3])
if (workload == "left_join") {
  d$row_id <- seq_len(nrow(d))
  sites <- data.frame(site = sprintf("s%02d", 0:36), region = (0:36) %% 5L)
} else if (workload == "bind_union") {
  extra <- head(d[c("site", "x", "w")], 1000)
  extra$w <- extra$w + 0.5
  extra$flag <- 1L
} else if (workload == "bind_rows") {
  extra <- head(d, 1000)
}
code <- switch(workload,
  across = "d |> group_by(site) |> summarise(across(c(x, y), sum, .names = '{.col}_sum'))",
  mutate = "d |> mutate(total = x + y)",
  mutate_nested = "d |> mutate(score = (x - y) * (w + 1L)) |> mutate(adjusted = abs(score) + x * x)",
  mutate_grouped = "d |> group_by(site) |> mutate(centered = x - min(x)) |> mutate(score = centered * (w + 1L)) |> ungroup()",
  mutate_mixed = "d |> group_by(batch) |> mutate(span = (max(y) - min(x)) / 2) |> mutate(v = (span - w) * (x + y)) |> ungroup()",
  count = "d |> count(site, batch, wt = w)",
  select = "d |> select(y, site, x)",
  summarize = "d |> summarize(total = sum(x))",
  rename = "d |> rename(station = site, score = y)",
  arrange = "d |> arrange(x, y)",
  relocate = "d |> relocate(w)",
  summarize_multi = "d |> summarize(low = min(y), total = sum(w), high = max(x))",
  arrange_mixed = "d |> arrange(batch, desc(w), site)",
  relocate_after = "d |> relocate(w, batch, .after = y)",
  group_by = "d |> group_by(site, batch)",
  left_join = "d |> left_join(sites, by = \"site\")",
  bind_rows = "d |> bind_rows(extra)",
  bind_union = "d |> bind_rows(extra)"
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
