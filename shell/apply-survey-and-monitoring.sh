#!/usr/bin/env bash

set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
input="$repo_root/survey-and-monitoring-search-terms/sam-candidates - Datasets.tsv"
apply=false
limit=""
category="SurveyAndMonitoring"
comment="https://github.com/gbif/dataset-category-management/issues/9324"
api="https://api.gbif.org/v1/dataset"
completed_log="$repo_root/shell/survey-and-monitoring-completed.txt"
deleted_log="$repo_root/shell/survey-and-monitoring-deleted.txt"

usage() {
  echo "Usage: $0 [--input <review.tsv>] [--limit <positive integer>] [--apply]"
  echo "Without --apply, preview human-approved dataset keys without API requests."
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --input)
      if [ "$#" -lt 2 ]; then
        usage >&2
        exit 1
      fi
      input="$2"
      shift 2
      ;;
    --limit)
      if [ "$#" -lt 2 ] || ! [[ "$2" =~ ^[1-9][0-9]{0,8}$ ]]; then
        echo "Error: --limit requires a positive integer of at most 9 digits." >&2
        exit 1
      fi
      limit="$2"
      shift 2
      ;;
    --apply)
      apply=true
      shift
      ;;
    --help|-h)
      usage
      exit 0
      ;;
    *)
      echo "Error: Unknown argument '$1'." >&2
      usage >&2
      exit 1
      ;;
  esac
done

for cmd in awk curl jq mktemp grep; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "Error: Required command '$cmd' not found." >&2
    exit 1
  fi
done

work_dir="$(mktemp -d)"
trap 'rm -f "$work_dir/keys.txt" "$work_dir/response.json"; rmdir "$work_dir"' EXIT
trap 'echo "Error: Processing failed; stopping without continuing to other datasets." >&2' ERR

# Quotes are literal in this export. Verified links stay aligned when columns shift.
awk -F '\t' '
  NR == 1 {
    sub(/^\357\273\277/, "", $1)
    sub(/\r$/, "", $NF)
    if ($1 !~ /^human \(/ || $NF != "gbifDatasetLink") {
      print "Error: Expected human column first and gbifDatasetLink last." > "/dev/stderr"
      exit 1
    }
    next
  }
  {
    human = $1
    link = $NF
    gsub(/^[[:space:]]+|[[:space:]]+$/, "", human)
    gsub(/^[[:space:]]+|[[:space:]]+$/, "", link)
    if (human !~ /^([012])?$/) {
      print "Error: Invalid human assessment at line " NR "." > "/dev/stderr"
      exit 1
    }
    if (link !~ /^https:\/\/www\.gbif\.org\/dataset\//) {
      print "Error: Invalid GBIF dataset link at line " NR "." > "/dev/stderr"
      exit 1
    }
    sub(/^https:\/\/www\.gbif\.org\/dataset\//, "", link)
    if (link !~ /^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$/) {
      print "Error: Invalid GBIF dataset link at line " NR "." > "/dev/stderr"
      exit 1
    }
    key = tolower(link)
    if (human == "1" && !seen[key]++) print key
  }
  END {
    if (NR == 0) {
      print "Error: Input TSV is empty." > "/dev/stderr"
      exit 1
    }
  }
' "$input" > "$work_dir/keys.txt"

count="$(awk 'END { print NR }' "$work_dir/keys.txt")"
echo "Selected $count datasets with human assessment 1."
if [ "$apply" = false ]; then
  echo "Preview only; no API requests. Pass --apply to update GBIF."
  if [ -n "$limit" ]; then
    awk -v limit="$limit" 'NR <= limit' "$work_dir/keys.txt"
  else
    cat "$work_dir/keys.txt"
  fi
  exit 0
fi

if [ -z "${GBIF_USER:-}" ] || [ -z "${GBIF_PWD:-}" ]; then
  echo "Error: GBIF_USER and GBIF_PWD environment variables must be set." >&2
  exit 1
fi

declare -A completed=()
if [ -e "$completed_log" ]; then
  while true; do
    if ! IFS= read -r completed_key; then
      if [ -n "$completed_key" ]; then
        echo "Error: Completion log '$completed_log' has an unterminated final line. Check it before resuming." >&2
        exit 1
      fi
      break
    fi
    completed_key="${completed_key%$'\r'}"
    if ! [[ "$completed_key" =~ ^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ]]; then
      echo "Error: Invalid dataset key in completion log '$completed_log'." >&2
      exit 1
    fi
    completed["${completed_key,,}"]=1
  done < "$completed_log"
fi
exec 3>> "$completed_log"
echo "Completion log: $completed_log"

request() {
  local method="$1" path="$2" expected="$3" status
  local args=(-sS --connect-timeout 30 --max-time 120
    -o "$work_dir/response.json" -w "%{http_code}"
    -u "$GBIF_USER:$GBIF_PWD" -H "Content-Type: application/json"
    -H "Accept: application/json" -X "$method")
  if [ "$#" -eq 4 ]; then
    status="$(printf '%s' "$4" | curl "${args[@]}" --data-binary @- "$api/$path")"
  else
    status="$(curl "${args[@]}" "$api/$path")"
  fi
  if [[ " $expected " != *" $status "* ]]; then
    echo "Error: $method $path returned HTTP $status (expected $expected)." >&2
    exit 1
  fi
}

processed=0
skipped=0
deleted=0
while IFS= read -r key; do
  if [ "${completed[$key]:-}" = 1 ]; then
    skipped=$((skipped + 1))
    continue
  fi
  if [ -n "$limit" ] && [ "$processed" -ge "$limit" ]; then
    break
  fi
  echo "Processing $((processed + skipped + deleted + 1))/$count: $key"
  request GET "$key" "200"
  jq -e --arg key "$key" '
    type == "object" and .key == $key and
    (.category == null or
      (.category | type == "array" and all(.[]; type == "string")))
  ' "$work_dir/response.json" >/dev/null
  dataset_json="$(cat "$work_dir/response.json")"
  if printf '%s' "$dataset_json" | jq -e '.deleted != null' >/dev/null; then
    if [ -e "$deleted_log" ]; then
      grep_status=0
      grep -Fxq "$key" "$deleted_log" || grep_status=$?
      if [ "$grep_status" -gt 1 ]; then
        echo "Error: Could not read deleted dataset log '$deleted_log'." >&2
        exit 1
      fi
    else
      grep_status=1
    fi
    if [ "$grep_status" -eq 1 ]; then
      printf '%s\n' "$key" >> "$deleted_log"
    fi
    echo "Dataset is deleted in GBIF; skipped without category or comment updates."
    deleted=$((deleted + 1))
    continue
  fi

  if printf '%s' "$dataset_json" | jq -e --arg cat "$category" \
    '(.category // []) | index($cat) != null' >/dev/null; then
    echo "Category already present."
  else
    dataset_json="$(printf '%s' "$dataset_json" | jq --arg cat "$category" \
      '.category = ((.category // []) + [$cat])')"
    request PUT "$key" "204" "$dataset_json"
    echo "Category added."
  fi

  request GET "$key/comment" "200"
  jq -e 'type == "array" and all(.[]; type == "object")' \
    "$work_dir/response.json" >/dev/null
  if jq -e --arg comment "$comment" 'any(.[]; .content == $comment)' \
    "$work_dir/response.json" >/dev/null; then
    echo "Issue comment already present."
  else
    comment_json="$(jq -n --arg c "$comment" '{content: $c}')"
    request POST "$key/comment" "201 204" "$comment_json"
    echo "Issue comment added."
  fi
  printf '%s\n' "$key" >&3
  completed["$key"]=1
  processed=$((processed + 1))
done < "$work_dir/keys.txt"

echo "Completed $processed datasets; skipped $skipped previously completed datasets and $deleted deleted datasets."
