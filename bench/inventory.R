inventory_days <- 90L
inventory_paths <- 256L

read_inventory <- function(path) {
  bytes <- file.size(path)
  rows_per_sku <- inventory_days * inventory_paths
  stopifnot(bytes > 0, bytes %% rows_per_sku == 0)
  demand <- as.integer(readBin(path, "raw", n = bytes))
  stopifnot(length(demand) == bytes)
  tibble(sku = rep(seq_len(bytes / rows_per_sku), each = rows_per_sku), demand = demand)
}

inventory_metrics <- function(demand, reorder, lot) {
  stock <- rep.int(120L, nrow(demand))
  due_today <- due_tomorrow <- due_in_two_days <- 0L
  lost_units <- cost <- 0L
  for (day in seq_len(ncol(demand))) {
    balance <- stock + due_today - demand[, day]
    stock <- pmax.int(balance, 0L)
    lost <- sum(pmax.int(-balance, 0L))
    order <- stock + due_tomorrow + due_in_two_days <= reorder
    due_today <- due_tomorrow
    due_tomorrow <- due_in_two_days
    due_in_two_days <- lot * order
    lost_units <- lost_units + lost
    cost <- cost + sum(stock) + 20L * lost + 35L * sum(order)
  }
  c(lost_units = lost_units, cost = cost)
}

inventory_policy <- function(demand) {
  units <- sum(demand)
  paths <- t(matrix(demand, nrow = inventory_days, ncol = inventory_paths))
  best_cost <- Inf
  for (reorder in seq.int(40L, 120L, 10L)) {
    for (lot in c(40L, 60L, 80L)) {
      result <- inventory_metrics(paths, reorder, lot)
      lost <- result[[1L]]
      cost <- result[[2L]]
      if (50L * lost < units && cost < best_cost) {
        best_cost <- cost
        best <- c(reorder_point = reorder, order_quantity = lot,
                  loss_rate = lost / units, total_cost = cost)
      }
    }
  }
  if (!is.finite(best_cost)) stop("no replenishment policy meets the fill-rate target")
  best
}

inventory_table <- function(out) {
  bind_cols(select(out, sku), as_tibble(do.call(rbind, out$policy)))
}

check_inventory <- function() {
  demand <- rbind(c(70L, 40L, 40L, 20L, 95L))
  stopifnot(all(inventory_metrics(demand, 60L, 50L) == c(lost_units = 45L, cost = 1095L)))
}
