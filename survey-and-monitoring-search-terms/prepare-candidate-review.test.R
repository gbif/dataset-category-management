args <- commandArgs(trailingOnly = FALSE)
script_arg <- grep("^--file=", args, value = TRUE)
script_dir <- dirname(normalizePath(sub("^--file=", "", script_arg[[1]]), mustWork = TRUE))
source(file.path(script_dir, "..", "R", "search-term-matching.R"))
expressions <- as.list(parse(file.path(script_dir, "prepare-candidate-review.R")))
helper <- Filter(function(expression) {
    is.call(expression) && identical(expression[[1]], as.name("<-")) &&
        identical(expression[[2]], as.name("matching_excerpt"))
}, expressions)
stopifnot(length(helper) == 1L)
eval(helper[[1]])

description <- paste0(
    "<p>The alter records do not qualify.</p>",
    "<p>Records from (LTER), a bird monitoring programme.</p>",
    "<script>Another LTER match.</script>"
)
excerpt <- matching_excerpt(description, c("lter", "bird monitoring"))
stopifnot(grepl("Records from (LTER)", excerpt, fixed = TRUE),
          !grepl("alter", excerpt, fixed = TRUE),
          !grepl("Another", excerpt, fixed = TRUE),
          identical(matching_excerpt("<p>Songbird monitorings.</p>", "bird monitoring"), ""),
          identical(matching_excerpt("", "lter"), ""))
cat("Candidate review excerpt tests passed (no API calls).\n")
