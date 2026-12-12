# 从仓库根目录运行：Rscript examples/flood-r/check.R [站点数据.rds]
suppressPackageStartupMessages({
  library(data.table)
  library(dplyr)
  library(lubridate)
  library(Ipaper)
  library(purrr)
  library(glue)
  library(magrittr)
  library(floodr)
})
source("examples/flood_divide.R")
source("examples/flood/fixtures.R")
Sys.setenv(POLARS_MAX_THREADS = 1L, TZ = "UTC")
setDTthreads(1L)
get_config <- function(SITE) list(Q_min = 15, Q_peak = 100, q.max = 250, prcp.max = 50)

as_station <- function(d, tz = "UTC") {
  copy(d)[, time := as.POSIXct(time, origin = "1970-01-01", tz = tz)]
}

run_r <- function(d, extend = 3) {
  if (!is.data.table(d)) d <- as.data.table(d)
  invisible(capture.output(out <- suppressMessages(flood_divide(d, "test", extend))))
  out
}

verify <- function(d, extend = 3) {
  ref <- run_r(d, extend)
  got <- flood_divide_rs(d, 15, 100, extend)
  stopifnot(identical(names(got), names(ref)))
  for (table in names(ref)) {
    stopifnot(identical(names(got[[table]]), names(ref[[table]])), nrow(got[[table]]) == nrow(ref[[table]]))
    for (col in names(ref[[table]])) {
      x <- got[[table]][[col]]
      y <- ref[[table]][[col]]
      if (is.numeric(x) && is.numeric(y) && !is.object(x) && !is.object(y)) {
        x <- as.double(x)
        y <- as.double(y)
      }
      same <- if (col %in% c("Q_mean", "days")) isTRUE(all.equal(x, y, tolerance = 1e-12, scale = 1)) else identical(x, y)
      if (!same) stop(table, "$", col, " differs")
    }
  }
  cat(sprintf("一致：%d 行输入，%d 场事件，%d 行明细\n", nrow(d), nrow(got$info_flood), nrow(got$data)))
}

small <- as_station(flood_fixture(672L)[sample_id %% 7L != 0, !"P"], "America/New_York")
invisible(small[, sensor := factor(ifelse(sample_id %% 2L == 0, "A", "B"))])
verify(small)
verify(as.data.frame(small))
edge <- as_station(flood_edge_fixture())
verify(edge)
verify(edge, extend = 80)
empty <- flood_divide_rs(small[0], 15, 100)
stopifnot(nrow(empty$data) == 0L, nrow(empty$info_flood) == 0L)
bad_extend <- tryCatch(flood_divide_rs(small, 15, 100, -1), error = conditionMessage)
stopifnot(grepl("extend must be nonnegative", bad_extend, fixed = TRUE))

args <- commandArgs(TRUE)
d <- if (length(args)) readRDS(args[[1L]]) else as_station(flood_fixture(87600L))
verify(d)
ref_sec <- replicate(5, system.time(invisible(run_r(d)))[["elapsed"]])
native_sec <- replicate(5, system.time(invisible(flood_divide_rs(d, 15, 100)))[["elapsed"]])
cat(sprintf("R 内端到端中位数：参考 %.4f s，原生绑定 %.4f s\n", median(ref_sec), median(native_sec)))
