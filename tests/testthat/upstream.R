# Run the original R files referenced by the Rust and Julia ports, not the ports themselves.
args <- commandArgs(trailingOnly = TRUE)
if (length(args) != 1L) stop("Usage: Rscript tests/testthat/upstream.R /path/to/dplyr")

ports <- Sys.glob(c("tests/testthat/*.rs", "julia/test/testthat/*.jl"))
lines <- unlist(lapply(ports, readLines, encoding = "UTF-8"))
refs <- unique(unlist(regmatches(lines, gregexpr("test-[a-z0-9-]+[.]R", lines))))
stopifnot(length(refs) > 0L)
absent <- setdiff(refs, list.files(file.path(args, "tests", "testthat")))
if (length(absent)) stop("Missing upstream tests: ", paste(absent, collapse = ", "))

names <- sub("^test-(.*)[.]R$", "\\1", refs)
filter <- paste0("^(", paste(names, collapse = "|"), ")$")
testthat::test_local(args, filter = filter)
