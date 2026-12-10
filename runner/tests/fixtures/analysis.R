library(dplyr)

obs <- data.table::fread("obs.csv")
grouped <- obs |>
  filter(Q_obs > 15) |>
  group_by(site)
out <- grouped |>
  summarise(Q_mean = mean(Q_obs, na.rm = TRUE), count = n()) |>
  arrange(desc(Q_mean))

data.table::fwrite(out, "out.csv")
