from pathlib import Path
from reportlab.pdfgen import canvas

path = Path(__file__).resolve().parents[1]/'tmp/layout-forms.pdf'
c = canvas.Canvas(str(path), pagesize=(612, 792), invariant=1)
c.setFont('Helvetica', 18); c.drawString(52, 675, 'A dragon guards the bridge.')
c.acroForm.textfield(name='Name', x=52, y=535, width=240, height=26, value='Ada')
c.showPage(); c.setPageSize((792, 612))
c.setFont('Helvetica', 18); c.drawString(52, 500, 'A facing page with an editable field.')
c.acroForm.textfield(name='Other', x=52, y=300, width=240, height=26, value='Original')
c.showPage(); c.setPageSize((612, 792))
c.setFont('Helvetica', 18); c.drawString(52, 675, 'The final dragon waits here.')
c.showPage(); c.save()
print(path)
