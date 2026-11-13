import csv
import re
from pathlib import Path

import xlsxwriter


def matching_runs(text: str, terms: list[str]) -> list[tuple[str, bool]]:
    spans = sorted(
        (match.start(), match.end())
        for term in terms
        for match in re.finditer(re.escape(term), text, flags=re.IGNORECASE)
    )
    merged: list[tuple[int, int]] = []
    for start, end in spans:
        if merged and start <= merged[-1][1]:
            merged[-1] = (merged[-1][0], max(end, merged[-1][1]))
        else:
            merged.append((start, end))
    runs: list[tuple[str, bool]] = []
    cursor = 0
    for start, end in merged:
        if cursor < start:
            runs.append((text[cursor:start], False))
        runs.append((text[start:end], True))
        cursor = end
    if cursor < len(text):
        runs.append((text[cursor:], False))
    return runs


def main() -> None:
    directory = Path(__file__).resolve().parent
    source = directory / "all-datasets-for-review.tsv"
    output = directory / "all-datasets-for-review.xlsx"
    csv.field_size_limit(50_000_000)
    with source.open(encoding="utf-8-sig", newline="") as stream:
        table = list(csv.reader(stream, delimiter="\t", quoting=csv.QUOTE_NONE))
    headers, *rows = table
    terms_column = headers.index("searchTermsFound")
    excerpt_column = headers.index("descriptionMatchSentences")
    if any(len(row) != len(headers) for row in rows):
        raise ValueError("TSV contains rows with inconsistent column counts.")
    overflow_count = 0
    bold_count = 0
    with xlsxwriter.Workbook(output, {"strings_to_formulas": False,
                                     "strings_to_urls": False}) as workbook:
        sheet = workbook.add_worksheet("Datasets")
        overflow = workbook.add_worksheet("Long text")
        notes = workbook.add_worksheet("Read me")
        normal = workbook.add_format({"text_wrap": True, "valign": "top"})
        bold = workbook.add_format({"bold": True, "text_wrap": True, "valign": "top"})
        heading = workbook.add_format({"bold": True, "bg_color": "#D9EAD3"})
        sheet.write_row(0, 0, headers, heading)
        overflow.write_row(0, 0, ["Dataset sheet row", "Column", "Part", "Text"], heading)
        overflow_row = 1
        for row_number, row in enumerate(rows, 1):
            terms = [term.strip() for term in row[terms_column].split(";") if term.strip()]
            for column, original in enumerate(row):
                text = original
                if len(text) > 32000:
                    first_part_row = overflow_row + 1
                    for part, start in enumerate(range(0, len(text), 30000), 1):
                        overflow.write_row(overflow_row, 0, [
                            row_number + 1, headers[column], part, text[start:start + 30000]
                        ])
                        overflow_row += 1
                    text = text[:31000] + (
                        f"\n[Full text: Long text sheet, starting at row {first_part_row}]"
                    )
                    overflow_count += 1
                if column == excerpt_column and text:
                    runs = matching_runs(text, terms)
                    bold_count += sum(is_bold for _, is_bold in runs)
                    if len(runs) > 1:
                        fragments: list[object] = []
                        for fragment, is_bold in runs:
                            fragments.extend([bold if is_bold else normal, fragment])
                        status = sheet.write_rich_string(row_number, column, *fragments, normal)
                    else:
                        status = sheet.write_string(
                            row_number, column, text,
                            bold if runs and runs[0][1] else normal
                        )
                else:
                    status = sheet.write_string(
                        row_number, column, text, bold if column == terms_column else normal
                    )
                if status != 0:
                    raise ValueError(f"Excel write failed at row {row_number + 1}, column {column + 1}.")
            sheet.set_row(row_number, 75)
        sheet.freeze_panes(1, 0)
        sheet.autofilter(0, 0, len(rows), len(headers) - 1)
        sheet.set_column(0, len(headers) - 1, 22)
        sheet.set_column(excerpt_column, excerpt_column, 100)
        sheet.set_column(terms_column, terms_column, 35)
        overflow.set_column(3, 3, 100)
        notes.write_column(0, 0, [
            "Matching search terms are bold in descriptionMatchSentences.",
            "Matching is literal and case-insensitive, including intentional stems.",
            "All TSV rows, columns and order are retained; existing misaligned rows are not repaired.",
            "Long cells show a preview. Complete original values are split in order on Long text.",
            "The original TSV is unchanged. Check rich-text formatting after importing into Google Sheets.",
        ])
        notes.set_column(0, 0, 115)
    print(f"Workbook: {output}")
    print(f"Datasets: {len(rows)}; bold matching runs: {bold_count}; overflow cells: {overflow_count}")


if __name__ == "__main__":
    main()
