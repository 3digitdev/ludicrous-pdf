# Ludicrous PDF

A native PDF reader for macOS and Windows 11. Read two documents side by side, link related passages, and fill out forms with embedded JavaScript.

[Download the latest release](https://github.com/3digitdev/ludicrous-pdf/releases/latest) · [Try Tandem Mode](#tandem-mode) · [Explore the sample form](#interactive-forms)

![Ludicrous PDF on macOS displaying the illustrated Silver Lake trail guide with its contents sidebar](docs/screenshots/reader.png)

## Install

| Platform | Choose from the [latest release](https://github.com/3digitdev/ludicrous-pdf/releases/latest) |
| --- | --- |
| macOS 13 or later, Apple Silicon or Intel | Open the universal DMG and drag **Ludicrous PDF** into **Applications**. |
| Windows 11 x64 preview | Run the Setup EXE to install for your account, or extract the entire Windows ZIP and open **LudicrousPDF.exe**. |

The Mac app is locally signed and may require [first-launch approval](https://support.apple.com/en-us/102445). The Windows preview is unsigned. Both readers check for updates. You choose when to install.

## Tandem Mode

Keep a guide open beside a map, or a character sheet beside a rulebook. Each PDF has its own page and zoom. Search both documents at once, or select a phrase in one and choose **Find in Other PDF**.

![Tandem Mode on macOS showing the Silver Lake guide on the left and the Larch Loop map on the right](docs/screenshots/tandem.png)

Try it with [Silver Lake](samples/Silver%20Lake.pdf) and [The Larch Loop](samples/The%20Larch%20Loop.pdf).

1. Open the guide, start Tandem Mode from the toolbar, and click the empty pane to open the map.
2. Select “east ridge” in the guide and choose **Tandem Link**. Select the destination on the map or link to the whole page.
3. Reopen either PDF to return to the saved pair. On Mac, choose **Left** or **Right** for the current PDF before clicking **Open Tandem**. The pair remembers your choice.

Collapse either pane for more room, or move the PDFs into separate windows from the Tandem menu. **Save Workspace As** creates a small `.tandem` file that references the originals. **Export Tandem** creates a portable `.tandempdf` package with both PDFs, edits, notes, and links.

## Interactive forms

Open the [Wayfarer character sheet](samples/wayfarer-character-sheet.pdf) and click **Load mage**. Change a stat to see the sheet recalculate its bonuses. Use **Save Copy** to keep your edits.

![Wayfarer demo in the Mac reader with editable character details, calculated abilities, and a shield checkbox](docs/screenshots/forms.png)

## Reading and annotating

- Open multiple PDFs in tabs, navigate the contents tree, and bookmark pages. Enable session restore in Settings to reopen your documents.
- Combine continuous scrolling with facing pages. Pinch or use Command-scroll or Ctrl-scroll to zoom around the pointer.
- Drag to select text, double-click a word, or Shift-click to extend the selection. Right-click to highlight, add a note, or search in your browser. **Search in Browser** sends the selected text to Google.
- Use **Save Copy** to keep highlights and notes in the PDF. Selection covers the active page.

Printing and some Acrobat-specific JavaScript APIs are not implemented.

## Build

The Swift/AppKit and Win32/Direct2D readers share a C++ PDFium engine with V8. See the [Windows build and packaging guide](docs/WINDOWS.md) and [Mac development notes](docs/DEVELOPMENT.md).

### macOS

Install Apple's Command Line Tools, then run:

```sh
./dev.sh
open 'dist/Ludic Preview.app'
```

The first build downloads the pinned PDFium and Sparkle dependencies. No Electron or browser runtime is used.

`./dev.sh` builds **Ludic Preview**, an incremental debug app with a construction-fence icon, for this Mac and reuses unchanged frameworks. For optimized performance checks or a universal Apple Silicon/Intel build, use `./scripts/build-macos.sh --release`. Release publishing always builds both architectures.

## Releases

Use matching versions for both platforms. Follow the [Mac signing instructions](docs/DEVELOPMENT.md) and [Windows packaging checks](docs/WINDOWS.md#build-and-publish-windows-packages). Both downloads belong on the same GitHub release.

MIT licensed. PDFium, V8, and Sparkle retain their own licenses, included in the app.
