# 从仓库根目录运行：Rscript examples/bench_flood.R [行数] [次数]
suppressPackageStartupMessages({
  library(data.table)
  library(dplyr)
  library(lubridate)
  library(Ipaper)
  library(purrr)
  library(glue)
  library(magrittr)
})
source("flood_divide.R")
args <- commandArgs(TRUE)
n <- if (length(args) >= 1) as.integer(args[1]) else 87600L
runs <- if (length(args) >= 2) as.integer(args[2]) else 5L
stopifnot(n >= 336L, runs >= 1L)
setDTthreads(1L)
Sys.setenv(POLARS_MAX_THREADS = 1L, TZ = "UTC")

# 固定站点配置，避免把本地 YAML 读取或绘图算进任一实现。
get_config <- function(SITE) list(Q_min = 15, Q_peak = 100, q.max = 250, prcp.max = 50)
input <- tempfile(fileext = ".csv")
prefix <- tempfile()
rust <- function(reps, extend = 3) {
  cmd <- c("run", "--quiet", "--release", "--example", "flood_divide", "--",
           shQuote(input), shQuote(prefix), reps, 15, 100, extend * 3600)
  out <- system2("cargo", cmd, stdout = TRUE)
  stopifnot(is.null(attr(out, "status")))
  as.numeric(out)
}

fixture <- function(n) {
  i <- seq_len(n) - 1L
  h <- i %% 336L
  # 两段洪峰扩展后二次并组；中间低流量只进明细、不进汇总。
  Q <- fcase(h %in% c(24:28, 78:82, 210:218), 120 + h / 8,
             h == 140, 100, h == 160, 15, h %% 17 == 0, NA_real_, default = 1)
  P <- fcase(h %% 13 == 0, NA_real_, h < 160 | (i %/% 336L) %% 2 == 1, 0.5, default = 0)
  data.table(time = 946684800 + i * 3600, Q_obs = Q, P, site = "test", sample_id = i)
}

verify <- function(d, extend = 3) {
  fwrite(d, input, scipen = 999)
  d <- copy(d)[, time := as.POSIXct(time, origin = "1970-01-01", tz = "UTC")]
  invisible(capture.output(ref <- suppressMessages(flood_divide(d, "test", extend))))
  rust(0L, extend)
  for (name in c("data", "info")) {
    expected <- copy(if (name == "data") ref$data else ref$info_flood)
    for (col in intersect(c("time", "date_beg", "date_end"), names(expected))) {
      set(expected, j = col, value = as.numeric(expected[[col]]))
    }
    actual <- fread(paste0(prefix, "-", name, ".csv"))
    stopifnot(identical(names(expected), names(actual)), nrow(expected) == nrow(actual))
    for (col in names(expected)) {
      x <- expected[[col]]
      y <- actual[[col]]
      if (is.numeric(x) && is.numeric(y)) {
        x <- as.numeric(x)
        y <- as.numeric(y)
      }
      ok <- if (col %in% c("days", "Q_mean")) all(abs(x - y) <= 1e-12) else identical(x, y)
      if (!ok) stop(name, "$", col, " differs")
    }
  }
  cat(sprintf("一致：%d 行输入，%d 场事件，%d 行明细\n", nrow(d), nrow(ref$info_flood), nrow(ref$data)))
  d
}

# 不规则观测、缺 P 列；再校验含缺测、剔除少雨事件的完整计时样本。
invisible(verify(fixture(672L)[sample_id %% 7L != 0, !"P"]))
# 时间差恰为 48 小时、重复时间戳、P 总量恰为 1，以及扩展窗口重叠。
edge <- data.table(time = c(0, 48, 48, 51, 120, 200, 300) * 3600,
                   Q_obs = c(120, 16, NA, 1, 100, 150, 125), P = c(2, 0, NA, 0, 2, 1, 2))
invisible(verify(edge))
invisible(verify(edge, extend = 80))
d <- verify(fixture(n))
run_r <- function() invisible(capture.output(invisible(suppressMessages(flood_divide(d, "test")))))
r_sec <- replicate(runs, system.time(run_r())[["elapsed"]])
rs_sec <- rust(runs)
cat(sprintf("%d 次中位数：R %.4f s，Rust %.4f s，加速 %.1f 倍\n",
            runs, median(r_sec), median(rs_sec), median(r_sec) / median(rs_sec)))
