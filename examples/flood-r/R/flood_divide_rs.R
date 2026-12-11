flood_divide_rs <- function(d, Q_min, Q_peak, extend = 3) {
  if (!is.data.frame(d) || !inherits(d[["time"]], "POSIXct") || !is.numeric(d[["Q_obs"]])) {
    stop("d must contain POSIXct time and numeric Q_obs columns", call. = FALSE)
  }
  rain <- d[["P"]]
  if (!is.null(rain) && !is.numeric(rain)) stop("P must be numeric", call. = FALSE)
  is_scalar <- function(x) is.numeric(x) && length(x) == 1L && is.finite(x)
  if (!all(vapply(list(Q_min, Q_peak, extend), is_scalar, logical(1)))) {
    stop("Q_min, Q_peak and extend must be finite numbers", call. = FALSE)
  }
  res <- .Call(
    wrap__flood_indices, as.double(d[["time"]]), as.double(d[["Q_obs"]]),
    if (!is.null(rain)) as.double(rain), as.double(Q_min), as.double(Q_peak), extend * 3600
  )
  if (!is.null(res$error)) stop(res$error, call. = FALSE)

  info <- data.table::as.data.table(res$info)
  tz <- attr(d[["time"]], "tzone", exact = TRUE)
  if (!length(tz)) tz <- ""
  for (name in c("date_beg", "date_end")) {
    date <- as.POSIXct(info[[name]], origin = "1970-01-01", tz = tz)
    data.table::set(info, j = name, value = date)
  }
  data.table::set(info, j = "group_name", value = format(info$date_beg, "%Y.%m.%d"))
  data.table::set(info, j = "label_days", value = sprintf("%.1f days", info$days))
  data.table::setcolorder(info, c("group", "group_name", "date_beg", "date_end", "days", "label_days"))

  rows <- res$row
  data <- d[rows, , drop = FALSE]
  if (!is.data.table(data)) data.table::setDT(data)
  data.table::set(data, j = "group", value = as.integer(res$group))
  data.table::set(data, j = "group_name", value = info$group_name[match(res$group, info$group)])
  data.table::setcolorder(data, c("group", "group_name"))
  list(data = data, info_flood = info)
}
