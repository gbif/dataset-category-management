# Survey and Monitoring Search Terms

Run the export from the repository root with:

```sh
Rscript survey-and-monitoring-search-terms/review-search-terms.R
```

The script reads `search-terms.csv` as a tab-delimited file and passes each
non-empty `term_as_sent_to_gbif_q` value to `rgbif::dataset_export(q = ...)`.
Quoted phrases are passed through as written. Rows without a query are skipped
and reported in the summary.

Results are written to `results/`:

- One CSV for each queried term, with the dataset key, title, type, publisher
  key/title/country and occurrence count from `dataset_export`.
- `search-term-summary.csv`, with the number of datasets found and the number
  found only by that term.
- `exclusive-dataset-keys.csv`, listing those term-exclusive datasets with the
  same metadata plus the dataset description from `rgbif::dataset_get`.
- `dataset-description-cache.csv`, so later runs only call `dataset_get` for
  datasets that have not been fetched before. Delete it to refresh descriptions.

Per-term files from earlier runs are removed at the start of each run.

The script requires the `rgbif` R package and a working GBIF connection.

## Add GBIF links to the review workbook

Run `python survey-and-monitoring-search-terms/add-gbif-links-excel.py` to
create `all-datasets-for-review-with-gbif-links.xlsx` from the existing
`all-datasets-for-review.xlsx`. It preserves the original workbook and adds a
clickable GBIF dataset link for each row. The script will not overwrite an
existing output workbook.

Some source rows have shifted columns. For those rows, the script verifies the
dataset key and title against the original per-term exports before adding the
link; it does not repair the shifted columns.

## Filter the consolidated review file

After creating `results/all-datasets-for-review.csv`, run:

```sh
Rscript survey-and-monitoring-search-terms/filter-review-datasets.R
```

This preserves the original review candidates in
`results/unfiltered-datasets-for-review.csv`, fills missing descriptions using
`rgbif::dataset_get`, and writes `results/all-datasets-for-review.tsv` using the
cleaned list in `terms.csv`. The earlier review CSV is left unchanged.
Repeated runs use the preserved candidates and cached descriptions, retrying
descriptions that are still empty.
Checklist/metadata review files are not changed.

Matching is case-insensitive literal substring matching against description text
only, with HTML markup removed, entities decoded, and whitespace collapsed.
Multiword terms must occur as complete phrases; there is no token expansion or
stemming. Deliberate stems such as `mycolog` still match as substrings.
`searchTermsFound` is replaced with the terms actually found in the description.
Datasets without a description or without any matching term are excluded.

Description requests use six workers and save progress in
`results/review-description-cache.csv`. Failed requests are retried and reported;
if any remain unsuccessful, the main review file is left unchanged.
This script also requires the `xml2` R package.

The review TSV is UTF-8 with a header and one physical line per dataset.
Embedded tabs and line breaks are replaced with spaces; quotes remain literal.
In R, read it with `read.delim(..., quote = "", na.strings = NULL,
fileEncoding = "UTF-8")`.

To add readable description excerpts to the review TSV in this directory:

```sh
Rscript survey-and-monitoring-search-terms/extract-description-matches.R
```

`descriptionMatchSentences` contains sentences matching any of that row's
`searchTermsFound` values, separated by ` | `. Matching is case-insensitive,
literal substring matching, including intentional stems. HTML markup and
script/style content are removed and entities decoded before sentence splitting.
Paragraphs are treated separately and duplicate matching sentences are removed.
Only descriptions are searched, not titles or protocols. Other columns and row
order are preserved. Requires the existing `xml2` and `stringi` R packages.

## Download occurrence sampling protocols

Run from the repository root:

```sh
Rscript survey-and-monitoring-search-terms/download-sampling-protocols.R
```

The script submits `sampling-protocols.sql` using `rgbif::occ_download_sql`.
Configure GBIF credentials using `GBIF_USER`, `GBIF_PWD`, and `GBIF_EMAIL`
environment variables; do not put credentials in the script.

The SQL covers all GBIF occurrences, not just the review candidates, and groups
by `datasetkey`, `samplingprotocol`, `eventremarks`, `fieldnotes`, and
`samplingeffort` (singular in GBIF SQL), returning distinct combinations and
their `occurrencecount`. Null and empty values are retained. There is no
occurrence-status filter, so absence records are included too.

The request key is saved under `results/sampling-protocols/download-key.txt`.
Rerun the script to check status and retrieve the ZIP once it succeeds, without
submitting another request for the same SQL. If the SQL file changes, the script
submits a new request and updates the saved key; previously downloaded ZIPs are
preserved. The review TSV is not modified. Free-text notes may make this download
substantially larger than a protocol-only aggregation.

For later enrichment, `hasSamplingProtocol` should be true when any row for a
dataset has a non-null, non-whitespace protocol. Datasets without indexed
occurrences will not appear in this download; absence from the download does
not demonstrate whether an event-only source contains a protocol.

To enrich `all-datasets-for-review.tsv` in this directory, run:

```sh
Rscript survey-and-monitoring-search-terms/merge-sampling-protocols.R
```

This retrieves the saved download with `rgbif::occ_download_get` and reads it
with `rgbif::occ_download_import`. Existing review rows, order and other columns
are preserved. The script adds or refreshes `hasSamplingProtocol` and
`samplingProtocols`, ignoring occurrence counts. Non-empty protocol values are
deduplicated and sorted per dataset, then joined with `; `. Embedded tabs and
line breaks are replaced with spaces to keep one TSV line per dataset.
`FALSE` means no non-empty protocol was found in this download, including
datasets absent from the occurrence download; it is not a claim about event-only
source data. The TSV is round-trip validated before replacing the review file.

## Apply human-approved SurveyAndMonitoring categories

The Bash script `shell/apply-survey-and-monitoring.sh` reads
`sam-candidates - Datasets.tsv` and selects only rows with `1` in the first
human-assessment column. It uses the verified final `gbifDatasetLink` column
because other columns can be shifted. Quotes in this TSV are literal, not CSV
quoting. Duplicate approved keys are processed only once.

From the repository root:

```sh
bash shell/apply-survey-and-monitoring.sh
bash shell/apply-survey-and-monitoring.sh --apply --limit 1
bash shell/apply-survey-and-monitoring.sh --apply
```

The default is a preview with no API requests. `--apply` requires `curl`, `jq`,
`awk`, `mktemp`, and the `GBIF_USER` and `GBIF_PWD` environment variables.
Use `--input <path>` to select another TSV with the same first and last columns.
Use `--limit <positive integer>` to cap the number of unlogged datasets processed
in an apply run (for example, `--limit 1` for a single-dataset test). Without a
limit, all remaining approved datasets are processed. In preview mode the limit
caps the printed approved keys; preview does not consult the completion log.

The script uses the GBIF API over HTTPS to append `SurveyAndMonitoring`,
preserving other categories and dataset metadata, and adds a dataset comment
pointing to [issue #9324](https://github.com/gbif/dataset-category-management/issues/9324).
Already-present categories and identical comments are not duplicated.
Unlike `update-category.sh`, it still adds a missing comment when the category
already exists. It validates the entire input before making requests and stops
on the first API failure. Earlier successful updates are not rolled back;
rerunning can finish a missing comment without duplicating the category.

Apply runs keep a completion log at `shell/survey-and-monitoring-completed.txt`,
with one dataset key per line. A key is appended only after both its category
and issue comment are confirmed. Subsequent apply runs skip logged keys without
making API requests for them. If interrupted before logging a dataset, the next
run checks its existing category and comments to finish any remaining work.
Deleted GBIF datasets are skipped without category or comment writes. Their keys
are recorded separately in `shell/survey-and-monitoring-deleted.txt`, not in the
completion log. On subsequent runs their deletion status is checked again, so
restored datasets can still be processed. Deleted datasets do not count toward
the apply limit. The script also requires `grep` for deduplicating this log.
Preview runs do not create or modify either updater log.
Keep this log when resuming, and run only one instance at a time.
The script rejects malformed or unterminated log entries before any API calls;
inspect such an entry before correcting it. To recheck a completed dataset
whose GBIF metadata was subsequently changed, remove its key from this log.

It does not create or close GitHub issues or modify `issue_log.txt` or
`checked_log.txt`. The completion log is separate from those candidate-exclusion
logs and applies specifically to this category and issue #9324.

## Prepare a separate review file for new candidates

```sh
Rscript survey-and-monitoring-search-terms/prepare-candidate-review.R
```

This writes `survey-and-monitoring-candidates-for-review.tsv` containing exactly
the datasets in `../candidate-tsv/SurveyAndMonitoring.tsv`, in candidate order.
The existing review TSV and candidate TSV are not modified, and no issues or
dataset updates are created. Requires the existing `rgbif`, `readr`, `xml2`, and
`stringi` packages.

The new file includes blank human and AI assessment columns, dataset key/title/
type, publisher key/name, description, whole-term-matched `searchTermsFound`,
matching description excerpts, and a GBIF link. `searchQuery` preserves all
original queries separately; not all of them necessarily match the metadata.
Metadata is reused from the original review where possible, otherwise fetched
using six workers and cached in `results/candidate-review-metadata.rds`.
Failed requests stop generation without replacing the output; rerunning resumes
from cached successes.

Sampling protocol fields are reused only for datasets in the original review.
For other datasets they remain blank, meaning **not checked**, not `FALSE`.
No new occurrence download is submitted. Human and AI assessments are always
blank so this is an independent review batch. The TSV is UTF-8, with literal
quotes and one physical line per dataset, and is round-trip validated.

## Analyze search-term quality

Run the local analysis of `sam-candidates - Datasets.tsv`:

```sh
Rscript survey-and-monitoring-search-terms/analyze-search-terms.R
```

This requires R and the existing `yaml` package, and does not call any API or
modify the source TSV or category config.
It writes four UTF-8 CSV files in `results/`:

- `search-term-quality.csv`: one row per observed term, ranked by the number of
  false-positive datasets (descending), then false-positive rate (descending).
  Includes total datasets, true positives (`human = 1`), false positives
  (`human = 0`), needs review (`human = 2`), unreviewed (blank), and the number
  with a definitive human decision, plus `net_false_positives`
  (`false_positives - true_positives`) and `more_harm_than_good`.
- `search-term-false-positives.csv`: each false-positive dataset/term pair with
  its GBIF link, to inspect the datasets behind a poor-performing term.
- `search-terms-more-harm-than-good.csv`: terms with more false positives than
  true positives, ranked by excess false positives (descending), then
  false-positive rate (descending).
- `search-term-exclusive-datasets.csv`: all terms in the current
  `category-configs/SurveyAndMonitoring.yaml`, ranked by exclusive dataset count
  (ascending), then total matched datasets (ascending). Includes zero-match
  terms, shared dataset counts, and the human assessments of exclusive datasets.

An exclusive dataset matches exactly one of the currently configured terms in
`searchTermsFound`. Removed terms (`mycolog`, `lichenolog`, and `count`) do not
compete for exclusivity. Duplicate dataset/term pairs count once. A term with
matches but zero exclusive datasets adds no distinct datasets beyond the other
configured terms in this reviewed set. The positive/negative breakdown shows
whether its exclusive contribution is useful. This is a one-term-at-a-time
measure: removing several overlapping terms together can still lose datasets.
It uses recorded description matches, not the original per-query GBIF exports.
The other quality reports continue to include all observed terms.

The harm comparison gives each true positive and false positive equal weight.
A positive `net_false_positives` means more harm than good; zero is a tie, and a
negative value means more true positives than false positives. Needs-review and
blank assessments contribute to neither side. This avoids labeling a high-volume
term as harmful solely because it produces many false positives while producing
even more true positives. It is not a recommendation to remove a term without
checking overlap with other terms and the cost of missing useful datasets.

False-positive rate is `false_positives / (false_positives + true_positives)`;
precision is the complementary proportion of true positives. Both are fractions
from 0 to 1, left blank when there are no definitive human decisions. Needs-review
and blank assessments are excluded from these denominators. Use the reviewed
dataset count alongside rates to avoid overinterpreting rarely matched terms.

Terms are split on semicolons, trimmed and lowercased. Each dataset is counted
once per term, including when terms or dataset rows repeat; conflicting human
assessments for a repeated key stop the analysis. Empty term lists are reported
and excluded. Dataset keys come from the final verified GBIF links to avoid
shifted metadata columns, and quotes are read literally.

A dataset matching several terms contributes to each of those terms. This
measures association with false positives in the reviewed candidate set, not
which term originally retrieved a dataset, nor which term caused a bad match.
Counts across terms therefore must not be summed as distinct datasets.

Focused checks:

```sh
Rscript survey-and-monitoring-search-terms/analyze-search-terms.test.R
```

## AI assessment of SurveyAndMonitoring membership

Requires Node.js 22+ and `OPENAI_API_KEY` in the environment. No npm dependencies
are needed. The reviewer sends each complete TSV row to OpenAI, including any
protocol/notes columns present. It does not browse, alter GBIF, or change the
input TSV. Do not include private metadata unless approved for sending to OpenAI.

Start with ten new assessments (the default), or preview without API calls:

```sh
node survey-and-monitoring-search-terms/assess-datasets.mjs --dry-run
node survey-and-monitoring-search-terms/assess-datasets.mjs --limit 10
node survey-and-monitoring-search-terms/assess-datasets.mjs --random --limit 50
node survey-and-monitoring-search-terms/assess-datasets.mjs --without-sampling-protocol --limit 500
```

Default model: `gpt-5-mini`. Override with `--model` using a model supporting
strict JSON schema and low reasoning effort. `--input` and `--output` accept
alternative paths. Results default to `results/ai-assessments.tsv`.
Every run assesses at most `--limit` **new** datasets; increase the limit
explicitly for a larger run. Requests are sequential by default and billed to your API
account. Actual input/output token usage is saved, including billed reasoning
tokens in the output total; no fixed monetary budget is enforced.
`--random` samples without replacement from dataset keys never assessed in the
checkpoint, even if their metadata or model has changed. Results are still
exported in source-file order.
`--without-sampling-protocol` selects only empty or whitespace-only
`samplingProtocols` values and excludes all previously assessed dataset keys,
even if their metadata/model changed. It can be combined with `--random`.
Use `--with-sampling-protocol` instead to select non-empty protocol values,
also excluding all previously assessed keys. The two protocol filters cannot
be combined.

Results contain the dataset key, assessment (`fits`, `does_not_fit`, or
`insufficient_evidence`), concise evidence-based reasoning, fit score (0-100),
Yes/No decision, individual criterion assessments, verbatim evidence quotations,
model, timestamp and token usage. Scores measure evidence strength, not calibrated
probabilities. Yes requires support for systematic biological collection in a
specific area/time using a documented protocol. A named method can qualify
without a formal citation. Repeated visits, target organisms and occurrence
records are not mandatory.

Insufficient evidence produces No **and** `needsHumanReview=true`: this means
membership is not established, not that the source dataset definitively fails.
Review uncertain cases and manually label a representative pilot before using
the results for category assignments. Keyword matches and dataset type alone
are not grounds for Yes.

An append-only `.tsv.jsonl` checkpoint is saved after every valid response.
Rerunning skips identical dataset/model/prompt/schema combinations, restores
the TSV from that checkpoint, and continues. Metadata or model/prompt changes
trigger reassessment. Keep the checkpoint to retain progress. Do not run
multiple processes against the same output concurrently. API or validation
errors stop the run explicitly; prior successful records remain saved.
Use `--concurrency 5` for up to five simultaneous assessments within one process.
The default remains one. Checkpoint appends and TSV writes are synchronous and
serialized; output stays in source order. On failure, no new requests are
scheduled, and already-running assessments finish and save before the run exits.
Transient HTTP errors and invalid model assessments are retried up to twice.
Successful assessments include token usage from any validation correction calls.
Correction responses are constrained to verified verbatim source excerpts.
Transient Windows output-file locks are retried before stopping; the checkpoint
retains successful assessments if exporting is interrupted.
Inputs exceeding 100,000 characters are rejected rather than silently truncated.
Use `--skip-oversized` to explicitly skip these datasets and fill the requested
limit from other eligible candidates. Their keys, titles and character counts
are written to `<output>.oversized.json` for separate review; no assessment is
fabricated for skipped datasets.

Run the local tests without making API calls:

```sh
node --test survey-and-monitoring-search-terms/assess-datasets.test.mjs
```
