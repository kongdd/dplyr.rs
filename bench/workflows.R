args <- commandArgs(TRUE)
if (args[1] == "prepare") {
  dir <- args[2]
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
d <- read.csv(args[3])
center <- function(x) x - mean(x)
square <- function(x) x^2
code <- switch(case,
  airquality = "d |> filter(Temp >= 80, Ozone > 15) |> group_by(Month) |>
    summarise(rows = n(), average = mean(Ozone), peak = max(Ozone))",
  flights = "d |> filter(dep_delay > 15) |> group_by(carrier, origin) |>
    summarise(rows = n(), average = mean(dep_delay), total = sum(dep_delay), .groups = 'drop')",
  mutate = "d |> filter(dep_delay > 15) |> group_by(carrier, origin) |>
    mutate(anomaly = center(dep_delay), squared = square(anomaly)) |>
    summarise(rows = n(), variance = mean(squared), .groups = 'drop')"
)
t <- proc.time()[["elapsed"]]
out <- eval(parse(text = code))
first <- proc.time()[["elapsed"]] - t
if (mode == "verify") {
  options(digits = 17)
  write.table(out, stdout(), sep = "\t", row.names = FALSE, quote = FALSE)
} else if (mode == "cold") {
  cat(first, "\n")
} else {
  query <- parse(text = code)
  batch <- if (case == "mutate") 1L else 20L
  for (i in seq_len(as.integer(args[4]))) {
    t <- proc.time()[["elapsed"]]
    for (j in seq_len(batch)) eval(query)
    cat((proc.time()[["elapsed"]] - t) / batch, "\n")
  }
}
