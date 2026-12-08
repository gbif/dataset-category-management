args <- commandArgs(trailingOnly = FALSE)
script_arg <- grep("^--file=", args, value = TRUE)
script_dir <- dirname(normalizePath(sub("^--file=", "", script_arg[[1]]), mustWork = TRUE))
source(file.path(script_dir, "analyze-search-terms.R"))

key <- "7a25f7aa-03fb-4322-aaeb-66719e1a9527"
other_key <- "be1da29a-e222-495a-8b61-acdb156b445e"
input <- tempfile(fileext = ".tsv")
writeLines(c(
    "human (1 = fits)\tai-assessment\tdescriptionMatchSentences\tsearchTermsFound\tgbifDatasetLink",
    paste("0", "", "", "survey; count", "shifted", paste0("https://www.gbif.org/dataset/", key),
          sep = "\t"),
    paste("1", "", "", "survey", paste0("https://www.gbif.org/dataset/", other_key), sep = "\t")
), input)
parsed <- read_assessments(input)
stopifnot(identical(parsed$datasetKey, c(key, other_key)),
          identical(parsed$human, c("0", "1")),
          identical(parsed$searchTermsFound, c("survey; count", "survey")))
write(paste("2", "", "", "survey", paste0("https://www.gbif.org/dataset/", key), sep = "\t"),
      input, append = TRUE)
conflict <- tryCatch(read_assessments(input), error = identity)
stopifnot(inherits(conflict, "error"),
          grepl("Conflicting human assessments", conditionMessage(conflict)))
unlink(input)

datasets <- data.frame(
    datasetKey = c("a", "a", "b", "c", "d"),
    human = c("0", "0", "1", "2", ""),
    searchTermsFound = c("Count; count; survey", "count", "survey", "count; uncertain", "count"),
    stringsAsFactors = FALSE
)
results <- analyze_terms(datasets)
count <- results$summary[results$summary$term == "count", ]
survey <- results$summary[results$summary$term == "survey", ]
uncertain <- results$summary[results$summary$term == "uncertain", ]
stopifnot(count$total_datasets == 3L, count$false_positives == 1L,
          count$needs_review == 1L, count$unreviewed == 1L,
          count$reviewed_datasets == 1L, count$false_positive_rate == 1,
          count$precision == 0,
          survey$true_positives == 1L, survey$false_positives == 1L,
          survey$false_positive_rate == 0.5, survey$precision == 0.5,
          uncertain$reviewed_datasets == 0L, is.na(uncertain$false_positive_rate),
          is.na(uncertain$precision), nrow(results$false_positives) == 2L,
          results$summary$term[[1]] == "count")
stopifnot(count$net_false_positives == 1L, count$more_harm_than_good,
          survey$net_false_positives == 0L, !survey$more_harm_than_good,
          !uncertain$more_harm_than_good,
          identical(results$harmful_terms$term, "count"))

balanced <- data.frame(
    datasetKey = letters[1:7],
    human = c("0", "0", "0", "1", "0", "1", "1"),
    searchTermsFound = c("harmful", "harmful", "harmful", "harmful", "useful", "useful", "useful"),
    stringsAsFactors = FALSE
)
balance <- analyze_terms(balanced)
stopifnot(identical(balance$harmful_terms$term, "harmful"),
          balance$harmful_terms$net_false_positives == 2L,
          !balance$summary$more_harm_than_good[balance$summary$term == "useful"])
no_harm <- analyze_terms(balanced[balanced$searchTermsFound == "useful", ])
stopifnot(nrow(no_harm$harmful_terms) == 0L)

overlap <- data.frame(
    datasetKey = c("a", "a", "b", "c", "d", "e"),
    human = c("1", "1", "0", "2", "", "1"),
    searchTermsFound = c("alpha; beta; alpha", "beta", "alpha; removed", "beta", "beta", "removed"),
    stringsAsFactors = FALSE
)
exclusive <- analyze_terms(overlap, c("alpha", "beta", "unmatched"))$exclusive_terms
alpha <- exclusive[exclusive$term == "alpha", ]
beta <- exclusive[exclusive$term == "beta", ]
unmatched <- exclusive[exclusive$term == "unmatched", ]
stopifnot(alpha$total_datasets == 2L, alpha$exclusive_datasets == 1L,
          alpha$exclusive_false_positives == 1L, alpha$shared_datasets == 1L,
          beta$total_datasets == 3L, beta$exclusive_datasets == 2L,
          beta$exclusive_needs_review == 1L, beta$exclusive_unreviewed == 1L,
          unmatched$total_datasets == 0L, unmatched$exclusive_datasets == 0L,
          identical(exclusive$term, c("unmatched", "alpha", "beta")),
          all(exclusive$exclusive_datasets ==
              exclusive$exclusive_true_positives + exclusive$exclusive_false_positives +
              exclusive$exclusive_needs_review + exclusive$exclusive_unreviewed))
none <- analyze_terms(overlap, "absent")$exclusive_terms
stopifnot(none$total_datasets == 0L, none$exclusive_datasets == 0L)
cat("Search-term analysis tests passed.\n")
