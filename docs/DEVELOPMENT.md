# Development

A native macOS PDF viewer built with Swift/AppKit and a portable C++ PDFium core. No Electron, WebKit, or PDFKit renderer is used. PDFium includes V8 for document and form JavaScript.

## Performance requirements

Responsiveness, low memory use, and low CPU use are core requirements. Features must keep work and storage bounded as page count and tab count increase. Inactive tabs should release rendering resources, obsolete tasks should be cancelled, and idle documents should avoid unnecessary background work. Resource reclamation must preserve form edits.

Evaluate changes against measured latency, memory, CPU, and cleanup behavior with large documents and multiple tabs. The current tab profiler measures switch latency, main-thread stalls, sampled peak RSS, and sampled CPU time over the run (mean percent uses one core as 100%); it does not yet establish idle CPU, sustained CPU, steady memory, or memory recovery after closing tabs. Those need separate measurement. The observed 259 ms main-thread pause in the three-tab stress run remains a performance issue to investigate, not an accepted budget.

## Build and run

Requires macOS 13 or later, the Apple Command Line Tools (Swift 5.9+), and network access for the first PDFium and Sparkle downloads.

```sh
./scripts/build-macos.sh
open 'dist/Ludicrous PDF.app'
```

Open PDFs with File → Open, drop one or more PDFs onto the app window to open each in a new tab, or launch with a path:

```sh
'dist/Ludicrous PDF.app/Contents/MacOS/LudicrousPDF' --open /absolute/path/document.pdf
```

The default build produces a universal Apple Silicon/Intel app. Use `LUDICROUS_ARCHS=arm64 ./scripts/build-macos.sh` for a faster Apple Silicon-only build.

The build script packages the engine and all its license notices inside the app. It signs the development bundle locally; distribution signing and notarization are not configured.

## MVP features

- Native AppKit window, menus, file dialogs, and outline tree.
- Retina PDFium rendering, compact page navigation, and native document tabs.
- Floating zoom controls and fit picker; zoom, fit, and rotation commands in View.
- Search drawer on the right with a Match Case checkbox, result list with two-line context previews and highlighted matches, next/previous matches, and page highlights. Open it with the toolbar magnifying glass or Command-F. The 160 ms slide respects Reduce Motion and overlays the page without triggering a PDF rerender. Context extraction reuses each search text page and is capped at 180 PDF characters per result; the list reuses visible rows.
- Nested document outlines and persistent local bookmarks.
- File → Open Recent remembers the last 10 PDFs, with duplicates moved to the top and a Clear Menu action.
- PDFium form hit-testing, typing, checkboxes, focus, clipboard operations, and form undo/redo.
- Save an editable copy with committed form values.
- V8 document actions and form calculations; document alerts and timers.
- Password-protected PDFs and internal/external links.
- One shared engine thread with separate document state per tab. Inactive tabs release their page and bitmap; each render is capped at 24 million pixels.

## Structure

- `core/`: platform-independent C++ implementation and public C ABI. All engine calls belong to one dedicated thread.
- `macos/Sources/LudicrousPDF/`: AppKit frontend, preferences, Sparkle updater, engine thread adapter, and native smoke checks.
- `scripts/`: pinned engine download, app packaging, and test fixture generation.
- `benchmark/` and `output/pdf/`: earlier renderer benchmarks, separate from the application.

## Validation

Run `PYTHON=/path/to/python ./scripts/test-search.sh` (with ReportLab installed) to check exact-case search, result limits, rotated highlights, rotated form hit-testing, and independent document state.

Run `./scripts/test-macos-models.sh` to check recent-file ordering, the ten-file limit, path deduplication, preference storage, and clearing history.

The native executable includes a headless integration check that opens both supplied PDFs, traverses the large outline, renders the first/middle/last pages of the 642-page and 1,926-page documents, edits and saves a form, reopens it, and verifies document JavaScript and a form calculation.

```sh
python3 -m venv tmp/test-venv
tmp/test-venv/bin/pip install pypdf==7.4.0
tmp/test-venv/bin/python scripts/make-test-fixture.py /path/to/character-sheet.pdf
'dist/Ludicrous PDF.app/Contents/MacOS/LudicrousPDF' --self-test /path/to/rulebook.pdf /path/to/character-sheet.pdf /path/to/1926-page.pdf tmp/scripted-sheet.pdf
```

For native UI/performance checks, `scripts/profile-tabs.py` takes two or more PDF paths and samples the app's RSS while cycling tabs and searching. It requires `psutil`; use `--search-tab 1` to search the second document. Results and screenshots go to `output/macos/`.

The fixture adds an open-action script and one calculated field to a copy of the supplied sheet; originals are never changed. Exact fixture assertions use these candidate documents, not arbitrary PDFs.

## Current limits

This is a development MVP. It uses a single-page viewport, not continuous scrolling. Copy/select operations currently target form text; general PDF text selection, printing, and full field accessibility are not implemented. Text search does not provide OCR for scanned pages and returns up to 5,000 matches per query. IME composition support is preliminary.

V8 support does not guarantee Acrobat API compatibility. In particular, image-import button actions such as `buttonImportIcon()` are not implemented by this application. JavaScript prompts, network submission, and XFA are not enabled. The engine currently runs in-process on its own thread; a sandboxed helper process and script execution limits are follow-up work before treating this as an untrusted-document viewer.

Bookmarks are stored locally by document path, not written into the PDF. The development app is not configured for the Mac App Store sandbox. The universal app compiles for Intel, but runtime validation on Intel hardware is still needed.

## License

Application code is MIT licensed. PDFium, V8, and their dependencies retain their own licenses, included in the app and engine download. The engine binary comes from the community-maintained [pdfium-binaries](https://github.com/bblanchon/pdfium-binaries) project, pinned to PDFium `chromium/8206` with archive integrity verification.

## Interactive sample

Open `samples/wayfarer-character-sheet.pdf` to try Warrior/Mage autofill, show/hide section buttons, stat calculations, numeric validation, and saved section states. The original sample, generator, readable JavaScript, and native regression checks live in [`samples/`](samples/README.md).

## Settings and updates

Use Command-comma for System/Light/Dark appearance, interface fonts (11–20 pt), initial page fitting, initial sidebar visibility, link confirmation, and background update checks. Preferences save immediately; font changes update visible UI without PDFium rendering. Appearance follows system changes when set to System. Restore Defaults preserves bookmarks and recent files. Old `dev.brick.pdf` preferences are migrated into `dev.3digit.ludicrouspdf`; the legacy bookmark/history keys and C bridge names intentionally remain for compatibility.

Sparkle 2.10.1 checks on launch and hourly when enabled. It manages sleep/wake scheduling and overlapping checks. Downloads and installation require user action; dirty PDFs block relaunch. Snapshot/self-test launches disable the updater. System profiling is disabled. Both feed and archives require Ed25519 verification before extraction.

## Releases

`./release.sh` verifies and builds local artifacts without publishing. `./publish.sh 0.1.1` publishes a committed checkout: it builds a universal DMG and ZIP, signs and verifies updates, uploads GitHub assets, then commits the feed so the feed never points at an unavailable download. Update RELEASE-NOTES.md before publishing. Do not overwrite existing tags or edit a signed appcast. If publication fails after tagging, inspect the tag and draft release before resuming manually; do not create a second build under the same version.

The dedicated Sparkle private key is stored in the login Keychain under `ludicrous-pdf-updates`, not in the repo or app. The public key is in macos/Info.plist. To release from a different Mac, transfer the existing Sparkle key securely using Sparkle's documented Keychain export/import commands. Generating a different key will fail the local release preflight and cannot update existing installations. The local build downloads Sparkle tools under tmp/swift-build/artifacts/sparkle/Sparkle/bin.

Releases are currently ad-hoc signed. Developer ID signing and Apple notarization are required to remove first-launch approval. No Apple signing identity was available during setup. Windows/Linux UI and packaging remain future platform work; the C++ PDFium core is shared, but current downloads are macOS only.
