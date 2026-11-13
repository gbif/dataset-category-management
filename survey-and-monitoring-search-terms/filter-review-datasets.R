args <- commandArgs(trailingOnly = FALSE)
script_arg <- grep("^--file=", args, value = TRUE)
if (length(script_arg) == 0) stop("Could not determine the script location.")
script_dir <- dirname(normalizePath(sub("^--file=", "", script_arg[[1]]), mustWork = TRUE))
results_dir <- file.path(script_dir, "results")
review_file <- file.path(results_dir, "all-datasets-for-review.tsv")
legacy_review_file <- file.path(results_dir, "all-datasets-for-review.csv")
source_file <- file.path(results_dir, "unfiltered-datasets-for-review.csv")
cache_file <- file.path(results_dir, "review-description-cache.csv")

read_table <- function(path) {
    read.csv(path, stringsAsFactors = FALSE, check.names = FALSE,
             na.strings = NULL, fileEncoding = "UTF-8")
}

if (!file.exists(source_file) && !file.copy(legacy_review_file, source_file)) {
    stop("Could not preserve the unfiltered review file.")
}
datasets <- read_table(source_file)
terms <- read_table(file.path(script_dir, "terms.csv"))$terms
if (anyDuplicated(datasets$datasetKey)) stop("Dataset keys must be unique.")
if (length(terms) == 0 || any(!nzchar(trimws(terms)))) stop("Search terms must not be empty.")
terms <- unique(tolower(trimws(terms)))

cache <- if (file.exists(cache_file)) read_table(cache_file) else
    data.frame(datasetKey = character(), description = character())
existing_cache <- read_table(file.path(results_dir, "dataset-description-cache.csv"))
existing_cache <- existing_cache[nzchar(trimws(existing_cache$description)), , drop = FALSE]
existing_cache <- existing_cache[!existing_cache$datasetKey %in% cache$datasetKey, , drop = FALSE]
cache <- rbind(cache, existing_cache)
cached <- match(datasets$datasetKey, cache$datasetKey)
blank <- !nzchar(trimws(datasets$description))
recoverable <- blank & !is.na(cached)
datasets$description[recoverable] <- cache$description[cached[recoverable]]
missing_keys <- datasets$datasetKey[!nzchar(trimws(datasets$description))]

fetch_description <- function(key) {
    for (attempt in seq_len(3)) {
        result <- tryCatch({
            dataset <- rgbif::dataset_get(key, curlopts = list(timeout = 60))
            if (!identical(dataset$key, key)) stop("GBIF returned an unexpected dataset key.")
            description <- dataset$description
            if (is.null(description)) description <- ""
            if (length(description) != 1 || is.na(description)) {
                stop("GBIF returned an invalid description.")
            }
            list(datasetKey = key, description = description, error = "")
        }, error = function(e) {
            list(datasetKey = key, description = "", error = conditionMessage(e))
        })
        if (!nzchar(result$error)) return(result)
        if (attempt < 3) Sys.sleep(attempt * 2)
    }
    result
}

fetch_missing <- function(keys) {
    if (length(keys) == 0) return(invisible(NULL))
    cluster <- parallel::makeCluster(6)
    on.exit(parallel::stopCluster(cluster))
    failures <- list()
    batches <- split(keys, ceiling(seq_along(keys) / 120))
    completed <- 0L
    for (batch in batches) {
        fetched <- parallel::parLapplyLB(cluster, batch, fetch_description)
        ok <- !vapply(fetched, function(x) nzchar(x$error), logical(1))
        if (any(ok)) {
            rows <- do.call(rbind, lapply(fetched[ok], function(x) {
                data.frame(datasetKey = x$datasetKey, description = x$description)
            }))
            cache <<- rbind(cache[!cache$datasetKey %in% rows$datasetKey, , drop = FALSE], rows)
            write.csv(cache, cache_file, row.names = FALSE, na = "", fileEncoding = "UTF-8")
        }
        if (any(!ok)) {
            failures <- c(failures, fetched[!ok])
            for (failure in fetched[!ok]) {
                warning(failure$datasetKey, ": ", failure$error, call. = FALSE)
            }
        }
        completed <- completed + length(batch)
        cat(sprintf("Descriptions checked: %d/%d\n", completed, length(keys)))
        flush.console()
    }
    if (length(failures) > 0) {
        stop(length(failures), " descriptions could not be fetched. Review file unchanged; rerun to retry.")
    }
}

cat("Missing descriptions to fetch:", length(missing_keys), "\n")
fetch_missing(missing_keys)
if (length(missing_keys) > 0) cache <- read_table(cache_file)
cached <- match(datasets$datasetKey, cache$datasetKey)
blank <- !nzchar(trimws(datasets$description))
recoverable <- blank & !is.na(cached)
datasets$description[recoverable] <- cache$description[cached[recoverable]]

description_text <- function(description) {
    if (!nzchar(trimws(description))) return("")
    document <- xml2::read_html(
        paste0("<html><body>", description, "</body></html>"),
        options = c("RECOVER", "NOERROR", "NOWARNING", "NONET")
    )
    nodes <- xml2::xml_find_all(document, "//script | //style")
    xml2::xml_remove(nodes)
    blocks <- xml2::xml_find_all(document, "//p | //div | //br | //li | //h1 | //h2 | //h3 | //tr")
    for (node in blocks) xml2::xml_add_sibling(node, "span", " ", .where = "after")
    tolower(trimws(gsub("[\\s\\x{00a0}]+", " ", xml2::xml_text(document), perl = TRUE)))
}

text <- vapply(datasets$description, description_text, character(1), USE.NAMES = FALSE)
matches <- rep("", nrow(datasets))
for (term in terms) {
    found <- grepl(term, text, fixed = TRUE)
    matches[found] <- ifelse(nzchar(matches[found]), paste(matches[found], term, sep = "; "), term)
}
keep <- nzchar(matches)
datasets$searchTermsFound <- matches
filtered <- datasets[keep, , drop = FALSE]
for (column in names(filtered)) {
    if (is.character(filtered[[column]])) {
        filtered[[column]] <- gsub("[\t\r\n\u2028\u2029]+", " ",
                                  enc2utf8(filtered[[column]]), perl = TRUE)
    }
}
write.table(filtered, review_file, sep = "\t", quote = FALSE, row.names = FALSE,
            na = "", fileEncoding = "UTF-8")
cat("Original datasets:", nrow(datasets), "\n")
cat("Descriptions still empty:", sum(!nzchar(trimws(datasets$description))), "\n")
cat("Retained with literal description matches:", nrow(filtered), "\n")
cat("Excluded:", sum(!keep), "\n")
