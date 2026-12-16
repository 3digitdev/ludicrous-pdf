"""Generate public, reproducible fixtures and bound the native test process."""
from pathlib import Path
import json
import subprocess
import sys
from tempfile import TemporaryDirectory

from pypdf import PdfReader, PdfWriter
from reportlab.pdfgen import canvas

root = Path(__file__).resolve().parents[1]
sample = root / "samples/wayfarer-character-sheet.pdf"


def fixture(folder, count):
    path = folder / f"Pages {count} \u96ea.pdf"
    c = canvas.Canvas(str(path), pagesize=(600, 800), invariant=1)
    for number in range(1, count + 1):
        c.setFillColorRGB((number % 13) / 13, 0.25, 0.75)
        c.rect(50, 250, 500, 300, fill=1, stroke=0)
        c.setFont("Helvetica-Bold", 42)
        c.drawString(50, 610, f"Page {number}")
        c.showPage()
    c.save()
    return path


with TemporaryDirectory(dir=root / "tmp", prefix="Viewer \u00e9 ") as temp:
    folder = Path(temp)
    if sys.argv[2:] and sys.argv[2] == "--profile":
        files = sys.argv[3:] or [sample, fixture(folder, 642), fixture(folder, 1926)]
        for file in files:
            subprocess.run([sys.argv[1], file], check=True, timeout=90)
    elif sys.argv[2:] == ["--tabs"]:
        subprocess.run([sys.argv[1], fixture(folder, 12), sample, "--tabs"],
                       check=True, timeout=25)
    elif sys.argv[2:] == ["--session"]:
        source = fixture(folder, 12)
        (folder / "session-test-only").touch()
        prefs = folder / "preferences.txt"
        # Before the new setting existed. Disable automatic update checks.
        prefs.write_text('1 13 0 0 1 0 "System"\n')
        (folder / "left.pdf").write_bytes(source.read_bytes())
        (folder / "right.pdf").write_bytes(sample.read_bytes())
        for stage in range(4):
            if stage == 2:
                (folder / "right.pdf").rename(folder / "moved.pdf")
            subprocess.run([sys.argv[1], source, folder, f"--session{stage}"],
                           check=True, timeout=10)
            records = prefs.read_text(encoding="utf-8").splitlines()
            assert sum(row.startswith("D ") for row in records) == (3 if stage < 2 else 0)
    else:
        invalid = folder / "invalid.pdf"
        invalid.write_bytes(b"This is not a PDF.")
        locked = folder / "locked.pdf"
        writer = PdfWriter()
        writer.add_blank_page(width=600, height=800)
        writer.encrypt("locked")
        writer.write(locked)
        args = [sys.argv[1], sample, fixture(folder, 12), invalid, locked]
        features = sys.argv[2:] == ["--features"]
        subprocess.run(args + ([folder] if features else []), check=True, timeout=30)
        if features:
            fields = PdfReader(folder / "character.pdf").get_fields()
            assert fields["CharacterName"]["/V"] == "Z"
            page = PdfReader(folder / "annotated.pdf").pages[0]
            assert any(a.get_object().get("/Contents") == "Windows test note"
                       for a in page["/Annots"])
            package = folder / "pair.tandempdf"
            ref = json.loads((folder / "pair.tandem").read_bytes())
            portable = json.loads((package / "manifest.tandem").read_bytes())
            assert ref["marks"] == portable["marks"] and len(ref["marks"]) == 1
            for doc, count in zip(portable["documents"], [12, 2], strict=True):
                assert doc["path"] == f"Documents/{doc['id']}.pdf"
                assert len(PdfReader(package / doc["path"]).pages) == count
