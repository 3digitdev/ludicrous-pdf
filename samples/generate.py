#!/usr/bin/env python3
"""Generate the self-contained, original interactive PDF sample. No network assets."""
from pathlib import Path
import io
import json
import textwrap
from reportlab.pdfgen import canvas
from reportlab.lib.colors import HexColor, Color
from reportlab.pdfbase.pdfmetrics import stringWidth
from pypdf import PdfReader, PdfWriter
from pypdf.generic import (ArrayObject, BooleanObject, DecodedStreamObject, DictionaryObject,
                          FloatObject, NameObject, NumberObject, TextStringObject)

HERE = Path(__file__).resolve().parent
OUTPUT = HERE / 'wayfarer-character-sheet.pdf'
INK = HexColor('#1D343C')
ACCENT = HexColor('#A66032')
MUTED = HexColor('#62736F')
PAPER = HexColor('#FBF8F1')
INPUT = HexColor('#FFFDF7')
RESULT = HexColor('#E7EEE8')
BORDER = HexColor('#D0D8CE')
WHITE = HexColor('#FFFFFF')
W, H = 612, 792
fields = {}
buttons = []
calculations = []
hidden = {}

stream = io.BytesIO()
c = canvas.Canvas(stream, pagesize=(W,H), invariant=1)
c.setTitle('Wayfarer - interactive character sheet')
c.setAuthor('Ludicrous PDF contributors')
c.setSubject('PDF JavaScript fixture: presets, calculations, validation, visibility, editable save/reopen')

def text(x,y,value,size=10,color=INK,font='Helvetica'):
    c.setFillColor(color); c.setFont(font,size); c.drawString(x,y,value)

def base(title,subtitle,page):
    c.setFillColor(PAPER); c.rect(0,0,W,H,fill=1,stroke=0)
    c.setFillColor(INK); c.rect(0,712,W,80,fill=1,stroke=0)
    text(36,749,title,24,WHITE,'Helvetica-Bold')
    text(36,730,subtitle,10,HexColor('#D6E0D9'))
    c.setStrokeColor(BORDER); c.line(36,50,576,50)
    text(36,33,'LUDICROUS PDF SAMPLES  /  Original d20-inspired demo; simplified rules.',8,MUTED)
    text(535,33,f'{page} / 2',9,MUTED)

def field(name,x,y,w,h=23,value='',label=None,readonly=False,multiline=False,fontsize=12):
    if label: text(x,y+h+7,label,8.5,MUTED,'Helvetica-Bold')
    if multiline:
        value='\n'.join(textwrap.fill(line, width=38 if w<300 else 88) for line in str(value).split('\n'))
    flags = ('readOnly ' if readonly else '') + ('multiline' if multiline else '')
    c.acroForm.textfield(name=name,tooltip=label or name,x=x,y=y,width=w,height=h,
        value=str(value),fontName='Helvetica',fontSize=fontsize,textColor=INK,
        maxlen=4096 if multiline else 256,borderStyle='solid',borderWidth=0.6,borderColor=BORDER,
        fillColor=RESULT if readonly else INPUT,fieldFlags=flags.strip(),forceBorder=True)
    fields[name]={'page':c.getPageNumber()-1,'rect':[x,y,x+w,y+h]}

def button(name,label,x,y,w,script):
    buttons.append({'name':name,'label':label,'page':c.getPageNumber()-1,
                    'rect':[x,y,x+w,y+24],'script':script})

def calc(name,x,y,w,label,value,script=None):
    field(name,x,y,w,28,value,label,True,fontsize=17)
    calculations.append((name,script or f'event.value = wfStat("{name}");'))

def checkbox(name,x,y,label,checked=False):
    c.acroForm.checkbox(name=name,tooltip=label,x=x,y=y,size=12,checked=checked,
        buttonStyle='check',borderWidth=0.6,borderColor=BORDER,fillColor=INPUT,textColor=INK,forceBorder=True)
    text(x+18,y+2,label,9,INK)
    fields[name]={'page':c.getPageNumber()-1,'rect':[x,y,x+12,y+12]}

def panel(name,title,x,y,w,h,body,collapsed=False):
    c.setFillColor(WHITE);c.setStrokeColor(BORDER);c.roundRect(x,y,w,h,5,fill=1,stroke=1)
    text(x+12,y+h-23,title,10,INK,'Helvetica-Bold')
    button('Toggle'+name,'Show / hide',x+w-101,y+h-31,89,f'wfToggle("{name}");')
    field(name+'Text',x+12,y+12,w-24,h-56,body,multiline=True,fontsize=10.5)
    field(name+'Placeholder',x+12,y+12,w-24,h-56,'Section hidden.\nUse Show / hide to expand.',readonly=True,multiline=True,fontsize=11)
    field(name+'Collapsed',0,0,1,1,'1' if collapsed else '0',readonly=True,fontsize=1)
    hidden[name+'Collapsed']=True
    hidden[name+'Text']=collapsed
    hidden[name+'Placeholder']=not collapsed

base('WAYFARER','Character sheet  /  interactive PDF playground',1)
field('ScriptStatus',426,741,150,20,'JavaScript waiting',readonly=True,fontsize=9)
button('LoadWarrior','Load warrior',36,680,134,'wfPreset("warrior");')
button('LoadMage','Load mage',180,680,134,'wfPreset("mage");')
button('ResetSheet','Reset sheet',324,680,114,'wfReset();')
text(36,665,'Choose a preset, or edit an ivory field. Green fields calculate automatically.',9,MUTED)
field('CharacterName',36,626,240,value='Arden Vale',label='CHARACTER NAME')
field('ClassName',288,626,174,value='Warrior',label='CLASS')
field('Level',474,626,102,value='3',label='LEVEL  /  1-20')
field('Ancestry',36,580,174,value='Human',label='ANCESTRY')
field('Background',222,580,354,value='Roadwarden',label='BACKGROUND')
text(36,562,'ABILITIES',9,ACCENT,'Helvetica-Bold')
for i,(name,score,mod) in enumerate([('STR',16,'+3'),('DEX',12,'+1'),('CON',14,'+2'),('INT',10,'+0'),('WIS',13,'+1'),('CHA',8,'-1')]):
    x=36+i*92;w=80
    c.setFillColor(WHITE);c.setStrokeColor(BORDER);c.roundRect(x,453,w,96,5,fill=1,stroke=1)
    text(x+10,532,name,10,INK,'Helvetica-Bold')
    field(name,x+10,494,w-20,28,score,fontsize=18)
    field(name+'Mod',x+10,463,w-20,22,mod,readonly=True,fontsize=13)
    calculations.append((name+'Mod',f'event.value = wfStat("{name}Mod");'))
for i,(name,label,value) in enumerate([('ArmorClass','ARMOR CLASS','17'),('HitPointMax','MAX HIT POINTS','30'),('Initiative','INITIATIVE','+1'),('AttackBonus','ATTACK BONUS','+5'),('PassivePerception','PASSIVE SENSE','13'),('SpellDC','SPELL SAVE DC','10')]):
    calc(name,36+i*92,395,80,label,value)
field('ArmorBase',36,342,100,value='14',label='BASE ARMOR')
field('HPBase',150,342,100,value='8',label='HP BASE / LEVEL')
c.acroForm.choice(name='AttackAbility',tooltip='Attack ability',x=264,y=342,width=146,height=23,
    options=['Strength','Dexterity','Intelligence'],value='Strength',fieldFlags='combo',
    fontName='Helvetica',fontSize=11,textColor=INK,borderColor=BORDER,borderWidth=0.6,fillColor=INPUT,forceBorder=True)
fields['AttackAbility']={'page':0,'rect':[264,342,410,365]}
text(264,372,'ATTACK ABILITY',8.5,MUTED,'Helvetica-Bold')
checkbox('Shield',432,354,'Shield (+2 AC)',True)
checkbox('PerceptionTrained',432,332,'Trained perception',True)
field('Proficiency',483,305,93,20,'+2',readonly=True,fontsize=11)
text(409,311,'PROFICIENCY',8,MUTED,'Helvetica-Bold')
calculations.append(('Proficiency','event.value = wfStat("Proficiency");'))
text(36,320,'AC = armor + DEX modifier + shield.',9,MUTED)
text(36,306,'HP = level x (HP base + CON modifier), minimum 1.',9,MUTED)
panel('Features','FEATURES',36,116,264,166,'SECOND WIND\nOnce per rest, recover a little stamina.\n\nSTEADY GUARD\nHold a narrow passage so your allies can escape.')
panel('Notes','ADVENTURE NOTES',312,116,264,166,'Find the missing caravan at Blackpine Bridge.\n\nCompanion: a stubborn mule named Copper.',True)
text(36,87,'TRY IT  Change Level to 5 or STR to 18, then click another field.',9,INK,'Helvetica-Bold')
text(36,71,'Presets fill both pages. Show / hide toggles content; the PDF layout stays fixed.',9,MUTED)
c.showPage()
base('TRAVEL LOG','Spells, equipment, and a place to remember the adventure',2)
field('CharacterSummary',36,673,540,26,'Arden Vale  |  Warrior  |  Level 3',readonly=True,fontsize=12)
calculations.append(('CharacterSummary','event.value = wfStat("CharacterSummary");'))
panel('Spells','SPELLBOOK',36,386,540,260,'NO PREPARED SPELLS\nThis warrior relies on steel, planning, and a very reliable shield.\n\nThe spell DC above is still calculated, so changing INT is easy to test.')
panel('Gear','EQUIPMENT & TREASURE',36,112,540,249,'Longsword\nShield\nTravel-worn scale coat\nRope, lantern, bedroll\n12 gold pieces\n\nQuest item: a sealed letter addressed to the bridge keeper.')
text(36,84,'TRY IT  Load mage on page 1, then return here to see the spellbook autofill.',9,INK,'Helvetica-Bold')
text(36,68,'Edits and expanded / hidden section states should survive Save Copy and reopen.',9,MUTED)
c.showPage();c.save();stream.seek(0)
w=PdfWriter(clone_from=PdfReader(stream))
acro=w.root_object['/AcroForm']
font=w._add_object(DictionaryObject({NameObject('/Type'):NameObject('/Font'),NameObject('/Subtype'):NameObject('/Type1'),NameObject('/BaseFont'):NameObject('/Helvetica-Bold')}))

acro['/DR']['/Font'][NameObject('/WFButton')]=font

def js_action(code):
    return w._add_object(DictionaryObject({NameObject('/S'):NameObject('/JavaScript'),NameObject('/JS'):TextStringObject(code)}))

def num_array(values):return ArrayObject([FloatObject(v) for v in values])

# Explicit appearances make the controls legible even before scripting initializes.
for spec in buttons:
    x0,y0,x1,y1=spec['rect'];bw=x1-x0;bh=y1-y0
    label=spec['label'];tx=(bw-stringWidth(label,'Helvetica-Bold',9.5))/2
    ap=DecodedStreamObject();ap.set_data((f'q 0.91 0.94 0.91 rg 0 0 {bw} {bh} re f '
        f'0.69 0.76 0.71 RG 0.6 w 0.3 0.3 {bw-.6} {bh-.6} re S '
        f'BT /F1 9.5 Tf 0.11 0.20 0.23 rg {tx:.2f} 8 Td ({label}) Tj ET Q').encode())
    ap.update({NameObject('/Type'):NameObject('/XObject'),NameObject('/Subtype'):NameObject('/Form'),NameObject('/BBox'):num_array([0,0,bw,bh]),NameObject('/Resources'):DictionaryObject({NameObject('/Font'):DictionaryObject({NameObject('/F1'):font})})})
    widget=DictionaryObject({NameObject('/Type'):NameObject('/Annot'),NameObject('/Subtype'):NameObject('/Widget'),NameObject('/FT'):NameObject('/Btn'),NameObject('/T'):TextStringObject(spec['name']),NameObject('/TU'):TextStringObject(label),NameObject('/Ff'):NumberObject(1<<16),NameObject('/F'):NumberObject(4),NameObject('/Rect'):num_array(spec['rect']),NameObject('/P'):w.pages[spec['page']].indirect_reference,NameObject('/H'):NameObject('/P'),NameObject('/DA'):TextStringObject('/WFButton 9.5 Tf 0.11 0.20 0.23 rg'),NameObject('/BS'):DictionaryObject({NameObject('/W'):FloatObject(0.6),NameObject('/S'):NameObject('/S')}),NameObject('/MK'):DictionaryObject({NameObject('/CA'):TextStringObject(label),NameObject('/BG'):num_array([.91,.94,.91]),NameObject('/BC'):num_array([.69,.76,.71])}),NameObject('/AP'):DictionaryObject({NameObject('/N'):w._add_object(ap)}),NameObject('/A'):js_action(spec['script'])})
    ref=w._add_object(widget);w.pages[spec['page']]['/Annots'].append(ref);acro['/Fields'].append(ref)
    fields[spec['name']]={'page':spec['page'],'rect':spec['rect']}

refs={}
for page in w.pages:
    for ref in page.get('/Annots',[]):
        obj=ref.get_object();name=obj.get('/T')
        if name:refs[name]=ref
for name,code in calculations:
    refs[name].get_object()[NameObject('/AA')]=DictionaryObject({NameObject('/C'):js_action(code)})
acro[NameObject('/CO')]=ArrayObject([refs[name] for name,_ in calculations])
for name,low,high in [('Level',1,20),('ArmorBase',0,30),('HPBase',1,20)]+[(n,1,30) for n in ['STR','DEX','CON','INT','WIS','CHA']]:
    refs[name].get_object()[NameObject('/AA')]=DictionaryObject({NameObject('/V'):js_action(f'wfValidate("{name}", {low}, {high});')})
for name,is_hidden in hidden.items():
    refs[name].get_object()[NameObject('/F')]=NumberObject(2 if is_hidden else 4)
for ref in refs.values():
    obj=ref.get_object()
    for key in ['/V','/DV']:
        if isinstance(obj.get(key),str) and '\n' in obj[key]:
            obj[NameObject(key)]=TextStringObject(obj[key].replace('\n','\r'))
script=(HERE/'scripts/character-sheet.js').read_text()
w.root_object[NameObject('/Names')]=DictionaryObject({NameObject('/JavaScript'):DictionaryObject({NameObject('/Names'):ArrayObject([TextStringObject('Wayfarer'),js_action(script)])})})
acro[NameObject('/NeedAppearances')]=BooleanObject(True)
root=w.add_outline_item('Character',0)
w.add_outline_item('Abilities & combat',0,parent=root)
w.add_outline_item('Features & notes',0,parent=root)
root=w.add_outline_item('Travel log',1)
w.add_outline_item('Spellbook',1,parent=root)
w.add_outline_item('Equipment & treasure',1,parent=root)
w.write(OUTPUT)
(HERE/'character-sheet-layout.json').write_text(json.dumps(fields,indent=2)+'\n')
print(f'Generated {OUTPUT} ({OUTPUT.stat().st_size:,} bytes; {len(refs)} fields)')
