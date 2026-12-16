# Ludicrous PDF on Windows

Start from the same repository as the Mac app. The baseline is macOS 0.2.0. The Windows bootstrap builds the C++ engine and runs headless tests. The first Windows desktop window is the next milestone. No Windows release has been scheduled.

## Start on the PC

Use Windows 11 x64 and a native Windows terminal. Install Git, Visual Studio 2022 or Build Tools with **Desktop development with C++**, MSVC x64, Windows SDK, CMake 3.24+ on PATH and x64 Python 3.13. The full Visual Studio IDE is optional. Use a short local checkout path initially.

```powershell
git clone --branch windows/bootstrap https://github.com/3digitdev/ludicrous-pdf.git
cd ludicrous-pdf
python windows/check.py
```

If you already cloned the repo, fetch origin and switch to `windows/bootstrap` in a clean checkout. Once merged, use main. Open the repository root as the primary local project in Codex. Start a new chat and paste this:

> Read AGENTS.md and docs/WINDOWS.md. Work on the native Windows port in this checkout. Inspect the current branch and any existing work first. Run python windows/check.py, resolving any missing Windows prerequisites with me if needed. Implement the first desktop milestone below, build it, launch it on this PC, and verify the sample PDF, keyboard history, responsiveness and cleanup. Keep working through failures. Report actual results and any untested behavior. Preserve the Mac app and shared test coverage. Stop before publishing a release.

The check creates an isolated venv, configures CMake, downloads and verifies PDFium with V8 (chromium/8206), builds Release and runs CTest. Outputs are under `tmp/windows/Release`. Keep pdfium.dll and brick_core.dll beside the executable. Clear just the CMake build directory if changing generators. CI uses the same command on windows-2025. For one test after building, use `ctest --test-dir tmp/windows -C Release -R editing --output-on-failure`.

## First desktop milestone

1. Add a C++20 WIN32 executable under windows/ linking brick_core and Direct2D. Start with one resizable, per-monitor DPI-aware window. Support a command-line file, Ctrl+O, and clicking anywhere in the empty pane. Cancellation must leave the current document intact. Handle invalid and password-protected PDFs gracefully.
2. Open samples/wayfarer-character-sheet.pdf. Show the first page fitted, centered and sharp, with current/total page numbers. Render into a bounded BGRA buffer on an engine thread and display the completed image on the UI thread. Handle resize, monitor DPI changes and lost drawing targets. Never rasterize inside WM_PAINT.
3. Add page entry, arrows, Space/Shift+Space, and per-document Back/Forward (Windows conventions proposed: Alt+Left/Right and Ctrl+[/]). Ignore navigation keys while editing text. With a 10+ page fixture, jump 3 → 10, go back to 3, forward to 10, then back and jump to 7. Forward must now be empty. Resize and zoom must not add history.
4. Test rapid paging, resize while loading and closing mid-render. Exercise filenames with spaces and non-ASCII characters. Verify the actual pixels and page changes in the window. Add a bounded automated desktop smoke check with a timeout, plus a reproducible launch command. Keep the headless suites green.

## Implementation map

- core/include/brick_pdf.h is the C API. core/brick_pdf.cpp owns PDFium/V8. Keep all PDFium calls including teardown serialized on one dedicated engine thread across documents. Start with brick_open, brick_page_count, brick_select_page, brick_page_size and brick_render. Page indices are zero-based. Honor buffer stride and release each returned allocation once with brick_free_buffer. Close documents with brick_close on the engine thread.
- macos/Sources/LudicrousPDF/Engine.swift is the reference for callback lifetime, scheduling, coalescing obsolete requests, suspension and dirty state. Use a generation per document/view to discard stale completions. Wake for actual work or brick_timer_delay deadlines, call brick_tick when due, and sleep when the delay is -1. Avoid blocking the message loop or synchronously waiting on it during shutdown.
- ReaderWindow.swift, PageCanvas.swift, PDFScrollView.swift and PDFPageLayout.swift in the same folder define interaction, focus, geometry and cache behavior. Keep OS controls and accessibility native. Extract shared algorithms into the core incrementally with regression tests. Avoid a rewrite of the working Mac UI.
- Windows paths are UTF-16. Audit FPDF_LoadDocument and the narrow fopen/remove calls in brick_save_file before claiming Unicode support. Test opening and saving under a Unicode user directory. Save to a separate temporary file and replace the destination only on success. Preserve edits on cancellation and failure.

## Performance and verification

The [first Windows x64 run](https://github.com/3digitdev/ludicrous-pdf/actions/runs/49682841751) built brick_core.dll and passed search_rotation, text_annotations, editing and check_interactions. These cover engine behavior, including JavaScript forms and saved annotations. They do not test Windows controls, display performance or installation.

Use optimized builds on the same PC with the same DPI, viewport, zoom and PDFs. Record OS, CPU, RAM, GPU and commit. Use the checked-in interactive sample and, when locally available, the 642-page rulebook and 1,926-page stress PDF. Keep private documents out of Git and CI. If unavailable, use a generated multipage fixture and label the missing comparisons.

| Exercise | Record |
| --- | --- |
| Cold and warm opening, then first/middle/last page jumps | Time to first painted page, median and p95 input-to-paint across repeated jumps, worst UI stall |
| Rapid paging, continuous/facing modes and 500% zoom as available | Peak working set, private bytes, GPU memory, resident pixels, stale work discarded |
| Idle for 8 seconds, then suspend/close and measure another 8 seconds | CPU as a fraction of one core, steady memory, handle counts and resource recovery |
| Edit a form, switch away, resume, save and reopen | Values, calculations, focus behavior and absence of lost changes |

Use the Mac cache limits as starting bounds: 24 million retained pixels solo, 12 million per Tandem pane, at most 12 resident page images. Count GPU copies separately. Selection alone should trigger zero PDF page rasterizations. Compare against the previous Windows build. Record the first run as a baseline. Mac observations in [DEVELOPMENT.md](DEVELOPMENT.md) are context, not Windows thresholds.

## After the first window

- Bring over tabs, file drop, recent documents, outline/bookmarks, cancellable search, rotation, independent continuous/facing layouts and pointer-anchored zoom. Keep inactive tabs cheap.
- Support form input, clipboard permissions, timers, selection, annotation editing, undo and Save Copy. Match AppColors.swift orange (sRGB 1, 0.76, 0.57 with 0.32 normal and 0.48 active opacity). Validate password fields and keyboard accessibility.
- Port Tandem using TandemModels.swift, TandemSession.swift and macos/Tests/TandemTests.swift. Match version 1 JSON, identifiers, dates and bounds. Preserve Mac bookmark data as opaque metadata and allow Windows users to relink missing paths. Round-trip .tandem references and portable .tandempdf packages on both OSes. Cover split/separate windows, active pane routing, saved positions, cross-document links, notes, and Find in Other PDF. Keep browser search separate.
- Before distribution, choose a Windows installer, signing and update strategy. Include PDFium and third-party license notices. Verify installation, open-with, upgrades and uninstall on a clean PC. The existing publish.sh, Sparkle feed and Keychain credentials are Mac-only.

## Check form selection and deletion in the Windows viewer

Run `python windows/check.py` from the checkout root. To repeat only the engine editing checks after building, run `ctest --test-dir tmp/windows -C Release -R "^editing$" --output-on-failure`. These checks drive the DLL directly. Also test the actual Windows message loop:

1. Open a copy of the character sheet or the generated `tmp/editing.pdf`. Click the Name field in the generated fixture and immediately press Ctrl+A. Only the field contents should be visibly selected. Type MiraXYZ.
2. Backspace once should leave MiraXY. Shift+Left twice should highlight XY. Backspace should leave Mira. Home, Shift+Right, Delete should leave ira.
3. Drag across the remaining text. Confirm the highlight tracks the pointer. Type a replacement, click away, save a copy, reopen and verify. Check that checkboxes, read-only fields, password copy restrictions, page navigation outside fields, and native search/page text boxes still work.

For integration, forward events in order on the engine worker through brick_input. Use PDFium modifier bits (Shift 1, Ctrl 2, Alt 4, left button 64). Route Ctrl+A to the focused form before page shortcuts. Preserve WM_KEYDOWN, translated WM_CHAR and WM_KEYUP order. The core translates VK_BACK and consumes its matching character once. Do not also delete in the UI. Forward Delete is VK_DELETE. Redraw after selection changes, including coalesced mouse drags, even when the document is clean. Leave FFI_OutputSelectedRect unset so PDFium draws selected text. Never commit the user's test PDF or its saved copies.
