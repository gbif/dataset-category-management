read_assessments <- function(path) {
    lines <- readLines(path, encoding = "UTF-8", warn = TRUE)
    if (length(lines) < 2L) stop("Review TSV must contain a header and dataset rows.")
    fields <- strsplit(lines, "\t", fixed = TRUE)
    header <- fields[[1]]
    header[[1]] <- sub("^\ufeff", "", header[[1]])
    if (!startsWith(header[[1]], "human (") ||
        length(header) < 4L || header[[4]] != "searchTermsFound" ||
        tail(header, 1L) != "gbifDatasetLink") {
        stop("Expected human first, searchTermsFound fourth, and gbifDatasetLink last.")
    }
    records <- fields[-1L]
    if (any(lengths(records) < 4L)) stop("Incomplete dataset row in review TSV.")
    human <- vapply(records, function(row) trimws(row[[1]]), character(1))
    if (any(!human %in% c("", "0", "1", "2"))) {
        stop("Human assessments must be 0, 1, 2, or blank.")
    }
    links <- vapply(records, function(row) trimws(tail(row, 1L)), character(1))
    link_pattern <- paste0(
        "^https://www\\.gbif\\.org/dataset/",
        "[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-",
        "[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$"
    )
    if (any(!grepl(link_pattern, links))) stop("Invalid GBIF dataset link in review TSV.")
    # These fields remain aligned even when later metadata columns shift.
    datasets <- data.frame(
        datasetKey = tolower(sub("^https://www\\.gbif\\.org/dataset/", "", links)),
        human = human,
        searchTermsFound = vapply(records, function(row) row[[4]], character(1)),
        stringsAsFactors = FALSE
    )
    assessments <- split(datasets$human, datasets$datasetKey)
    if (any(vapply(assessments, function(values) length(unique(values)) > 1L, logical(1)))) {
        stop("Conflicting human assessments for the same dataset key.")
    }
    datasets
}

analyze_terms <- function(datasets, configured_terms = NULL) {
    entries <- lapply(seq_len(nrow(datasets)), function(i) {
        terms <- unique(tolower(trimws(strsplit(
            datasets$searchTermsFound[[i]], ";", fixed = TRUE
        )[[1]])))
        terms <- terms[nzchar(terms)]
        if (length(terms) == 0L) return(NULL)
        data.frame(
            term = terms,
            datasetKey = datasets$datasetKey[[i]],
            human = datasets$human[[i]],
            stringsAsFactors = FALSE
        )
    })
    pairs <- unique(do.call(rbind, entries))
    if (is.null(pairs) || nrow(pairs) == 0L) stop("No non-empty search terms found.")
    if (is.null(configured_terms)) configured_terms <- unique(pairs$term)
    if (!is.character(configured_terms) || length(configured_terms) == 0L ||
        anyNA(configured_terms) || any(!nzchar(trimws(configured_terms)))) {
        stop("Configured search terms must be non-empty strings.")
    }
    configured_terms <- unique(tolower(trimws(configured_terms)))
    active_pairs <- pairs[pairs$term %in% configured_terms, , drop = FALSE]
    match_counts <- table(active_pairs$datasetKey)
    active_pairs$exclusive <- as.integer(match_counts[active_pairs$datasetKey]) == 1L
    exclusive_terms <- do.call(rbind, lapply(configured_terms, function(term) {
        rows <- active_pairs[active_pairs$term == term, , drop = FALSE]
        exclusive <- rows[rows$exclusive, , drop = FALSE]
        data.frame(
            term = term,
            total_datasets = nrow(rows),
            exclusive_datasets = nrow(exclusive),
            shared_datasets = nrow(rows) - nrow(exclusive),
            exclusive_true_positives = sum(exclusive$human == "1"),
            exclusive_false_positives = sum(exclusive$human == "0"),
            exclusive_needs_review = sum(exclusive$human == "2"),
            exclusive_unreviewed = sum(exclusive$human == ""),
            stringsAsFactors = FALSE
        )
    }))
    exclusive_terms <- exclusive_terms[order(
        exclusive_terms$exclusive_datasets, exclusive_terms$total_datasets,
        exclusive_terms$term
    ), , drop = FALSE]
    rownames(exclusive_terms) <- NULL
    summary <- do.call(rbind, lapply(split(pairs, pairs$term), function(rows) {
        positives <- sum(rows$human == "1")
        false_positives <- sum(rows$human == "0")
        reviewed <- positives + false_positives
        data.frame(
            term = rows$term[[1]],
            total_datasets = nrow(rows),
            true_positives = positives,
            false_positives = false_positives,
            net_false_positives = false_positives - positives,
            more_harm_than_good = false_positives > positives,
            needs_review = sum(rows$human == "2"),
            unreviewed = sum(rows$human == ""),
            reviewed_datasets = reviewed,
            false_positive_rate = if (reviewed > 0L) false_positives / reviewed else NA_real_,
            precision = if (reviewed > 0L) positives / reviewed else NA_real_,
            stringsAsFactors = FALSE
        )
    }))
    summary <- summary[order(
        -summary$false_positives, -summary$false_positive_rate, summary$term,
        na.last = TRUE
    ), , drop = FALSE]
    rownames(summary) <- NULL
    harmful_terms <- summary[summary$more_harm_than_good, , drop = FALSE]
    harmful_terms <- harmful_terms[order(
        -harmful_terms$net_false_positives, -harmful_terms$false_positive_rate,
        harmful_terms$term
    ), , drop = FALSE]
    rownames(harmful_terms) <- NULL
    false_positives <- pairs[pairs$human == "0", c("term", "datasetKey"), drop = FALSE]
    false_positives <- false_positives[order(
        match(false_positives$term, summary$term), false_positives$datasetKey
    ), , drop = FALSE]
    false_positives$gbifDatasetLink <- paste0(
        "https://www.gbif.org/dataset/", false_positives$datasetKey
    )
    rownames(false_positives) <- NULL
    list(summary = summary, harmful_terms = harmful_terms,
         false_positives = false_positives, exclusive_terms = exclusive_terms)
}

main <- function() {
    args <- commandArgs(trailingOnly = FALSE)
    script_arg <- grep("^--file=", args, value = TRUE)
    if (length(script_arg) == 0L) stop("Could not determine the script location.")
    script_dir <- dirname(normalizePath(
        sub("^--file=", "", script_arg[[1]]), mustWork = TRUE
    ))
    input <- file.path(script_dir, "sam-candidates - Datasets.tsv")
    results_dir <- file.path(script_dir, "results")
    datasets <- read_assessments(input)
    configured_terms <- yaml::yaml.load_file(file.path(
        script_dir, "..", "category-configs", "SurveyAndMonitoring.yaml"
    ))$keep$searchQuery
    if (is.null(configured_terms)) stop("Category config has no keep.searchQuery terms.")
    results <- analyze_terms(datasets, configured_terms)
    if (!dir.exists(results_dir) && !dir.create(results_dir)) {
        stop("Could not create results directory.")
    }
    write.csv(results$summary, file.path(results_dir, "search-term-quality.csv"),
              row.names = FALSE, na = "", fileEncoding = "UTF-8")
    write.csv(results$false_positives, file.path(results_dir, "search-term-false-positives.csv"),
              row.names = FALSE, na = "", fileEncoding = "UTF-8")
    write.csv(results$harmful_terms, file.path(results_dir, "search-terms-more-harm-than-good.csv"),
              row.names = FALSE, na = "", fileEncoding = "UTF-8")
    write.csv(results$exclusive_terms, file.path(results_dir, "search-term-exclusive-datasets.csv"),
              row.names = FALSE, na = "", fileEncoding = "UTF-8")
    cat("Unique datasets:", length(unique(datasets$datasetKey)), "\n")
    cat("Terms:", nrow(results$summary), "\n")
    cat("Datasets without search terms:",
        sum(!nzchar(trimws(datasets$searchTermsFound))), "\n")
    cat("Terms with more false positives than true positives:",
        nrow(results$harmful_terms), "\n")
    cat("Ranked by excess false positives (equal weight for positives and negatives):\n")
    print(results$harmful_terms, row.names = FALSE)
    cat("Configured terms with no exclusive datasets:",
        sum(results$exclusive_terms$exclusive_datasets == 0L), "\n")
    cat("Configured terms matching no datasets:",
        sum(results$exclusive_terms$total_datasets == 0L), "\n")
    cat("Least exclusive dataset contributions among terms with matches:\n")
    print(utils::head(results$exclusive_terms[
        results$exclusive_terms$total_datasets > 0L, , drop = FALSE
    ], 20L), row.names = FALSE)
    cat("Results saved to:", results_dir, "\n")
}

if (sys.nframe() == 0L) main()
