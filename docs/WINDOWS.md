# Ludicrous PDF on Windows

Start from the same repository as the Mac app. The baseline is macOS 0.2.0. The Windows build includes the shared C++ engine, a native Win32 and Direct2D reader, editing, Tandem and automated headless and desktop tests. Use a single GitHub release for the Mac and Windows downloads for each version.

## Start on the PC

Use Windows 11 x64 and a native Windows terminal. Install Git, Visual Studio 2022 or Build Tools with **Desktop development with C++**, MSVC x64, Windows SDK, CMake 3.24+ on PATH and x64 Python 3.13. The full Visual Studio IDE is optional. Use a short local checkout path initially.

```powershell
git clone https://github.com/3digitdev/ludicrous-pdf.git
cd ludicrous-pdf
python windows/check.py
```

The default is the Visual Studio x64 generator. In an x64 MSVC developer shell with the SDK and Ninja, set `$env:CMAKE_GENERATOR = "Ninja Multi-Config"` before running the same check. Use a fresh build directory when changing generators.

The check creates an isolated venv, downloads and verifies PDFium with V8 (chromium/8206) and Monocypher 4.0.3, builds Release and runs CTest. Keep pdfium.dll and brick_core.dll beside the executable. Run these commands from the repository root on a Windows desktop.

```powershell
.\tmp\windows\Release\LudicrousPDF.exe ".\samples\wayfarer-character-sheet.pdf"
ctest --test-dir tmp/windows -C Release -L desktop --output-on-failure
.\tmp\windows-venv\Scripts\python.exe windows/desktop_test.py tmp/windows/Release/desktop_test.exe --profile
```

To stage an application folder, run `cmake --install tmp/windows --config Release --prefix tmp/preview`. Keep the two DLLs and bundled notices with the executable. The C++ runtime is statically linked. No additional redistributable is required.

## Install, remove and update

On Windows 11 x64, use the Setup EXE from the [shared release](https://github.com/3digitdev/ludicrous-pdf/releases/latest). This preview is unsigned. Check the SHA-256 digest against the Windows checksum file. Installation is per user under `%LOCALAPPDATA%\Programs\Ludicrous PDF`. Setup adds a Start menu entry. The desktop shortcut is optional, as is PDF registration in Open with. Windows keeps the existing default reader.

Builds that open a browser for updates require one manual upgrade. Close the viewer and run Setup once. In updater-enabled builds, choose **Settings > Check for Updates**. Automatic checks run at launch and hourly unless disabled in Settings. A newer stable release offers **Show release notes**, **Install Update** and **Remind Me Later**. Deferring suppresses automatic prompts for that version for 24 hours during the current session. A manual check can always show it again.

The reader checks a signed Windows description, downloads Setup in the background and verifies its size and SHA-256 digest. Cancel the download or any save prompt to stop installation. On success the app exits normally, Setup updates the per-user installation and relaunches the reader. PDFs and reading positions return when session restoration is enabled. Close other instances before updating. When started from a portable ZIP, the updater explains that Setup installs a separate per-user copy and leaves the portable folder untouched.

Use Windows Settings > Apps > Installed apps > Ludicrous PDF > Uninstall to remove it. Settings, bookmarks and saved pairs live outside the install folder and are retained.

## Build and publish Windows packages

Align the version in windows/CMakeLists.txt, windows/app.rc and the Mac bundle. The Windows checker uses the CMake version. After the Release checks, use Python 3.13 and [Inno Setup 7](https://jrsoftware.org/isinfo.php) with ISCC.exe on PATH or in tmp/inno.

```powershell
python windows/package.py
python -X utf8 windows/setup_test.py
python -X utf8 windows/update_test.py tmp/windows/Release/update_test.exe --install
```

The packaging script checks file types, version and runtime dependencies, compiles Setup, verifies the ZIP and writes checksums under dist/windows. The installer test uses a temporary destination, identity and shortcut and registry paths. On a restricted runner, --files-only skips registry operations. The update test uses a disposable signing key, an isolated reader profile and a files-only Setup. It checks deferral, the upgrade handoff, restart and page restoration. The normal CTest run checks verification and cancellation without network access. Run `tmp/windows/Release/update_test.exe --live` separately for a read-only GitHub and asset redirect check.

On the release Mac, publish the Mac build with the existing process. Transfer the three tested Windows files (Setup, portable ZIP and Windows checksums) from the trusted Windows build to dist/windows in the matching checkout. Compare the digests with the trusted build log before signing. Use Python 3.11 or newer, Sparkle tools from the Mac build and GitHub CLI.

```sh
python3 windows/publish.py --sign
python3 windows/publish.py
python3 windows/publish.py --upload
```

The first command works locally. It uses the existing ludicrous-pdf-updates Keychain identity to sign the Windows version, filename, size, SHA-256 digest and RELEASE-NOTES.md. The reader embeds only the public Ed25519 key from macos/Info.plist. The signature authenticates updates inside the app. Setup still lacks a Windows Authenticode certificate.

The second command verifies the signature and checks the shared GitHub release without changing it. The last uploads only missing files, with LudicrousPDF-X.Y.Z-Windows.update last. It verifies the new digests and existing Mac assets. It never replaces an asset, edits release notes or modifies the Mac feed. Keep the exact packages and descriptor for retries because rebuilding Setup can change its digest.

## Using the Windows preview

- Open a PDF from the command line, drop files onto the window, press Ctrl+O or click **Open PDF**. Ctrl+T opens a tab and Ctrl+Tab switches tabs. Ctrl+W closes the active PDF or an extra empty tab. You can also right-click a PDF and choose **Close PDF**. Its Tandem partner stays open in single mode. Closing the last PDF leaves an empty reader. Press Alt+F4 to exit the application. Each tab has its own close button. Menus and tabs follow the selected appearance. Invalid files and password-protected PDFs show an explanation.
- Ctrl+G or Ctrl+L focuses the page number. Enter accepts a valid page. Escape restores the current number. Use arrows, Page Up/Down or Space/Shift+Space for page turns. Alt+Left/Right and Ctrl+[/] traverse a per-document history of up to 256 entries.
- Use View or the floating controls to choose Fit Width, Fit Page, Actual Size, Single, Continuous and Facing Pages. Ctrl+0 fits a page. Ctrl+wheel zooms around the pointer. Middle drag or Alt+drag pans. Ctrl+Shift+L/R rotates the view. F11 toggles full screen.
- The sidebar shows Contents or local Bookmarks. Ctrl+D adds a bookmark. Select a bookmark and press F2 to rename it. Ctrl+F opens Find with context previews and Match Case. F3 and Shift+F3 move between matches. Ctrl+E finds selected text. Search in Browser asks for confirmation before sending a Google query.
- Click fields to fill forms. Drag to select printed text, double-click a word or Shift-click to extend. Use Ctrl+Shift+H for a highlight and Ctrl+Shift+N for a note. Select an annotation to edit or delete it. Changes to new highlights support Undo and Redo. Ctrl+S saves a separate PDF copy. The viewer prompts before discarding unsaved changes.
- Choose **Tandem > Open Tandem** and open a PDF in each pane. If a PDF has several saved pairs, choose its companion from the dropdown and click **Open Tandem**, or choose **This PDF Only**. Use Ctrl+J to switch, the pane buttons to collapse or restore, or **Separate Windows**. Select a passage, click **Tandem Link**, then choose text or a page in the other pane. Confirm with **Link to This Page** or **Link to Selected Text**. Escape cancels. Click linked text for **Jump to link (p.2)** (with the destination page number) and **Delete link**. Ctrl+click follows a link. Ctrl+Alt+[ returns. Drag the floating page links button to move it. **Tandem > Links & Notes** opens a resizable list. Double-click a row or choose **Open Selected** to jump to its destination. In Find, choose **This PDF**, **Other PDF** or **Both**. Each match opens in its own pane. The expanded text selection menu includes **Find in Other PDF**. PDF annotation notes remain separate from Tandem links.
- **Save Workspace As** writes a version 1 `.tandem` reference. **Export Tandem** creates a new `.tandempdf` directory with edited PDF copies. Choose a new name for each export. Drop the directory onto the viewer or open its `manifest.tandem`. Windows prompts for missing PDFs when opening Mac references. Local settings, recent paths, bookmarks and pairs live in `%LOCALAPPDATA%\Ludicrous PDF`.
- **Settings > Settings** (Ctrl+,) follows the Mac defaults. Under **App icon**, choose **Print Shop** or **Rainbow** for the running app and About window. Choose System, Light or Dark, an installed font or System, 11 to 20 pt (default 13), and Fit Width (default), Fit Page or Actual Size for new documents. Sidebar, external-link confirmation, and update checks at launch and hourly default to on. Restore Defaults resets those preferences.
- **Help** includes shortcuts and About. The window and executable use the Ludicrous PDF icon from the Mac app.

## Verification

The desktop tests use the same window procedures and renderer as the viewer. `desktop_smoke` checks composed pixels, control state, history, errors, resize, rapid paging and shutdown. `desktop_features` checks menus, icon, preferences, outline expansion, tab suspension with unsaved edits, form and annotation persistence, selection without rasterization, layouts, tab close buttons, scoped Tandem search, suspension during a scan, link creation, inline actions, link history, inspector navigation, narrow pane layout, export, reopen and window placement. The driver uses temporary files and a separate preferences store. Each process has a 30-second timeout and each desktop CTest has a 45-second timeout. Use `ctest --test-dir tmp/windows -C Release -LE desktop --output-on-failure` for the headless checks.

The optional profile defaults to the sample and generated 642- and 1,926-page color fixtures. Supply local PDF paths after `--profile` to substitute representative files. Use PDFs with at least two pages. Each runs in a new process. Startup includes window creation and the first paint. Reopen uses the same process. Jump latency ends at successful Direct2D EndDraw. The active UI timer gap includes the test's synchronous burst of 80 key commands. Private bytes and local GPU use are sampled. Working-set peak comes from Windows. After 2.5 seconds of settling, the test measures eight seconds each at rest and minimized, then restores the window, measures continuous and facing layouts, checks selection, times a search for "page" and closes the window. Keep private PDFs and their contents out of source control and CI.

## First desktop milestone

1. Add a C++20 WIN32 executable under windows/ linking brick_core and Direct2D. Start with one resizable, per-monitor DPI-aware window. Support a command-line file, Ctrl+O, and the Open PDF button in the empty pane. Cancellation must leave the current document intact. Handle invalid and password-protected PDFs gracefully.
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

## Current limits and release work

- The PDFium scheduler uses one dedicated thread for all documents. Rendering, callbacks, search and teardown stay off the window thread. Up to 12 tiles share an 8-million-pixel frame budget, or 4 million per paired pane. A displayed, pending and in-progress frame together fit within the Mac retained-pixel budgets. Direct2D copies are separate. Hidden panes discard their surfaces and suspend PDF work. Search limits results to 5,000 per document and the interface supports up to 32 tabs.
- Selection covers the active page. Printing and some Acrobat-specific JavaScript APIs are outside the Mac baseline. Continuous scrollbar position is estimated from the current row for mixed-size pages.
- Verify Mac-to-Windows-to-Mac workspace exchange on real hardware, precision touchpad and pen behavior, accessibility, and mixed-DPI monitors. Windows tests exercise the version 1 format but do not execute Swift.
- Before distribution, verify Open with, upgrades and uninstall on a clean PC. Keep publish.sh, the Sparkle feed and Keychain credentials Mac-only.

## Check form selection and deletion in the Windows viewer

Run `python windows/check.py` from the checkout root. To repeat only the engine editing checks after building, run `ctest --test-dir tmp/windows -C Release -R "^editing$" --output-on-failure`. These checks drive the DLL directly. Also test the actual Windows message loop:

1. Open a copy of the character sheet or the generated `tmp/editing.pdf`. Click the Name field in the generated fixture and immediately press Ctrl+A. Only the field contents should be visibly selected. Type MiraXYZ.
2. Backspace once should leave MiraXY. Shift+Left twice should highlight XY. Backspace should leave Mira. Home, Shift+Right, Delete should leave ira.
3. Drag across the remaining text. Confirm the highlight tracks the pointer. Type a replacement, click away, save a copy, reopen and verify. Check that checkboxes, read-only fields, password copy restrictions, page navigation outside fields, and native search/page text boxes still work.

For integration, forward events in order on the engine worker through brick_input. Use PDFium modifier bits (Shift 1, Ctrl 2, Alt 4, left button 64). Route Ctrl+A to the focused form before page shortcuts. Preserve WM_KEYDOWN, translated WM_CHAR and WM_KEYUP order. The core translates VK_BACK and consumes its matching character once. Do not also delete in the UI. Forward Delete is VK_DELETE. Redraw after selection changes, including coalesced mouse drags, even when the document is clean. Leave FFI_OutputSelectedRect unset so PDFium draws selected text. Never commit the user's test PDF or its saved copies.
