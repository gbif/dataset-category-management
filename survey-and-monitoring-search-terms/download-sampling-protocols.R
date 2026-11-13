args <- commandArgs(trailingOnly = FALSE)
script_arg <- grep("^--file=", args, value = TRUE)
if (length(script_arg) == 0) stop("Could not determine the script location.")
script_dir <- dirname(normalizePath(sub("^--file=", "", script_arg[[1]]), mustWork = TRUE))
output_dir <- file.path(script_dir, "results", "sampling-protocols")
if (!dir.exists(output_dir) && !dir.create(output_dir, recursive = TRUE)) {
    stop("Could not create download directory: ", output_dir)
}
key_file <- file.path(output_dir, "download-key.txt")
query <- paste(readLines(file.path(script_dir, "sampling-protocols.sql"), warn = FALSE),
               collapse = "\n")

submit <- TRUE
if (file.exists(key_file)) {
    key <- trimws(readLines(key_file, warn = FALSE))
    if (length(key) != 1 || !nzchar(key)) stop("Invalid saved download key.")
    previous <- rgbif::occ_download_meta(key)
    if (is.null(previous$request$sql)) stop("Saved download does not contain a SQL request.")
    submit <- !identical(trimws(previous$request$sql), trimws(query))
    if (submit) cat("SQL changed; submitting a new request. Previous download:", key, "\n")
}
if (submit) {
    request <- rgbif::occ_download_sql(q = query)
    key <- as.character(request)
    if (length(key) != 1 || !nzchar(key)) stop("GBIF did not return a download key.")
    writeLines(key, key_file)
}

metadata <- rgbif::occ_download_meta(key)
cat("Download key:", key, "\n")
cat("Status:", metadata$status, "\n")
cat("GBIF page: https://www.gbif.org/occurrence/download/", key, "\n", sep = "")
if (identical(metadata$status, "SUCCEEDED")) {
    rgbif::occ_download_get(key, path = output_dir, overwrite = FALSE)
    cat("Download saved in:", output_dir, "\n")
} else if (metadata$status %in% c("FAILED", "KILLED", "CANCELLED")) {
    stop("GBIF download ended with status: ", metadata$status)
} else {
    cat("GBIF is processing the request. Rerun this script later to retrieve it.\n")
}
