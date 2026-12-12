args <- commandArgs(TRUE)
if (args[1] == "prepare_pbc") {
  dir <- args[2]
  write.csv(survival::pbcseq[c("id", "day", "chol", "platelet")], file.path(dir, "pbcseq.csv"),
            row.names = FALSE, quote = FALSE)
  write.csv(survival::pbc[c("id", "stage", "sex")], file.path(dir, "pbc.csv"),
            row.names = FALSE, quote = FALSE)
  quit(save = "no")
}
if (args[1] %in% c("prepare", "prepare_examples")) {
  dir <- args[2]
  write.csv(dplyr::starwars[c("species", "height")], file.path(dir, "starwars.csv"),
            row.names = FALSE, quote = FALSE)
  write.csv(dplyr::storms[c("name", "year", "wind", "pressure")], file.path(dir, "storms.csv"),
            row.names = FALSE, quote = FALSE)
  if (args[1] == "prepare_examples") quit(save = "no")
  write.csv(datasets::airquality[c("Month", "Temp", "Ozone")],
            file.path(dir, "airquality.csv"), row.names = FALSE, quote = FALSE)
  source <- "https://raw.githubusercontent.com/tidyverse/nycflights13/df98ef215aa8216fe0838a0b8ac5bada646d814c/data/flights.rda"
  file <- tempfile()
  download.file(source, file, mode = "wb", quiet = TRUE)
  data <- new.env()
  load(file, envir = data)
  unlink(file)
  stopifnot(nrow(data$flights) == 336776)
  write.csv(data$flights[c("carrier", "origin", "dep_delay")],
            file.path(dir, "flights.csv"), row.names = FALSE, quote = FALSE)
  quit(save = "no")
}

suppressPackageStartupMessages(library(dplyr))
case <- args[1]
mode <- args[2]
if (case == "inventory") {
  script <- sub("^--file=", "", grep("^--file=", commandArgs(), value = TRUE))
  source(file.path(dirname(script), "inventory.R"))
  d <- read_inventory(args[3])
  if (mode == "verify") check_inventory()
} else if (case == "pbc") {
  d <- read.csv(file.path(args[3], "pbcseq.csv"))
  patients <- read.csv(file.path(args[3], "pbc.csv"))
} else {
  d <- read.csv(args[3])
}
if (case == "flight_peaks") d$flight_row <- seq_len(nrow(d))
center <- function(x) x - mean(x)
square <- function(x) x^2

# Huber IRLS with a fixed cutoff in sales units and an initial least-squares fit.
huber_slope <- function(temperature, y) {
  x <- temperature - mean(temperature)
  terms <- cbind(1, x, y, x * x, x * y)
  intercept <- slope <- 0
  w <- rep(1, length(x))
  for (iter in seq_len(100L)) {
    if (iter > 1L) w <- pmin.int(1, 7 / abs(y - (intercept + slope * x)))
    s <- crossprod(w, terms)
    det <- s[1] * s[4] - s[2]^2
    if (det <= 0) stop("singular fit")
    a <- (s[3] * s[4] - s[2] * s[5]) / det
    b <- (s[1] * s[5] - s[2] * s[3]) / det
    if (iter > 1L && max(abs(a - intercept), abs(b - slope)) <= 1e-8) return(b)
    intercept <- a
    slope <- b
  }
  stop("Huber fit did not converge")
}
if (case == "huber" && mode == "verify") {
  # Six clean points and one outlier: the clipped score adds 7 / 4 to the slope.
  x <- c(-1, -1, 0, 0, 1, 1, 1)
  y <- 2 * x + c(0, 0, 0, 0, 0, 0, 30)
  stopifnot(abs(huber_slope(x, y) - (2 + 7 / 4)) < 1e-8)
}

code <- switch(case,
  inventory = "d |> group_by(sku) |> summarise(policy = list(inventory_policy(demand))) |>
    inventory_table()",
  huber = "d |> group_by(store) |> summarise(slope = huber_slope(temperature, sales))",
  pbc = "d |> filter(day > 0, !is.na(chol), !is.na(platelet)) |>
    inner_join(patients, by = 'id') |> group_by(stage, sex) |>
    summarise(visits = n(), average = mean(chol), .groups = 'drop') |> arrange(stage, sex)",
  species = "d |> group_by(species) |> summarise(rows = n(), height = mean(height, na.rm = TRUE)) |>
    filter(rows > 1) |> arrange(desc(rows), species)",
  hurricanes = "d |> group_by(year, name) |>
    summarise(peak = max(wind), low = min(pressure), .groups = 'drop') |>
    filter(peak >= 96) |> arrange(year, desc(peak), name)",
  annual_peaks = "{ peaks <- d |> group_by(year) |> summarise(peak = max(wind));
    d |> inner_join(peaks, by = 'year') |> filter(wind == peak) |>
    distinct(year, name, peak) |> arrange(desc(peak), year, name) }",
  strong_winds = "d |> rename(wind_kt = wind) |> filter(wind_kt >= 64) |>
    select(year, name, wind_kt)",
  airquality = "d |> filter(Temp >= 80, Ozone > 15) |> group_by(Month) |>
    summarise(rows = n(), average = mean(Ozone), peak = max(Ozone))",
  flights = "d |> filter(dep_delay > 15) |> group_by(carrier, origin) |>
    summarise(rows = n(), average = mean(dep_delay), total = sum(dep_delay), .groups = 'drop')",
  flight_delays = "d |> filter(!is.na(dep_delay)) |> group_by(origin, carrier) |>
    summarise(rows = n(), average = mean(dep_delay), .groups = 'drop') |>
    filter(rows >= 2, average > 10) |> arrange(desc(average), origin, carrier)",
  flight_peaks = "{ peaks <- d |> filter(!is.na(dep_delay)) |> group_by(origin) |>
      summarise(peak = max(dep_delay));
    d |> inner_join(peaks, by = 'origin') |> filter(dep_delay == peak) }",
  mutate = "d |> filter(dep_delay > 15) |> group_by(carrier, origin) |>
    mutate(anomaly = center(dep_delay), squared = square(anomaly)) |>
    summarise(rows = n(), variance = mean(squared), .groups = 'drop')"
)
t <- as.numeric(Sys.time())
query <- parse(text = code)
out <- eval(query)
first <- as.numeric(Sys.time()) - t
if (mode == "verify") {
  stopifnot(!is_grouped_df(out))
  options(digits = 17)
  write.table(out, stdout(), sep = "\t", row.names = FALSE, quote = FALSE)
} else if (mode == "cold") {
  cat(first, "\n")
} else {
  for (i in seq_len(as.integer(args[4]))) {
    t <- as.numeric(Sys.time())
    eval(query)
    cat(as.numeric(Sys.time()) - t, "\n")
  }
}
