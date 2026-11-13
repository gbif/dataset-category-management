args <- commandArgs(trailingOnly = FALSE)
script_arg <- grep("^--file=", args, value = TRUE)
if (length(script_arg) == 0) stop("Could not determine the script location.")
script_dir <- dirname(normalizePath(sub("^--file=", "", script_arg[[1]]), mustWork = TRUE))
review_file <- file.path(script_dir, "all-datasets-for-review.tsv")

extract_sentences <- function(description, search_terms) {
    terms <- trimws(strsplit(search_terms, ";", fixed = TRUE)[[1]])
    terms <- unique(terms[nzchar(terms)])
    if (!nzchar(trimws(description)) || length(terms) == 0) return("")
    document <- xml2::read_html(
        paste0("<html><body>", enc2utf8(description), "</body></html>"),
        options = c("RECOVER", "NOERROR", "NOWARNING", "NONET")
    )
    xml2::xml_remove(xml2::xml_find_all(document, "//script | //style"))
    blocks <- xml2::xml_find_all(
        document, "//p | //div | //br | //li | //h1 | //h2 | //h3 | //tr"
    )
    for (node in blocks) xml2::xml_add_sibling(node, "span", "\n", .where = "after")
    text <- xml2::xml_text(document)
    paragraphs <- stringi::stri_split_regex(text, "[\\r\\n\\x{2028}\\x{2029}]+")[[1]]
    sentences <- unlist(lapply(paragraphs, function(paragraph) {
        paragraph <- stringi::stri_trim_both(
            stringi::stri_replace_all_regex(paragraph, "[\\s\\x{00a0}]+", " ")
        )
        stringi::stri_split_boundaries(paragraph, type = "sentence")[[1]]
    }), use.names = FALSE)
    sentences <- unique(stringi::stri_trim_both(sentences))
    sentences <- sentences[!is.na(sentences) & nzchar(sentences)]
    matched <- vapply(sentences, function(sentence) {
        any(stringi::stri_detect_fixed(sentence, terms, case_insensitive = TRUE))
    }, logical(1))
    paste(sentences[matched], collapse = " | ")
}

read_review <- function(path) {
    read.delim(path, quote = "", comment.char = "", na.strings = NULL,
               stringsAsFactors = FALSE, check.names = FALSE, fileEncoding = "UTF-8")
}
review <- read_review(review_file)
if (!all(c("datasetKey", "description", "searchTermsFound") %in% names(review))) {
    stop("Review file must contain datasetKey, description, and searchTermsFound.")
}
if (anyDuplicated(review$datasetKey)) stop("Review dataset keys must be unique.")
original <- review
review$descriptionMatchSentences <- mapply(
    extract_sentences, review$description, review$searchTermsFound, USE.NAMES = FALSE
)
if (any(grepl("[\t\r\n]", review$descriptionMatchSentences))) {
    stop("Extracted sentences contain TSV delimiters.")
}
temporary_file <- tempfile(pattern = "description-matches-", tmpdir = script_dir, fileext = ".tsv")
write.table(review, temporary_file, sep = "\t", quote = FALSE, row.names = FALSE,
            na = "", fileEncoding = "UTF-8")
round_trip <- read_review(temporary_file)
unchanged_columns <- which(names(original) != "descriptionMatchSentences")
if (!identical(round_trip, review) ||
    !identical(round_trip[, unchanged_columns, drop = FALSE],
               original[, unchanged_columns, drop = FALSE])) {
    stop("TSV validation failed; original unchanged. Check: ", temporary_file)
}
if (!file.copy(temporary_file, review_file, overwrite = TRUE)) {
    stop("Could not update review file. Validated output is at: ", temporary_file)
}
unlink(temporary_file)
cat("Datasets:", nrow(review), "\n")
cat("With matching sentences:", sum(nzchar(review$descriptionMatchSentences)), "\n")
cat("Without matching sentences:", sum(!nzchar(review$descriptionMatchSentences)), "\n")
