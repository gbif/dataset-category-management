args <- commandArgs(trailingOnly = FALSE)
script_arg <- grep("^--file=", args, value = TRUE)
if (length(script_arg) == 0) stop("Could not determine the script location.")
script_dir <- dirname(normalizePath(sub("^--file=", "", script_arg[[1]]), mustWork = TRUE))
review_file <- file.path(script_dir, "all-datasets-for-review.tsv")
download_dir <- file.path(script_dir, "results", "sampling-protocols")
key <- trimws(readLines(file.path(download_dir, "download-key.txt"), warn = FALSE))
if (length(key) != 1 || !nzchar(key)) stop("Invalid saved download key.")

download <- rgbif::occ_download_get(key, path = download_dir, overwrite = FALSE)
protocols <- rgbif::occ_download_import(download)
if (!all(c("datasetkey", "samplingprotocol") %in% names(protocols))) {
    stop("Download must contain datasetkey and samplingprotocol columns.")
}
review <- read.delim(review_file, quote = "", comment.char = "", na.strings = NULL,
                     stringsAsFactors = FALSE, check.names = FALSE, fileEncoding = "UTF-8")
if (!"datasetKey" %in% names(review) || anyDuplicated(review$datasetKey)) {
    stop("Review file must contain unique datasetKey values.")
}

indexed_keys <- unique(protocols$datasetkey)
protocols <- protocols[!is.na(protocols$samplingprotocol) &
                           nzchar(trimws(protocols$samplingprotocol)) &
                           protocols$datasetkey %in% review$datasetKey, , drop = FALSE]
protocols$samplingprotocol <- trimws(gsub(
    "[\t\r\n\u2028\u2029]+", " ", enc2utf8(protocols$samplingprotocol), perl = TRUE
))
by_dataset <- split(protocols$samplingprotocol, protocols$datasetkey)
collapsed <- vapply(by_dataset, function(values) paste(sort(unique(values)), collapse = "; "),
                    character(1))
matched <- match(review$datasetKey, names(collapsed))
review$hasSamplingProtocol <- !is.na(matched)
review$samplingProtocols <- ""
review$samplingProtocols[!is.na(matched)] <- unname(collapsed[matched[!is.na(matched)]])

temporary_file <- tempfile(pattern = "sampling-protocol-review-", tmpdir = script_dir,
                           fileext = ".tsv")
write.table(review, temporary_file, sep = "\t", quote = FALSE, row.names = FALSE,
            na = "", fileEncoding = "UTF-8")
round_trip <- read.delim(temporary_file, quote = "", comment.char = "", na.strings = NULL,
                         stringsAsFactors = FALSE, check.names = FALSE, fileEncoding = "UTF-8")
if (!identical(review, round_trip)) {
    stop("TSV validation failed. Original review file unchanged. Check: ", temporary_file)
}
if (!file.copy(temporary_file, review_file, overwrite = TRUE)) {
    stop("Could not update review file. Validated output is at: ", temporary_file)
}
unlink(temporary_file)
cat("Review datasets:", nrow(review), "\n")
cat("With sampling protocols:", sum(review$hasSamplingProtocol), "\n")
cat("Without sampling protocols in download:", sum(!review$hasSamplingProtocol), "\n")
cat("Absent from occurrence download:", sum(!review$datasetKey %in% indexed_keys), "\n")
