# Coverage: ordinary numeric, string and logical columns, with distinct NA/NaN.
# Numeric widths may differ in Rust; values and missing states must match.
# Excludes lag(order_by), data.table missing-placement sort variants and GForce
# mixed-NA/NaN reduction details. Dependent summaries are migrated with mutate.
# Real dplyr/data.table results; no replacement implementations of their verbs.
suppressPackageStartupMessages({ library(dplyr); library(data.table) })
script <- sub("^--file=", "", grep("^--file=", commandArgs(), value = TRUE))
folder <- dirname(normalizePath(script))
results <- list()
frames <- list()

encode <- function(x) {
  if (is.numeric(x) && is.nan(x)) return("NaN")
  if (is.na(x)) return("NA")
  if (is.double(x)) return(sprintf("%.17g", x))
  as.character(x)
}
record <- function(name, expr) {
  value <- suppressWarnings(tryCatch(eval(substitute(expr), parent.frame()), error = identity))
  frames[[name]] <<- value
  if (inherits(value, "error")) {
    out <- data.table(case = name, status = "ERROR", rows = 0L, columns = "", types = "",
      groups = "", values = "", error = gsub("[\r\n\t]+", " ", conditionMessage(value)))
  } else {
    cells <- vapply(seq_len(nrow(value)), function(i)
      paste(vapply(value, function(column) encode(column[i]), ""), collapse = "|"), "")
    out <- data.table(case = name, status = "OK", rows = nrow(value),
      columns = paste(names(value), collapse = "|"),
      types = paste(vapply(value, typeof, ""), collapse = "|"),
      groups = paste(group_vars(value), collapse = "|"),
      values = paste(cells, collapse = ";"), error = "")
  }
  results[[length(results) + 1L]] <<- out
}

d <- tibble(id = 1:7, site = c("b", "A", "a", "b", NA, "A", "B"),
  Q = c(3, NA, 1, 3, 2, NaN, 0), P = c(0, 1, 2, NA, 4, 5, 6))
record("filter_missing_predicates", filter(d, Q != 1))
record("filter_combines_with_and", filter(d, Q > 1, P >= 0))
record("filter_explicit_missing", filter(d, is.na(Q) | Q > 2))
record("filter_empty_keeps_schema", filter(d, Q > 100))
record("three_valued_logic", tibble(a = c(FALSE, TRUE, NA, NA), b = c(NA, NA, FALSE, TRUE)) |>
  mutate(and = a & b, or = a | b, not = !a))
record("select_reorders_columns", select(d, P, id, Q))
record("select_no_columns_keeps_height", select(d, character()))
record("select_missing_name_errors", select(d, all_of(c("Q", "missing"))))
record("select_any_of_skips_missing", select(d, any_of(c("Q", "missing", "site"))))
record("select_keeps_group_keys", select(group_by(d, site), Q))
record("mutate_new_columns_sequential", select(d, id, Q) |>
  mutate(Q2 = Q * 2, Q3 = Q2 + 1, constant = 7))
record("mutate_replaces_in_place_sequential", select(d, id, Q) |>
  mutate(Q = Q + 1, Q2 = Q * 2))
parallel <- as.data.table(select(d, id, Q))
parallel[, `:=`(Q = Q + 1, Q2 = Q * 2)]
record("datatable_assign_rhs_parallel", parallel)
record("mutate_new_column_before", mutate(d, valid = !is.na(Q), .before = Q))
record("mutate_remove_column", mutate(d, P = NULL))
record("mutate_invalid_length_errors", mutate(d, invalid = c(1, 2)))
record("group_dplyr_sorted_character", d |> group_by(site) |>
  summarise(ids = paste(id, collapse = ":"), n = n(), .groups = "drop"))
record("group_datatable_first_seen", as.data.table(d)[,
  .(ids = paste(id, collapse = ":"), n = .N), by = site])
record("group_datatable_keyby", as.data.table(d)[,
  .(ids = paste(id, collapse = ":"), n = .N), keyby = site])
keys <- tibble(key = c(NA, NaN, 1, NA, NaN, 1), id = 1:6)
record("group_dplyr_distinguishes_na_nan", keys |> group_by(key) |>
  summarise(ids = paste(id, collapse = ":"), .groups = "drop"))
record("group_datatable_distinguishes_na_nan", as.data.table(keys)[,
  .(ids = paste(id, collapse = ":")), by = key])
summary_data <- tibble(site = rep(c("wet", "missing", "mixed", "nan"), each = 2),
  Q = c(1, 3, NA, NA, NA, 5, NaN, NaN))
record("summarise_missing_and_na_rm", summary_data |> group_by(site) |>
  summarise(n = n(), sum = sum(Q), mean = mean(Q), min = min(Q), max = max(Q),
    sum_rm = sum(Q, na.rm = TRUE), mean_rm = mean(Q, na.rm = TRUE),
    min_rm = min(Q, na.rm = TRUE), max_rm = max(Q, na.rm = TRUE), .groups = "drop"))
missing_order <- tibble(group = rep(c("na_nan", "nan_na"), each = 4),
  Q = c(1, NA, NaN, 2, 1, NaN, NA, 2))
record("summarise_mixed_na_nan_dplyr", missing_order |> group_by(group) |>
  summarise(sum = sum(Q), mean = mean(Q), min = min(Q), max = max(Q), .groups = "drop"))
record("summarise_empty_ungrouped", tibble(Q = double()) |>
  summarise(n = n(), sum = sum(Q), mean = mean(Q), min = min(Q), max = max(Q)))
record("summarise_empty_grouped", tibble(site = character(), Q = double()) |>
  group_by(site) |> summarise(n = n(), sum = sum(Q), .groups = "drop"))
record("summarise_sequential_expressions", summary_data |> group_by(site) |>
  summarise(total = sum(Q, na.rm = TRUE), twice = total * 2, .groups = "drop"))
record("summarise_drops_last_group_only", tibble(a = c("b", "a", "b"), b = c(2, 1, 1), Q = c(4, 5, 6)) |>
  group_by(a, b) |> summarise(total = sum(Q)))
record("grouped_mutate_restores_row_order", group_by(d, site) |>
  mutate(previous = lag(Q), total = sum(Q, na.rm = TRUE)))
record("arrange_ascending_missing_last", arrange(d, Q))
record("arrange_descending_missing_last", arrange(d, desc(Q)))
record("arrange_multiple_keys", arrange(d, site, desc(Q)))
missing_order_rows <- tibble(id = 1:6, Q = c(NaN, NA, NaN, NA, 2, 1))
record("arrange_mixed_missing_stable_ascending", arrange(missing_order_rows, Q))
record("arrange_mixed_missing_stable_descending", arrange(missing_order_rows, desc(Q)))
record("comparisons_na_nan_are_unknown", tibble(Q = c(NA, NaN, 1, 2)) |>
  mutate(eq = Q == 1, gt = Q > 1, ne = Q != 1))
v <- c(10, NA, 30, 50)
record("lag_lead_and_shift_padding", tibble(Q = v, lag = dplyr::lag(v), lead = dplyr::lead(v),
  shift = data.table::shift(v), delta = v - dplyr::lag(v)))
record("lag_two_fill_zero", tibble(Q = v, lag = dplyr::lag(v, n = 2, default = 0)))
record("base_diff_shortens_length", tibble(delta = diff(v)))
record("cumsum_na_propagates", tibble(Q = c(1, NA, 3, 4)) |> mutate(total = cumsum(Q)))
record("cumsum_nan_then_na", tibble(Q = c(1, NaN, 3, NA, 5)) |> mutate(total = cumsum(Q)))
record("cumsum_na_then_nan", tibble(Q = c(1, NA, 3, NaN, 5)) |> mutate(total = cumsum(Q)))

oracle <- rbindlist(results)

# Row 0 stores height, grouping keys and ordered schema; positive rows store cells.
# NA and NaN have distinct tags; schema retains the column type even for empty data.
golden <- list()
cell <- function(case, row, column, tag, value = "") {
  golden[[length(golden) + 1L]] <<- data.table(case, row, column, tag, value)
}
for (name in names(frames)) {
  value <- frames[[name]]
  if (inherits(value, "error")) {
    cell(name, 0L, "", "error")
    next
  }
  cell(name, 0L, "", "height", as.character(nrow(value)))
  cell(name, 0L, "", "groups", paste(group_vars(value), collapse = "|"))
  for (column in names(value)) cell(name, 0L, column, paste0("schema:", typeof(value[[column]])))
  for (row in seq_len(nrow(value))) for (column in names(value)) {
    x <- value[[column]][row]
    tag <- if (is.numeric(x) && is.nan(x)) "nan" else if (is.na(x)) "na" else typeof(x)
    cell(name, row, column, tag, if (tag %in% c("na", "nan")) "" else encode(x))
  }
}
fwrite(rbindlist(golden), file.path(folder, "golden.csv"), quote = FALSE)
writeLines(c(R.version.string, paste("dplyr", packageVersion("dplyr")),
  paste("data.table", packageVersion("data.table")), paste("LC_COLLATE", Sys.getlocale("LC_COLLATE"))),
  file.path(folder, "versions.txt"))
cat(sprintf("Real R semantics oracle: %d cases (%d expected errors)\n", nrow(oracle), sum(oracle$status == "ERROR")))
