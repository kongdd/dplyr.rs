# 从仓库根目录运行：Rscript crates/runner/tests/compare.R /path/to/dplyr-run
args <- commandArgs(TRUE)
stopifnot(length(args) == 1L)
binary <- normalizePath(args[[1L]], mustWork = TRUE)
fixtures <- normalizePath("crates/runner/tests/fixtures", mustWork = TRUE)

compare <- function() {
  work <- tempfile()
  dir.create(work)
  old <- setwd(work)
  on.exit({ setwd(old); unlink(work, recursive = TRUE) })
  stopifnot(all(file.copy(file.path(fixtures, c("analysis.R", "obs.csv")), ".")))

  suppressPackageStartupMessages(sys.source("analysis.R", envir = new.env()))
  expected <- data.table::fread("out.csv")
  unlink("out.csv")
  stopifnot(system2(binary, "analysis.R") == 0L)
  actual <- data.table::fread("out.csv")
  stopifnot(isTRUE(all.equal(actual, expected, tolerance = 1e-12)))
  cat(sprintf("R 和 Rust 执行同一脚本，%d 行、%d 列逐列一致\n", nrow(actual), ncol(actual)))
}

compare()
