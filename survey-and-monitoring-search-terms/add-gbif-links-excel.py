import csv
import re
import uuid
import zipfile
from pathlib import Path
from xml.etree import ElementTree as ET


DIRECTORY = Path(__file__).resolve().parent
SOURCE = DIRECTORY / "all-datasets-for-review.xlsx"
OUTPUT = DIRECTORY / "all-datasets-for-review-with-gbif-links.xlsx"
SHEET = "xl/worksheets/sheet1.xml"
RELS = "xl/worksheets/_rels/sheet1.xml.rels"
MAIN = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
OFFICE_REL = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
PACKAGE_REL = "http://schemas.openxmlformats.org/package/2006/relationships"
LINK_TYPE = f"{OFFICE_REL}/hyperlink"
ET.register_namespace("", MAIN)
ET.register_namespace("r", OFFICE_REL)


def valid_key(value):
    try:
        return str(uuid.UUID(value))
    except (ValueError, AttributeError):
        return None


def original_titles(keys):
    found = {}
    for path in (DIRECTORY / "results").glob("[0-9][0-9][0-9]-*-dataset-keys.csv"):
        with path.open(encoding="utf-8-sig", newline="") as stream:
            for record in csv.DictReader(stream):
                if record["datasetKey"] in keys:
                    found.setdefault(record["datasetKey"], set()).add(record["title"])
    return found


def column_name(index):
    result = ""
    while index:
        index, remainder = divmod(index - 1, 26)
        result = chr(65 + remainder) + result
    return result


def main():
    with zipfile.ZipFile(SOURCE) as source:
        strings = ET.fromstring(source.read("xl/sharedStrings.xml"))
        shared = ["".join(node.itertext()) for node in strings]
        sheet = ET.fromstring(source.read(SHEET))
        data = sheet.find(f"{{{MAIN}}}sheetData")
        rows = data.findall(f"{{{MAIN}}}row")

        def values(row):
            output = {}
            for cell in row.findall(f"{{{MAIN}}}c"):
                name = re.match(r"[A-Z]+", cell.attrib["r"]).group()
                value = cell.find(f"{{{MAIN}}}v")
                if value is not None and cell.get("t") == "s":
                    output[name] = shared[int(value.text)]
            return output

        header = values(rows[0])
        lookup = {value: key for key, value in header.items()}
        key_column = lookup["datasetKey"]
        misplaced_column = lookup["ai-assessment"]
        invalid = []
        for row in rows[1:]:
            cells = values(row)
            if not valid_key(cells.get(key_column)):
                invalid.append((row.get("r"), cells.get(misplaced_column), cells.get(key_column)))
        verified = original_titles({key for _, key, _ in invalid if valid_key(key)})
        if any(not valid_key(key) or title not in verified.get(key, set())
               for _, key, title in invalid):
            raise ValueError(f"Unverified dataset keys in rows: {invalid}")

        new_column = column_name(max(
            sum((ord(char) - 64) * 26 ** power for power, char in enumerate(reversed(col)))
            for col in header
        ) + 1)
        if "gbifDatasetLink" in lookup:
            raise ValueError("Workbook already has a gbifDatasetLink column.")

        hyperlinks = ET.Element(f"{{{MAIN}}}hyperlinks")
        relationships = ET.Element(f"{{{PACKAGE_REL}}}Relationships")
        if RELS in source.namelist():
            relationships = ET.fromstring(source.read(RELS))
            existing_ids = {item.get("Id") for item in relationships}
        else:
            existing_ids = set()
        existing_hyperlinks = sheet.find(f"{{{MAIN}}}hyperlinks")
        if existing_hyperlinks is not None:
            hyperlinks = existing_hyperlinks

        for index, row in enumerate(rows):
            row_number = row.attrib["r"]
            ref = f"{new_column}{row_number}"
            if index == 0:
                cell = ET.SubElement(row, f"{{{MAIN}}}c", {"r": ref, "t": "inlineStr"})
                inline = ET.SubElement(cell, f"{{{MAIN}}}is")
                ET.SubElement(inline, f"{{{MAIN}}}t").text = "gbifDatasetLink"
                continue
            cells = values(row)
            key = valid_key(cells.get(key_column)) or valid_key(cells.get(misplaced_column))
            target = f"https://www.gbif.org/dataset/{key}"
            cell = ET.SubElement(row, f"{{{MAIN}}}c", {"r": ref, "t": "inlineStr"})
            inline = ET.SubElement(cell, f"{{{MAIN}}}is")
            ET.SubElement(inline, f"{{{MAIN}}}t").text = target
            rel_id = f"gbifLink{index}"
            if rel_id in existing_ids:
                raise ValueError(f"Duplicate relationship ID: {rel_id}")
            ET.SubElement(hyperlinks, f"{{{MAIN}}}hyperlink", {
                "ref": ref, f"{{{OFFICE_REL}}}id": rel_id,
            })
            ET.SubElement(relationships, f"{{{PACKAGE_REL}}}Relationship", {
                "Id": rel_id, "Type": LINK_TYPE, "Target": target, "TargetMode": "External",
            })

        if existing_hyperlinks is None:
            # Hyperlinks follow autoFilter and precede print and page settings.
            children = list(sheet)
            following = {f"{{{MAIN}}}{name}" for name in (
                "printOptions", "pageMargins", "pageSetup", "headerFooter",
                "drawing", "legacyDrawing", "tableParts", "extLst",
            )}
            position = next((i for i, child in enumerate(children) if child.tag in following), len(children))
            sheet.insert(position, hyperlinks)
        dimension = sheet.find(f"{{{MAIN}}}dimension")
        if dimension is not None:
            dimension.set("ref", f"A1:{new_column}{rows[-1].get('r')}")
        auto_filter = sheet.find(f"{{{MAIN}}}autoFilter")
        if auto_filter is not None:
            auto_filter.set("ref", f"A1:{new_column}{rows[-1].get('r')}")

        with zipfile.ZipFile(OUTPUT, "x") as output:
            for info in source.infolist():
                if info.filename == SHEET:
                    content = ET.tostring(sheet, encoding="utf-8", xml_declaration=True)
                elif info.filename == RELS:
                    content = ET.tostring(relationships, encoding="utf-8", xml_declaration=True)
                else:
                    content = source.read(info.filename)
                output.writestr(info, content)
            if RELS not in source.namelist():
                output.writestr(RELS, ET.tostring(relationships, encoding="utf-8", xml_declaration=True))

    print(f"Workbook: {OUTPUT}")
    print(f"Dataset links: {len(rows) - 1}; verified shifted-row keys: {len(invalid)}")


if __name__ == "__main__":
    main()
