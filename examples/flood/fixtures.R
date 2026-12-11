flood_fixture <- function(n) {
  i <- seq_len(n) - 1L
  h <- i %% 336L
  # 两段洪峰扩展后二次并组；中间低流量只进明细、不进汇总。
  Q <- fcase(h %in% c(24:28, 78:82, 210:218), 120 + h / 8,
             h == 140, 100, h == 160, 15, h %% 17 == 0, NA_real_, default = 1)
  P <- fcase(h %% 13 == 0, NA_real_, h < 160 | (i %/% 336L) %% 2 == 1, 0.5, default = 0)
  data.table(time = 946684800 + i * 3600, Q_obs = Q, P, site = "test", sample_id = i)
}

# 时间差恰为 48 小时、重复时间戳、P 总量恰为 1，以及扩展窗口重叠。
flood_edge_fixture <- function() {
  data.table(time = c(0, 48, 48, 51, 120, 200, 300) * 3600,
             Q_obs = c(120, 16, NA, 1, 100, 150, 125), P = c(2, 0, NA, 0, 2, 1, 2),
             site = "test")
}
