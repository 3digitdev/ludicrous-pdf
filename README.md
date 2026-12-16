# <img src="assets/AppIcon.png" width="48" height="48" align="center" alt=""> Ludicrous PDF

Ludicrous PDF is a native PDF reader for macOS and Windows 11. Open a map beside a trail guide, link a spell on your character sheet to its rules, or fill out a form that uses JavaScript to calculate totals.

[Download Ludicrous PDF](https://github.com/3digitdev/ludicrous-pdf/releases/latest) · [Try Tandem Mode](#tandem-mode) · [Try an interactive form](#interactive-forms)

![The Silver Lake trail guide open on Mac with the table of contents on the left](docs/screenshots/reader.png)

## Install

Download the file for your computer from the [latest release](https://github.com/3digitdev/ludicrous-pdf/releases/latest).

- **macOS 13 or later** (Apple Silicon or Intel). Open the universal DMG and drag **Ludicrous PDF** into **Applications**. The app is signed locally, so you may need to [approve it the first time you open it](https://support.apple.com/en-us/102445).
- **Windows 11 x64** (preview). Run the Setup EXE to install it for your account. For a portable copy, extract the entire Windows ZIP and open **LudicrousPDF.exe**. Both Windows downloads are unsigned.

The app checks for updates on both platforms. You choose when to install them.

Prefer the original rainbow icon? Choose **Settings → App icon → Rainbow**. This changes the running app’s icon and the About window. The app file and installer keep the Print Shop plaid.

## Tandem Mode

Tandem Mode pairs two PDFs. Each keeps its own page and zoom level, so you can follow a route on a map without losing your place in the guide.

![Tandem Mode with the Silver Lake guide on the left and the Larch Loop map on the right](docs/screenshots/tandem.png)

Try linking a passage in [Silver Lake](samples/Silver%20Lake.pdf) to a spot on [The Larch Loop](samples/The%20Larch%20Loop.pdf).

1. Open **Silver Lake** and click **Start Tandem Mode** in the toolbar. Click **Open PDF** in the empty pane and choose **The Larch Loop**.
2. Select “east ridge” in the guide and choose **Tandem Link**. Select the destination on the map or link to the whole page.
3. Open either PDF again. If it belongs to several pairs, choose the companion PDF from the dropdown. On Mac, you can also choose **Left** or **Right** for the file you opened. Click **Open Tandem** to return to the pair or **This PDF Only** to read it on its own.

You can search both PDFs at once or select a phrase in one and choose **Find in Other PDF**. For more room, collapse a pane or move the PDFs into separate windows from the **Tandem** menu. Close one PDF to keep reading the other on its own.

**Save Workspace As** creates a small `.tandem` file that points to the original PDFs. To take the pair to another computer, choose **Export Tandem**. The `.tandempdf` package includes both PDFs, your edits, notes, and links.

## Interactive forms

Open the [Wayfarer character sheet](samples/wayfarer-character-sheet.pdf) and click **Load mage**. Change a stat and watch the bonuses update. Choose **Save Copy** to keep your changes.

![The Wayfarer character sheet with editable stats, calculated bonuses, and a shield checkbox](docs/screenshots/forms.png)

## Reading and annotating

- Open a new tab with **Cmd+T** on Mac or **Ctrl+T** on Windows. Close the current PDF with **Cmd+W** or **Ctrl+W**, or right-click and choose **Close PDF**.
- Jump to a chapter from the table of contents or bookmark a page. Turn on session restore in **Settings** to reopen your PDFs next time.
- Use continuous scrolling with facing pages. Pinch to zoom, or hold **Command** on Mac or **Ctrl** on Windows while scrolling to zoom around the pointer.
- Drag to select text on the current page. Double-click a word or Shift-click to extend a selection. Right-click to highlight text or add a note, then choose **Save Copy** to save your annotations in the PDF.
- **Search in Browser** sends the selected text to Google.

Ludicrous PDF doesn’t support printing or some Acrobat JavaScript features.

## Performance

| PDF | Time to show the first page | Typical time to jump to another page | Most memory used |
| --- | ---: | ---: | ---: |
| Wayfarer character sheet | 97 ms | 19 ms | 130 MB |
| 642-page rulebook | 206 ms | 63 ms | 169 MB |
| 1,926-page test file | 143 ms | 66 ms | 178 MB |

The page jump times are the median of repeated jumps. Results vary by computer and PDF.

## Build

The Mac app uses Swift and AppKit. The Windows app uses Win32 and Direct2D. Both use the same C++ engine with PDFium and V8. Neither requires Electron or a browser.

### macOS

Install Apple’s Command Line Tools, then run these commands from the repository root.

```sh
./dev.sh
open 'dist/Ludic Preview.app'
```

The first build downloads the pinned versions of PDFium and Sparkle. `./dev.sh` builds **Ludic Preview** for your Mac and reuses unchanged frameworks. Look for the construction fence on the debug app’s icon.

Run `./scripts/build-macos.sh --release` for performance tests or a universal build. See the [Mac development notes](docs/DEVELOPMENT.md) for details.

### Windows

Follow the [Windows build and packaging guide](docs/WINDOWS.md).

## Releases

Use the same version number for both apps and publish them together in one GitHub release. The Mac release includes both Apple Silicon and Intel builds. Follow the [Mac signing instructions](docs/DEVELOPMENT.md) and [Windows packaging checks](docs/WINDOWS.md#build-and-publish-windows-packages).

Ludicrous PDF uses the [MIT license](LICENSE). The app includes separate licenses for PDFium, V8, Monocypher and Sparkle.
