from pathlib import Path
from reportlab.pdfgen import canvas
from pypdf import PdfWriter
from pypdf.actions import JavaScript

root = Path(__file__).resolve().parents[1] / 'tmp'
root.mkdir(exist_ok=True)
def document(name, pages, form=False):
    c = canvas.Canvas(str(root / name), pagesize=(612, 792), invariant=1)
    for index, line in enumerate(pages):
        c.setFont('Helvetica-Bold', 24); c.drawString(52, 735, name.removesuffix('.pdf'))
        c.setFont('Helvetica', 18); c.drawString(52, 675, line)
        c.setFont('Helvetica', 12); c.drawString(52, 640, 'Select a passage to search, annotate, or connect it to the other PDF.')
        if form and index == 0:
            c.drawString(52, 575, 'Editable name')
            c.acroForm.textfield(name='Name', x=52, y=535, width=240, height=26, value='Ada')
        c.setFont('Helvetica', 10); c.drawString(52, 35, f'Page {index + 1}')
        c.showPage()
    c.save()

document('Tandem A.pdf', ['The dragon guards the northern bridge.', 'A quiet mountain monastery.'], True)
document('Tandem B.pdf', ['Northern lands and crossings.', 'A dragon watches the northern bridge at dusk.', 'An unrelated guide to the foothills.'])
document('Tandem B revised.pdf', ['A new preface.', 'Northern lands and crossings.', 'A dragon watches the northern bridge at dusk.', 'An unrelated guide to the foothills.'])
w = PdfWriter(clone_from=root/'Tandem A.pdf')
w.add_open_action(JavaScript('this.timer = app.setTimeOut("this.getField(\'Name\').value = \'Timer Test\';", 30);'))
timed = root/'Tandem A timed.pdf'; w.write(timed); timed.replace(root/'Tandem A.pdf')
print(root)
