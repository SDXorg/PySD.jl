"""Write test/data/local_names.xlsx: two sheets with a named range of the
same name, local to each (as a scenario sheet and its older copy), sheet ids
that are not the sheets' positions, as Excel leaves them after sheets are
added and moved, and names defined both for the whole workbook and for one
sheet (as a sheet copied from another workbook leaves them): the sheet's own
definition is the one Excel uses on that sheet.

Run from the repository root:  python test/data/make_local_names_xlsx.py
"""
import re
import zipfile
from pathlib import Path

from openpyxl import Workbook
from openpyxl.workbook.defined_name import DefinedName

path = Path(__file__).with_name("local_names.xlsx")
wb = Workbook()
readme = wb.active
readme.title = "Readme"
wb.create_sheet("Info")
new = wb.create_sheet("NZP")
old = wb.create_sheet("NZP_old")
new["C42"] = 0.086
old["C42"] = 0.13
new.defined_names["p_growth"] = DefinedName("p_growth", attr_text="NZP!$C$42")
old.defined_names["p_growth"] = DefinedName("p_growth", attr_text="NZP_old!$C$42")
# "share" and "years": the workbook's in Info, NZP's own on NZP (a year less)
info = wb["Info"]
info["B2"] = 1.0
new["B2"] = 2.0
for i, y in enumerate(range(2015, 2022)):
    info.cell(row=5, column=1 + i, value=y)
for i, y in enumerate(range(2016, 2022)):
    new.cell(row=5, column=1 + i, value=y)
wb.defined_names["share"] = DefinedName("share", attr_text="Info!$B$2")
wb.defined_names["years"] = DefinedName("years", attr_text="Info!$A$5:$G$5")
new.defined_names["share"] = DefinedName("share", attr_text="NZP!$B$2")
new.defined_names["years"] = DefinedName("years", attr_text="NZP!$A$5:$F$5")
wb.save(path)

# NZP is the 3rd sheet with id 5, NZP_old has id 3 (as in a real scenario file)
with zipfile.ZipFile(path) as z:
    files = {n: z.read(n) for n in z.namelist()}
xml = files["xl/workbook.xml"].decode()
for name, sid in (("NZP", 5), ("NZP_old", 3)):
    xml = re.sub(rf'(<sheet [^>]*name="{name}"[^>]*sheetId=")\d+', rf"\g<1>{sid}", xml)
files["xl/workbook.xml"] = xml.encode()
with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as z:
    for n, data in files.items():
        z.writestr(n, data)
