args <- commandArgs(trailingOnly = FALSE)
script_arg <- grep("^--file=", args, value = TRUE)
if (length(script_arg) == 0L) stop("Could not determine the script location.")
script_dir <- dirname(normalizePath(sub("^--file=", "", script_arg[[1]]), mustWork = TRUE))
source(file.path(script_dir, "..", "R", "search-term-matching.R"))
candidate_file <- file.path(script_dir, "..", "candidate-tsv", "SurveyAndMonitoring.tsv")
output_file <- file.path(script_dir, "survey-and-monitoring-candidates-for-review.tsv")
cache_file <- file.path(script_dir, "results", "candidate-review-metadata.rds")

read_review <- function(path) {
    read.delim(path, quote = "", comment.char = "", na.strings = NULL,
               colClasses = "character", check.names = FALSE, fileEncoding = "UTF-8")
}

fetch_record <- function(key, kind) {
    for (attempt in seq_len(3L)) {
        result <- tryCatch({
            record <- if (kind == "dataset") {
                rgbif::dataset_get(key, curlopts = list(timeout = 60))
            } else {
                rgbif::organizations(uuid = key, curlopts = list(timeout = 60))$data
            }
            if (!identical(record$key, key)) stop("GBIF returned an unexpected key.")
            list(key = key, record = record, error = "")
        }, error = function(error) {
            list(key = key, record = NULL, error = conditionMessage(error))
        })
        if (!nzchar(result$error)) return(result)
        if (attempt < 3L) Sys.sleep(attempt * 2)
    }
    result
}

cache <- if (file.exists(cache_file)) readRDS(cache_file) else {
    list(dataset = list(), organization = list())
}

fetch_missing <- function(keys, kind) {
    missing <- setdiff(unique(keys), names(cache[[kind]]))
    if (length(missing) == 0L) return(invisible(NULL))
    cluster <- parallel::makeCluster(6L)
    on.exit(parallel::stopCluster(cluster))
    completed <- 0L
    for (batch in split(missing, ceiling(seq_along(missing) / 60L))) {
        results <- parallel::parLapplyLB(cluster, batch, fetch_record, kind = kind)
        for (result in results) {
            if (!nzchar(result$error)) cache[[kind]][[result$key]] <<- result$record
        }
        saveRDS(cache, cache_file)
        failed <- results[vapply(results, function(result) nzchar(result$error), logical(1))]
        if (length(failed) > 0L) {
            for (result in failed) warning(result$key, ": ", result$error, call. = FALSE)
            stop("Metadata requests failed. Output unchanged; rerun to resume from cache.")
        }
        completed <- completed + length(batch)
        cat(kind, "metadata fetched:", completed, "/", length(missing), "\n")
        flush.console()
    }
}

text_value <- function(value) {
    if (is.null(value)) return("")
    if (length(value) != 1L || is.na(value)) stop("Invalid text value in GBIF metadata.")
    as.character(value)
}

matching_excerpt <- function(description, terms) {
    if (!nzchar(trimws(description)) || length(terms) == 0L) return("")
    document <- xml2::read_html(paste0("<html><body>", description, "</body></html>"),
                               options = c("RECOVER", "NOERROR", "NOWARNING", "NONET"))
    xml2::xml_remove(xml2::xml_find_all(document, "//script | //style"))
    blocks <- xml2::xml_find_all(document, "//p | //div | //br | //li | //h1 | //h2 | //h3")
    for (node in blocks) xml2::xml_add_sibling(node, "span", "\n", .where = "after")
    sentences <- stringi::stri_split_boundaries(xml2::xml_text(document), type = "sentence")[[1]]
    sentences <- unique(trimws(sentences))
    keep <- vapply(sentences, function(sentence) {
        any(vapply(terms, function(term) matches_search_term(sentence, term), logical(1)))
    }, logical(1))
    paste(sentences[keep & nzchar(sentences)], collapse = " | ")
}

candidates <- readr::read_tsv(candidate_file, show_col_types = FALSE,
                              col_types = readr::cols(.default = readr::col_character()))
required <- c("datasetKey", "searchQuery", "title", "publisher", "datasetCategory")
if (!all(required %in% names(candidates)) || nrow(readr::problems(candidates)) > 0L ||
    anyDuplicated(candidates$datasetKey) || anyNA(candidates$datasetKey) ||
    any(candidates$datasetCategory != "SurveyAndMonitoring")) {
    stop("Candidate TSV must contain valid, unique SurveyAndMonitoring candidates.")
}
if (nrow(candidates) == 0L) stop("Candidate TSV has no datasets.")
original <- read_review(file.path(script_dir, "all-datasets-for-review.tsv"))
if (anyDuplicated(original$datasetKey)) stop("Existing review dataset keys must be unique.")
existing <- match(candidates$datasetKey, original$datasetKey)

for (i in which(!is.na(existing))) {
    row <- original[existing[[i]], ]
    if (is.null(cache$dataset[[row$datasetKey]])) {
        cache$dataset[[row$datasetKey]] <- list(
            key = row$datasetKey, title = row$datasetTitle, type = row$datasetType,
            publishingOrganizationKey = row$publishingOrgKey, description = row$description
        )
    }
}
for (i in which(nzchar(original$publishingOrgKey) & nzchar(original$publishingOrgTitle))) {
    key <- original$publishingOrgKey[[i]]
    if (is.null(cache$organization[[key]])) {
        cache$organization[[key]] <- list(key = key, title = original$publishingOrgTitle[[i]])
    }
}

cat("Review candidates:", nrow(candidates), "\n")
cat("Existing review overlaps:", sum(!is.na(existing)), "\n")
fetch_missing(candidates$datasetKey, "dataset")
publisher_keys <- vapply(candidates$datasetKey, function(key) {
    text_value(cache$dataset[[key]]$publishingOrganizationKey)
}, character(1))
if (any(!nzchar(publisher_keys))) stop("A dataset is missing its publishing organization key.")
fetch_missing(publisher_keys, "organization")

rows <- lapply(seq_len(nrow(candidates)), function(i) {
    key <- candidates$datasetKey[[i]]
    record <- cache$dataset[[key]]
    title <- text_value(record$title)
    description <- text_value(record[["description"]])
    queries <- if (is.na(candidates$searchQuery[[i]])) character() else {
        unique(trimws(strsplit(candidates$searchQuery[[i]], ",", fixed = TRUE)[[1]]))
    }
    queries <- queries[nzchar(queries)]
    found <- queries[vapply(queries, function(term) {
        any(matches_search_term(c(title, description), term))
    }, logical(1))]
    data.frame(
        "human (1 = fits; 0 = does not fit; 2 = more review needed)" = "",
        "ai-assessment" = "",
        datasetKey = key,
        datasetTitle = title,
        datasetType = text_value(record$type),
        searchTermsFound = paste(found, collapse = "; "),
        searchQuery = text_value(candidates$searchQuery[[i]]),
        publishingOrgKey = publisher_keys[[i]],
        publishingOrgTitle = text_value(cache$organization[[publisher_keys[[i]]]]$title),
        description = description,
        hasSamplingProtocol = if (!is.na(existing[[i]])) original$hasSamplingProtocol[[existing[[i]]]] else "",
        samplingProtocols = if (!is.na(existing[[i]])) original$samplingProtocols[[existing[[i]]]] else "",
        descriptionMatchSentences = matching_excerpt(description, found),
        gbifDatasetLink = paste0("https://www.gbif.org/dataset/", key),
        check.names = FALSE, stringsAsFactors = FALSE
    )
})
review <- do.call(rbind, rows)
for (column in names(review)) {
    review[[column]] <- gsub("[\t\r\n\u2028\u2029]+", " ", enc2utf8(review[[column]]), perl = TRUE)
}
temporary <- tempfile(pattern = "candidate-review-", tmpdir = script_dir, fileext = ".tsv")
write.table(review, temporary, sep = "\t", quote = FALSE, row.names = FALSE,
            na = "", fileEncoding = "UTF-8")
round_trip <- read_review(temporary)
if (!identical(review, round_trip) ||
    !identical(round_trip$datasetKey, candidates$datasetKey)) {
    stop("Review TSV validation failed. Output unchanged; inspect: ", temporary)
}
if (!file.copy(temporary, output_file, overwrite = TRUE)) {
    stop("Could not write review TSV. Validated file is at: ", temporary)
}
unlink(temporary)
cat("Review rows:", nrow(review), "\n")
cat("Rows with matching excerpts:", sum(nzchar(review$descriptionMatchSentences)), "\n")
cat("Rows without matched search terms:", sum(!nzchar(review$searchTermsFound)), "\n")
cat("Sampling protocol status unknown:", sum(!nzchar(review$hasSamplingProtocol)), "\n")
cat("Output:", output_file, "\n")
