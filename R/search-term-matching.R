matches_search_term <- function(text, term) {
    if(length(term) != 1L || is.na(term) || !nzchar(trimws(term))) {
        stop("Search term must be a non-empty string.")
    }
    characters <- strsplit(enc2utf8(term), "", fixed = TRUE)[[1]]
    special <- characters %in% c("\\", ".", "^", "$", "|", "?", "*", "+",
                                "(", ")", "[", "]", "{", "}")
    characters[special] <- paste0("\\", characters[special])
    pattern <- paste0("(?<![\\p{L}\\p{N}_])", paste0(characters, collapse = ""),
                      "(?![\\p{L}\\p{N}_])")
    !is.na(text) & grepl(pattern, enc2utf8(text), ignore.case = TRUE, perl = TRUE)
}
