\name{flood_divide_rs}
\alias{flood_divide_rs}
\title{Delineate Flood Events with the Native Kernel}
\usage{
flood_divide_rs(d, Q_min, Q_peak, extend = 3)
}
\arguments{
  \item{d}{Single-station data frame or data table with ascending, non-missing
  whole-second \code{POSIXct} \code{time}, numeric \code{Q_obs}, and optional numeric \code{P}.}
  \item{Q_min}{Minimum discharge for identifying observations.}
  \item{Q_peak}{Minimum peak discharge for retaining an event.}
  \item{extend}{Hours added to each side of a peak window, in whole-second increments.}
}
\value{A list of two data tables, \code{data} (observation detail) and
\code{info_flood} (event summaries).}
\description{Runs the flood delineation kernel in the current R process,
without intermediate files.}
