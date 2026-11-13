args <- commandArgs(trailingOnly = FALSE)
script_arg <- grep("^--file=", args, value = TRUE)
if (length(script_arg) == 0) {
    stop("Could not determine the script location.")
}

script_dir <- dirname(normalizePath(sub("^--file=", "", script_arg[[1]]), winslash = "/", mustWork = TRUE))
input_file <- file.path(script_dir, "search-terms.csv")
output_dir <- file.path(script_dir, "results")

terms <- read.delim(
    input_file,
    sep = "\t",
    quote = "",
    stringsAsFactors = FALSE,
    check.names = FALSE,
    na.strings = NULL
)

required_columns <- c("term", "term_as_sent_to_gbif_q")
if (!all(required_columns %in% names(terms))) {
    stop("search-terms.csv must contain columns: ", paste(required_columns, collapse = ", "))
}
if (any(is.na(terms$term) | !nzchar(trimws(terms$term)))) {
    stop("Every row in search-terms.csv must have a term.")
}

if (!dir.exists(output_dir) && !dir.create(output_dir, recursive = TRUE)) {
    stop("Could not create results directory: ", output_dir)
}

# Per-term files are numbered by row, so remove files from earlier term lists.
old_term_files <- list.files(output_dir, pattern = "^[0-9]{3}-.*-dataset-keys\\.csv$", full.names = TRUE)
if (length(old_term_files) > 0 && !all(file.remove(old_term_files))) {
    stop("Could not remove old per-term result files from: ", output_dir)
}

export_columns <- c("datasetKey", "title", "type", "publishingOrganizationKey",
                    "publishingOrganizationTitle", "publishingCountry", "occurrenceRecordsCount")
dataset_info <- list()
description_cache_file <- file.path(output_dir, "dataset-description-cache.csv")

clean_text <- function(x) {
    x <- ifelse(is.na(x), "", as.character(x))
    trimws(gsub("[[:space:]]+", " ", x))
}

make_result_filename <- function(index, term) {
    slug <- tolower(gsub("[^a-zA-Z0-9]+", "-", term))
    slug <- substr(gsub("(^-+|-+$)", "", slug), 1, 60)
    if (!nzchar(slug)) {
        slug <- "term"
    }
    sprintf("%03d-%s-dataset-keys.csv", index, slug)
}

term_keys <- vector("list", nrow(terms))
summary_rows <- vector("list", nrow(terms))

for (i in seq_len(nrow(terms))) {
    term <- terms$term[[i]]
    query <- terms$term_as_sent_to_gbif_q[[i]]

    if (is.na(query) || !nzchar(trimws(query))) {
        cat(sprintf("[%d/%d] Skipping '%s': no GBIF query supplied.\n", i, nrow(terms), term))
        summary_rows[[i]] <- data.frame(
            term = term,
            gbifQuery = query,
            status = "skipped: no GBIF query supplied",
            datasetsFound = NA_integer_,
            uniqueToTerm = NA_integer_,
            stringsAsFactors = FALSE
        )
        next
    }

    cat(sprintf("[%d/%d] Exporting datasets for '%s'.\n", i, nrow(terms), term))
    export <- rgbif::dataset_export(q = query)
    if (!is.data.frame(export) || !"datasetKey" %in% names(export)) {
        stop("GBIF export for term '", term, "' did not return a datasetKey column.")
    }

    for (column in setdiff(export_columns, names(export))) {
        export[[column]] <- rep(NA, nrow(export))
    }
    export <- as.data.frame(export)[, export_columns, drop = FALSE]
    export$datasetKey <- as.character(export$datasetKey)
    export <- export[!is.na(export$datasetKey) & nzchar(export$datasetKey), , drop = FALSE]
    export <- export[!duplicated(export$datasetKey), , drop = FALSE]
    export <- export[order(export$datasetKey), , drop = FALSE]
    export$title <- clean_text(export$title)
    export$publishingOrganizationTitle <- clean_text(export$publishingOrganizationTitle)

    keys <- export$datasetKey
    term_keys[[i]] <- keys
    dataset_info[[length(dataset_info) + 1]] <- export

    result_file <- file.path(output_dir, make_result_filename(i, term))
    write.csv(export, result_file, row.names = FALSE, na = "")

    summary_rows[[i]] <- data.frame(
        term = term,
        gbifQuery = query,
        status = "completed",
        datasetsFound = length(keys),
        uniqueToTerm = 0L,
        stringsAsFactors = FALSE
    )
}

all_keys <- unlist(term_keys, use.names = FALSE)
key_counts <- table(all_keys)
exclusive_rows <- list()

for (i in seq_len(nrow(terms))) {
    keys <- term_keys[[i]]
    if (length(keys) == 0 || is.null(summary_rows[[i]]) ||
        summary_rows[[i]]$status[[1]] != "completed") {
        next
    }

    is_exclusive <- unname(key_counts[keys]) == 1
    summary_rows[[i]]$uniqueToTerm <- sum(is_exclusive)
    if (any(is_exclusive)) {
        exclusive_rows[[length(exclusive_rows) + 1]] <- data.frame(
            term = terms$term[[i]],
            gbifQuery = terms$term_as_sent_to_gbif_q[[i]],
            datasetKey = keys[is_exclusive],
            stringsAsFactors = FALSE
        )
    }
}

summary <- do.call(rbind, summary_rows)
write.csv(summary, file.path(output_dir, "search-term-summary.csv"), row.names = FALSE, na = "")

exclusive_datasets <- if (length(exclusive_rows) > 0) {
    do.call(rbind, exclusive_rows)
} else {
    data.frame(term = character(), gbifQuery = character(), datasetKey = character())
}

dataset_info <- if (length(dataset_info) > 0) do.call(rbind, dataset_info) else
    as.data.frame(setNames(replicate(length(export_columns), character(), simplify = FALSE), export_columns))
dataset_info <- dataset_info[!duplicated(dataset_info$datasetKey), , drop = FALSE]
exclusive_datasets <- merge(exclusive_datasets, dataset_info, by = "datasetKey", all.x = TRUE, sort = FALSE)

descriptions <- if (file.exists(description_cache_file)) {
    read.csv(description_cache_file, stringsAsFactors = FALSE, colClasses = "character", na.strings = NULL)
} else {
    data.frame(datasetKey = character(), description = character(), stringsAsFactors = FALSE)
}
missing_keys <- setdiff(unique(exclusive_datasets$datasetKey), descriptions$datasetKey)

if (length(missing_keys) > 0) {
    cat("Fetching descriptions for ", length(missing_keys), " exclusive datasets.\n", sep = "")
    fetched <- character(length(missing_keys))
    fetched_ok <- logical(length(missing_keys))
    for (j in seq_along(missing_keys)) {
        dataset <- tryCatch(rgbif::dataset_get(missing_keys[[j]]), error = function(e) {
            warning("dataset_get failed for ", missing_keys[[j]], ": ", conditionMessage(e), call. = FALSE)
            NULL
        })
        if (!is.null(dataset)) {
            fetched[[j]] <- clean_text(if (is.null(dataset$description)) "" else dataset$description)
            fetched_ok[[j]] <- TRUE
        }
        if (j %% 500 == 0 || j == length(missing_keys)) {
            cat(sprintf("  %d/%d descriptions fetched.\n", j, length(missing_keys)))
            # Save progress so an interrupted run can resume without refetching.
            done <- seq_len(j)[fetched_ok[seq_len(j)]]
            descriptions <- rbind(
                descriptions[!descriptions$datasetKey %in% missing_keys[done], , drop = FALSE],
                data.frame(datasetKey = missing_keys[done], description = fetched[done], stringsAsFactors = FALSE)
            )
            write.csv(descriptions, description_cache_file, row.names = FALSE, na = "")
        }
    }
}

exclusive_datasets <- merge(exclusive_datasets, descriptions, by = "datasetKey", all.x = TRUE, sort = FALSE)
exclusive_datasets <- exclusive_datasets[
    order(exclusive_datasets$term, exclusive_datasets$datasetKey),
    c("term", "gbifQuery", "datasetKey", "title", "description", "type",
      "publishingOrganizationKey", "publishingOrganizationTitle", "publishingCountry",
      "occurrenceRecordsCount"),
    drop = FALSE
]
write.csv(
    exclusive_datasets,
    file.path(output_dir, "exclusive-dataset-keys.csv"),
    row.names = FALSE,
    na = ""
)

cat("Finished. Results written to: ", output_dir, "\n", sep = "")
