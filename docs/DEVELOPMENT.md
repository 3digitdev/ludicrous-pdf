# Development

A native macOS PDF viewer built with Swift/AppKit and a portable C++ PDFium core. No Electron, WebKit, or PDFKit renderer is used. PDFium includes V8 for document and form JavaScript.

## Performance requirements

Responsiveness, low memory use, and low CPU use are core requirements. Features must keep work and storage bounded as page count and tab count increase. Inactive tabs should release rendering resources, obsolete tasks should be cancelled, and idle documents should avoid unnecessary background work. Resource reclamation must preserve form edits.

Evaluate changes against measured latency, memory, CPU, and cleanup behavior with large documents and multiple tabs. The current tab profiler measures switch latency, main-thread stalls, sampled peak RSS, and sampled CPU time over the run (mean percent uses one core as 100%); it does not yet establish idle CPU, sustained CPU, steady memory, or memory recovery after closing tabs. Those need separate measurement. The observed 259 ms main-thread pause in the three-tab stress run remains a performance issue to investigate, not an accepted budget.

## Build and run

Requires macOS 13 or later, the Apple Command Line Tools (Swift 5.9+), and network access for the first PDFium and Sparkle downloads.

```sh
./dev.sh
open 'dist/Ludic Preview.app'
```

Open PDFs with File → Open, drop one or more PDFs onto the app window to open each in a new tab, or launch with a path:

```sh
'dist/Ludic Preview.app/Contents/MacOS/LudicrousPDF' --open /absolute/path/document.pdf
```

Use `./dev.sh` for local iterations. It builds the current Mac's architecture in Swift's incremental debug configuration. The local app is `dist/Ludic Preview.app`, with a construction-fence icon and a separate bundle identifier; development builds disable update checks. Release builds remain `dist/Ludicrous PDF.app`. Unchanged frameworks, icons, and licenses are reused, and an unchanged app skips copying/signing entirely. The preview and release bundles can coexist.

`./scripts/build-macos.sh --release` (also the default without flags) retains optimized whole-module compilation and builds both Apple Silicon and Intel. `release.sh` explicitly forces both architectures even if `LUDICROUS_ARCHS` is set in the environment. You can use `LUDICROUS_ARCHS=arm64 ./scripts/build-macos.sh --release` for an optimized local profiling build; publishing still uses the universal path. Profilers refuse debug apps because debug runtime timings are not comparable to release.

The first debug build creates a separate cache and took 37.5 seconds here. Subsequent no-change builds measured 0.9 seconds. Comment-only edit probes took 2.1–2.8 seconds; real ReaderWindow method-body and initializer edits took 4.2 and 5.7 seconds. The previous release workflow took 4.1 seconds unchanged and 19.9 seconds for a one-file edit. Public API/header changes can rebuild more dependents; these are local observations rather than timing guarantees. The validated SwiftPM build alias avoids a second SwiftPM invocation, with the supported `--show-bin-path` query retained as a fallback. Development packaging fingerprints its sources and atomically replaces executable files so a running app's binary is not overwritten in place. Only the distribution path performs full fresh packaging on every build. Restart the app to load a rebuilt executable.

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

This is a development MVP. Single/Continuous page flow and Facing Pages are independent controls. Text selection covers the active page and follows PDF text order; multi-page selection, printing, and full field accessibility are not implemented. Text search does not provide OCR for scanned pages and returns up to 5,000 matches per PDF per query. IME composition support is preliminary.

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

## Tandem validation

Tandem pairs use two independent PDFium documents on the shared engine thread. Split and separate-window layouts allow 12 million pixels per document, 24 million total (96 MB of raw retained bitmap data at the cap). Collapsing a pane releases the hidden page and bitmap while keeping form values, reading state, and workspace metadata. Obsolete renders, searches, and anchor lookups are cancelled. Pointer moves and pending frame delivery are coalesced; search progress is limited to ten UI updates per second. Saving PDFs streams to disk rather than building a complete in-memory output copy.

These limits bound viewer-owned work; PDFium's parsed PDF objects, fonts, JavaScript heaps, and AppKit backing stores are additional memory. There is no process-wide memory ceiling or script execution deadline yet. Document timers schedule their next registered deadline rather than polling; inactive documents and exports pause timer execution. Intel runtime, sustained interactive use, Retina/high-zoom stress, and hostile document execution still need separate validation.

The fit calculation reserves legacy scrollbar space and ignores scrollbar-only clip-size changes. This prevents a fit-width/render feedback loop found during stress testing. Page suspension does not rerun page-open JavaScript; real page navigation still runs page actions. Closing a document requests release of unused malloc arenas. RSS can retain reusable or file-backed pages after close, so the profiler also records the process's physical footprint before and after releasing the pair.

Run the automated core/model/sample checks with `PDF_TEST_PYTHON=/path/to/python ./verify.sh`. The Python environment needs ReportLab and pypdf. Tests cover rotated text selection, native PDF highlights and annotation persistence, streamed saves, form state across suspension, bounded workspace decoding, moved files, portable import, atomic replacement, and preservation of newer local workspaces.

For native integration and resource measurements, install `psutil` in your profiling environment, generate the original test fixtures, then run:

```sh
python tests/generate_tandem_fixtures.py
python scripts/profile-tandem.py 'tmp/Tandem A.pdf' 'tmp/Tandem B.pdf' --full --label tandem-native
python scripts/profile-tandem.py /path/to/642-page.pdf /path/to/1926-page.pdf --extra /path/to/interactive-form.pdf --label tandem-stress
```

The full run selects actual text through native mouse events, creates and follows a bidirectional link, returns to the source, relocates a passage after an inserted page, edits a form, exports annotations and form values, changes which pane is collapsed nine times, searches the hidden partner, checks a scheduled JavaScript timer, and checks separate windows and split layout. The stress run searches both PDFs, switches layouts, samples eight seconds idle, releases both paired engines, then samples another eight seconds. UI heartbeat instrumentation is disabled during idle/release measurement; settled CPU excludes the first two seconds of each phase. Logs, JSON metrics, sampled RSS/CPU, and screenshots are written to `output/macos/`.

Local pairs are stored under `~/Library/Application Support/Ludicrous PDF/Tandems/`. macOS file bookmarks recover moved PDFs; missing files can be located manually. Links retain page, text range, quote, context, and geometry. Lookup tries the original location, then scans incrementally; ambiguous or missing passages require user attention rather than silently picking an unrelated match. A `.tandem` file references external PDFs; a `.tandempdf` package contains `manifest.tandem` and two ordinary PDFs. Text notes/highlights are PDF annotations when saved; page-only notes and cross-document relationships require the companion workspace.

### Observed Tandem performance

On the development Apple Silicon Mac, the universal build paired the 642-page rulebook with its 1,926-page concatenated stress copy, with the three-page interactive sheet open in another tab. Searching both paired PDFs returned 848 matches. `output/macos/tandem-stress-verified.json` records nine switches at 27–114 ms, a maximum instrumented main-thread stall of 106 ms, peak sampled RSS of 739 MiB, settled idle CPU of 2.03% of one core, and settled CPU of 0.20% after releasing the pair. Physical footprint fell from 957 to 275 MiB; RSS remained about 669 MiB after release. The visible bitmap payload was 2.9 MiB at this test window size.

These are observations, not performance budgets. PDFium caches and retained RSS remain significant. This paired, dual-search run is not directly comparable to earlier single-search tab benchmarks. The 106 ms main-thread pause and roughly 2% idle CPU still warrant profiling; this does not establish acceptable behavior on slower machines. The original fixture integration run used 201 MiB peak RSS and 2–10 ms subsequent switches after a 57 ms layout change, with a 177 ms maximum startup/UI stall. Intel execution and high-resolution/zoom memory remain unmeasured.

After the full fixture run, independently verify exported PDF values with `python tests/tandem_export.py output/macos/tandem-native.tandempdf`. To exercise Finder-style package import through the native application, pass `--open /absolute/path/export.tandempdf --tandem-reopen-smoke --tandem-library /absolute/path/test-library --snapshot /absolute/path/reopened.png`. The test checks restored links, notes, both PDFs, and scoped search, then saves scratch copies and exits. These diagnostic flags do not run during ordinary use.

## Page layouts and gesture zoom

Page flow (**Single / Continuous**) and **Facing Pages** are independent controls in View and in the floating zoom panel. They apply per PDF, including each side of a Tandem. Saved Tandem positions include both controls and a page-relative scroll offset; older workspaces still open in Single mode.

Continuous geometry uses estimated dimensions for unseen pages. Actual dimensions are read on the engine thread as pages enter the viewport; mixed-size pages adjust without parsing the whole document. A single canvas draws the nearby pages. At most 12 page images are retained per PDF, sharing the existing pixel budget: 24 million pixels for an independent reader, 12 million per Tandem reader. Nearby-page previews do not navigate, commit the active form, or execute page-open/close actions. Obsolete preview plans and queued page-size requests are replaced. Inactive tabs, minimized windows, and closed documents release their page images.

Cmd/Ctrl-scroll and trackpad magnification scale the cached images immediately and keep the pointer's document position stable. Raster requests wait for a short gesture pause rather than rendering every input event. The sharp replacement shares the same bitmap budget; form input remains available during a raster refresh. Physical trackpad behavior and Intel runtime still require hardware QA; the native integration test invokes the actual scroll/magnify handlers with synthetic events.

Run `python scripts/profile-layouts.py /path/to/document.pdf --label page-layouts` with psutil installed. This checks all combinations of the two controls, first/middle/last navigation, wheel/pinch routing, a 30-event pinch burst, 500% zoom, rotation, and middle-page position restoration after releasing images. It then measures eight seconds idle and eight seconds after engine release. Outputs go to `output/macos/`. To check a form on the facing page, generate `python tests/generate_layout_fixtures.py`, then launch with `--open /absolute/path/tmp/layout-forms.pdf --page-layout-smoke --layout-form-smoke --snapshot /absolute/path/output/macos/layouts-forms.png`. A scratch saved PDF verifies the edit without changing the fixture.

The final 1,926-page layout run (`layouts-stress-validated.json`), including navigation to the facing page at 500%, kept six images at the restored fit-width position, totaling 5.8 MiB of bitmap data. The 500% check retained 95.2 MB of image data under the 96 MB cap. Peak sampled RSS was 468 MiB, layout changes took approximately 21–85 ms (readiness is sampled every 20 ms), and the maximum instrumented main-thread stall was 90 ms. Settled idle CPU was 0.18% of one core; after engine release it was 0.14%. Physical footprint fell from 660 to 85 MiB and RSS from 425 to 212 MiB. These remain observations, not acceptable budgets; AppKit/OS activity and PDFium caches are outside the retained-image cap.

Related runs with the same high-zoom/layout checks recorded 417 MiB peak sampled RSS for the 642-page rulebook and 370 MiB for the supplied interactive form. Settled idle CPU was 1.15% and 0.62%, respectively. RSS recovery varied: the rulebook retained about 376 MiB RSS after engine release, although physical footprint fell from 612 to 304 MiB. Remaining process-wide memory use still needs work.

The matched three-document Single-mode workload (`layouts-baseline.json` versus `layouts-single-final.json`) went from 732 to 742 MiB peak sampled RSS, with switching approximately 27–115 ms in both runs and CPU time 5.69 versus 5.76 seconds. Enabling continuous facing pages in both Tandem readers (`layouts-tandem-stress.json`) recorded 772 MiB peak RSS, 44–98 ms switches, 6.51 seconds CPU time, and 1.93% settled idle CPU. These are individual runs, not statistical regression bounds. Use `--page-layouts` with `profile-tandem.py` to repeat that paired scenario; the full fixture run also verifies forms, links, and saved annotations with both readers in continuous facing mode.

## Editing checks

Use `PYTHON=/path/to/python bash scripts/test-editing.sh` for focused clipboard-state and annotation tests. They check form replacement/deletion, native undo/redo, read-only and password fields, off-page highlights, note edits/removal, and rendering a saved highlight after reopening. Run the native app with `--open /absolute/path/tmp/editing.pdf --editing-smoke --snapshot /absolute/path/output/macos/editing.png` to exercise actual responder-chain/menu actions, context-menu validation, highlight/note/delete undo-redo, saved form values, and ordinary textbox routing. Diagnostic runs restore the prior clipboard if it has not been changed externally.

UI menu validation reads cached editing state; it does not call PDFium. Form selection/capabilities and annotation snapshots are collected on the engine thread. Annotation regions are cached by page/revision and capped at 1,024 regions from at most 4,096 page annotations. Text selection remains bounded to 32K characters and 512 rectangles. Pointer moves coalesce, and selection rectangles draw as overlays without page rasterization. Clipboard Copy avoids a render. Field Cut/Paste/Delete require an editable focused field; password selections cannot be copied or cut.

Local annotation undo history is bounded to 32 actions and 4 MB per document. It covers highlights created in this session, their note edits, and deletion, including off-page undo/redo. Reopened/imported annotation edits and workspace-managed Tandem notes are not part of this history; those mutations end the local annotation chain so Undo cannot accidentally affect an unrelated earlier highlight. Form Undo/Redo uses PDFium's focused field editor. Closing a document releases the annotation/history caches.

`python scripts/profile-editing.py /path/to/642-page.pdf /path/to/1926-page.pdf /path/to/interactive-form.pdf` measures only selection/copy, followed by four seconds idle and four seconds after releasing the engines. The representative run (`editing-representative.json`) selected/copied a line using 100 drag updates per PDF in 10.7, 1.4, and 2.1 ms respectively, with **zero PDF page renders** during those selections. Peak sampled RSS was 236 MiB; idle/released RSS was 234/205 MiB, physical footprint was 384/114 MiB, and settled CPU was 0.60%/0.44% of one core. No matched pre-change selection measurement was captured; these are observations, not regression bounds or performance budgets. This check does not scan the full PDFs or run the unrelated layout/Tandem suite.
