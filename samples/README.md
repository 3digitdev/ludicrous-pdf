# Interactive PDF samples

`wayfarer-character-sheet.pdf` is an original two-page fantasy character sheet with 50 AcroForm fields. Its document-level JavaScript is embedded in the PDF; no network, external files, or Adobe-only image-import APIs are needed.

## Try it in Ludicrous PDF

```sh
open "dist/Ludicrous PDF.app" --args --open "$PWD/samples/wayfarer-character-sheet.pdf"
```

- **Load warrior / Load mage** fills identity, ability scores, checkboxes, combat inputs, features, spells, and equipment on both pages.
- **Show / hide** toggles Features, Adventure Notes, Spellbook, and Equipment. These are visibility toggles in a fixed PDF layout, not page reflow. Notes starts hidden.
- Edit **Level**, an ability score, base armor, or HP base, then leave the field. Green outputs recalculate. Checkboxes affect armor class and passive perception.
- Invalid levels and scores produce a document alert and are rejected. Correct the editor contents before continuing.
- **Reset sheet** restores the Warrior defaults, including hidden notes.
- Save a copy and reopen it. Input values and section states should persist; opening must not overwrite them with a preset.
- The embedded outline provides nested Character and Travel Log navigation.

| Scenario | AC | HP | Attack | Spell DC | Proficiency |
|---|---:|---:|---:|---:|---:|
| Warrior defaults, level 3 | 17 | 30 | +5 | 10 | +2 |
| Mage defaults, level 3 | 12 | 21 | +5 | 13 | +2 |
| Mage, level 5, INT 18 | 12 | 35 | +7 | 15 | +3 |

The formulas deliberately use simplified d20 mechanics for predictable tests, not a complete implementation of any game rules. HP is `level × max(1, HP base + CON modifier)`, with a minimum total of 1. Spell DC uses Intelligence. No official game text or artwork is included.

## Regenerate and test

```sh
python3 -m venv tmp/sample-venv
tmp/sample-venv/bin/pip install -r samples/requirements.txt
tmp/sample-venv/bin/python samples/generate.py
PYTHON="$PWD/tmp/sample-venv/bin/python" ./scripts/test-samples.sh
```

- `generate.py` builds the layout, fields, appearances, actions, validation, calculation order, and outline.
- `scripts/character-sheet.js` is the readable source for the embedded scripts.
- `character-sheet-layout.json` records widget coordinates for native mouse-event tests.
- `tests/check_interactions.py` loads Ludicrous PDF's C++ core with the pinned PDFium/V8 engine. It exercises actual pointer events, presets, cross-page autofill, calculations, validation alerts, visibility, reset, and save/reopen.

The tests compile a temporary native bridge into `tmp/`, keep edited copies in `tmp/`, and write rendered previews into `output/pdf/`. The checked-in sample stays unchanged. The PDF requests appearance regeneration so canonical scripted values remain visible when visiting a page for the first time. Controls also have initial appearances for readers that do not execute scripts.

The generator uses only bundled fonts. Field text limits accommodate all preset content; long text is explicitly wrapped and uses PDF-style carriage returns for consistent multiline rendering.
