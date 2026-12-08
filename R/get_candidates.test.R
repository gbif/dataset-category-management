args <- commandArgs(trailingOnly = FALSE)
script_arg <- grep("^--file=", args, value = TRUE)
script_dir <- dirname(normalizePath(sub("^--file=", "", script_arg[[1]]), mustWork = TRUE))
source(file.path(script_dir, "search-term-matching.R"))

stopifnot(identical(
    matches_search_term(c("alter", "alters", "LTER", "(LTER)", "LTER,", "LTER-site",
                         "lter2", "2lter", "lter_name", NA_character_), "lter"),
    c(FALSE, FALSE, TRUE, TRUE, TRUE, TRUE, FALSE, FALSE, FALSE, FALSE)
))
stopifnot(identical(
    matches_search_term(c("Bird monitoring.", "(bird monitoring)", "songbird monitoring",
                         "bird monitorings", "bird and monitoring"), "bird monitoring"),
    c(TRUE, TRUE, FALSE, FALSE, FALSE)
))
stopifnot(identical(
    matches_search_term(c("relev\u00e9", "(RELEV\u00c9)", "relev\u00e9s",
                         "\u00e9lter", "lter\u00e9"), "lter"),
    rep(FALSE, 5L)
))
stopifnot(all(matches_search_term(c("relev\u00e9", "(RELEV\u00c9)"), "relev\u00e9")),
          !matches_search_term("relev\u00e9s", "relev\u00e9"))
stopifnot(matches_search_term("(C++)", "C++"),
          !matches_search_term("CCC", "C++"),
          matches_search_term("a.b,", "a.b"),
          !matches_search_term("axb", "a.b"),
          matches_search_term("Monitoring [plot]", "[plot]"),
          !matches_search_term("metabarcoding", "metabarcod"),
          matches_search_term("eDNA.", "eDNA"),
          !matches_search_term("preDNA", "eDNA"))
invalid <- tryCatch(matches_search_term("title", ""), error = identity)
stopifnot(inherits(invalid, "error"))
cat("Candidate whole-term matching tests passed (no API calls).\n")
