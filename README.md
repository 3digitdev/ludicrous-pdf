# Ludicrous PDF

A fast, open-source PDF viewer for macOS and Windows 11. The native Swift/AppKit and Win32/Direct2D readers share a PDFium engine with embedded JavaScript and fillable forms.

## Install

[Download the latest Mac release](https://github.com/3digitdev/ludicrous-pdf/releases/latest), open the DMG, and drag **Ludicrous PDF** into **Applications**.

Requires macOS 13 or later. Apple Silicon and Intel are included. This early release is locally signed, not Apple-notarized; macOS may require [first-launch approval](https://support.apple.com/en-us/102445).

For the [Windows 11 x64 preview](docs/WINDOWS.md), choose the Setup EXE or Windows ZIP from the [same release](https://github.com/3digitdev/ludicrous-pdf/releases/latest). Setup installs for the current user. For the portable version, extract the whole ZIP and open LudicrousPDF.exe. Windows builds are unsigned.

## Features

- Forms, JavaScript calculations, and saving edited copies.
- Document tabs, drag-and-drop opening, and recent files.
- Contents tree and local bookmarks with rename support.
- Search with context previews and Match Case.
- Tandem PDFs: saved pairs, side-by-side reading, collapsible panes, and separate windows.
- Text selection, highlights, notes, and links between passages in paired PDFs.
- Zoom, page fitting, and rotation.
- Independent Single/Continuous and Facing Pages controls, plus ⌘/Ctrl-scroll and trackpad pinch zoom.
- Light/dark appearance and interface font settings (**⌘,**).
- Update checks at launch and hourly. Installation is your choice.

Try the [interactive character sheet](samples/wayfarer-character-sheet.pdf) for autofill, calculations, and collapsible sections.

Page flow and Facing Pages are separate controls in **View** and the floating zoom panel. Continuous scrolling renders nearby pages only. Hold **⌘** or **Ctrl** while scrolling to zoom, or pinch on a Mac trackpad; zoom stays anchored to the pointer.

Some Acrobat-specific JavaScript APIs and printing are not implemented.

## Text and highlights

Drag to select text, double-click a word, or Shift-click to extend the selection. Use **Annotate → Highlight Selection** (**⇧⌘H**) or right-click **Highlight**. Highlights use pastel orange and save into the PDF with **Save Copy**. Click or right-click a highlight to edit its note or remove it.

Edit and right-click menus include Copy, Cut, Paste, Delete, Select All, Deselect, Undo/Redo, Copy Page Text, and Search Selection. Cut/Paste/Delete edit form text; Copy and highlighting also work on printed page text. Regular textboxes use the standard Mac editing commands. The app checks the focused field and document permissions before enabling actions.

**Search in Browser** in Edit or the right-click menu searches selected words or form text with Google in your default browser.

New highlights, their note edits, and deletion can be undone during the current session. Selection covers the active page; multi-page selection is still a follow-up.

## Tandem PDFs

Click **Start Tandem Mode** to maximize the window and split it into two panes. Click anywhere in either empty pane to choose a PDF. If a PDF is already open, it stays on the left. The pair saves once both PDFs are open. You can also open a saved Tandem file directly. The pair opens side by side in a maximized window. Use the button beside either pane’s title to collapse it or restore both panes. **⌘J** changes focus. The Tandem menu also offers separate windows.

Select text and click **Tandem Link**. In the outlined pane, click **Link to This Page** or select text and click **Link to Selected Text**. Press Escape to cancel. Click linked text to jump or delete the link. Command-click the text to jump immediately. **⌥⌘[** returns to the previous passage.

Drag the floating link button to move it. Click it to list the current page’s links and hover over a row to highlight its text. Right-click a selection to search either PDF or both.

Pairs and their links save locally. Opening either PDF offers to open its partner. Choose **Left** or **Right** for the PDF you opened, then click **Open Tandem**. The pair remembers your choice. **Open PDFs Independently** separates them. **Save Workspace As…** saves a `.tandem` relationship file referencing the PDFs. **Export Tandem…** creates a portable `.tandempdf` package containing both PDFs, current form edits, notes, and links. The PDFs remain usable on their own. Use **Save Copy** to save PDF highlights and notes outside the package; cross-document links live in the Tandem workspace.

Performance and resource limits, test commands, and current gaps are documented in the [development notes](docs/DEVELOPMENT.md#tandem-validation).

## Build

Install Apple's Command Line Tools, then run:

```sh
./dev.sh
open 'dist/Ludic Preview.app'
```

The first build downloads the pinned PDFium and Sparkle dependencies. No Electron or browser runtime is used.

`./dev.sh` builds **Ludic Preview**, an incremental debug app with a construction-fence icon, for this Mac and reuses unchanged frameworks. For optimized performance checks or a universal Apple Silicon/Intel build, use `./scripts/build-macos.sh --release`. Release publishing always builds both architectures.

## Publish a release

After committing changes and editing `RELEASE-NOTES.md`:

```sh
./publish.sh 0.1.1
```

This verifies the app, builds a universal DMG and update ZIP, signs the update with your Keychain key, and publishes the release and update feed. See [development notes](docs/DEVELOPMENT.md) for setup, tests, and current limits.

MIT licensed. PDFium, V8, and Sparkle retain their own licenses, included in the app.
